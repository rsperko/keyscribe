import Accelerate
@preconcurrency import CoreML
import Darwin
import FluidAudio
import Foundation

enum Read: String { case pointer, locked }

struct AlignmentInput: Error {}

enum Arrays {
    static let tailSlackBytes = 16_384

    static func make(_ shape: [Int], _ type: MLMultiArrayDataType) throws -> MLMultiArray {
        let size = type == .float16 ? 2 : 4
        let bytes = shape.reduce(1, *) * size + tailSlackBytes
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
        var strides = [Int](repeating: 1, count: shape.count)
        for i in stride(from: shape.count - 2, through: 0, by: -1) { strides[i] = strides[i + 1] * shape[i + 1] }
        return try MLMultiArray(
            dataPointer: buffer, shape: shape.map { NSNumber(value: $0) }, dataType: type,
            strides: strides.map { NSNumber(value: $0) }, deallocator: { $0.deallocate() })
    }

    static func f32ToF16(_ src: UnsafePointer<Float>, _ dst: UnsafeMutablePointer<UInt16>, _ count: Int) {
        var s = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src), height: 1, width: vImagePixelCount(count), rowBytes: count * 4)
        var d = vImage_Buffer(data: dst, height: 1, width: vImagePixelCount(count), rowBytes: count * 2)
        vImageConvert_PlanarFtoPlanar16F(&s, &d, 0)
    }

    static func f16ToF32(_ src: UnsafePointer<UInt16>, _ dst: UnsafeMutablePointer<Float>, _ count: Int) {
        var s = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src), height: 1, width: vImagePixelCount(count), rowBytes: count * 2)
        var d = vImage_Buffer(data: dst, height: 1, width: vImagePixelCount(count), rowBytes: count * 4)
        vImageConvert_Planar16FtoPlanarF(&s, &d, 0)
    }

    static func raw(_ a: MLMultiArray) -> Bool {
        contiguous(a) && (a.dataType == .float16 || a.dataType == .float32)
    }

    static func contiguous(_ a: MLMultiArray) -> Bool {
        var expected = 1
        for (dimension, stride) in zip(a.shape.map(\.intValue).reversed(), a.strides.map(\.intValue).reversed()) {
            if dimension > 1, stride != expected { return false }
            expected *= max(dimension, 1)
        }
        return true
    }

    static func withBase<T>(_ a: MLMultiArray, _ read: Read, _ body: (UnsafeRawPointer) throws -> T) rethrows -> T {
        switch read {
        case .pointer: return try body(UnsafeRawPointer(a.dataPointer))
        case .locked: return try a.withUnsafeBytes { try body($0.baseAddress!) }
        }
    }

    static func f16(_ shape: [Int], _ values: [Float]) throws -> MLMultiArray {
        let a = try make(shape, .float16)
        values.withUnsafeBufferPointer { f32ToF16($0.baseAddress!, a.dataPointer.bindMemory(to: UInt16.self, capacity: values.count), values.count) }
        return a
    }

    static func f32(_ shape: [Int], _ values: [Float]) throws -> MLMultiArray {
        let a = try make(shape, .float32)
        values.withUnsafeBufferPointer { a.dataPointer.bindMemory(to: Float.self, capacity: values.count).update(from: $0.baseAddress!, count: values.count) }
        return a
    }

    static func i32(_ values: [Int32]) throws -> MLMultiArray {
        let a = try make([1, values.count], .int32)
        values.withUnsafeBufferPointer { a.dataPointer.bindMemory(to: Int32.self, capacity: values.count).update(from: $0.baseAddress!, count: values.count) }
        return a
    }

    static func align(d: MLMultiArray, tEn: MLMultiArray, durations: [Int32]) throws -> MLFeatureProvider {
        let dShape = d.shape.map(\.intValue), tShape = tEn.shape.map(\.intValue)
        guard d.dataType == .float16, tEn.dataType == .float16, dShape.count == 3, tShape.count == 3, dShape[0] == 1, tShape[0] == 1,
              dShape[1] == durations.count, tShape[2] == durations.count, durations.allSatisfy({ $0 >= 0 })
        else { throw AlignmentInput() }
        let owners = durations.enumerated().flatMap { repeatElement($0.offset, count: Int($0.element)) }
        let frames = owners.count, channels = dShape[2], textChannels = tShape[1]
        let en = try make([1, channels, frames], .float16), asr = try make([1, textChannels, frames], .float16)
        let ds = d.strides.map(\.intValue), ts = tEn.strides.map(\.intValue)
        let dv = d.dataPointer.assumingMemoryBound(to: UInt16.self), tv = tEn.dataPointer.assumingMemoryBound(to: UInt16.self)
        let ev = en.dataPointer.assumingMemoryBound(to: UInt16.self), av = asr.dataPointer.assumingMemoryBound(to: UInt16.self)
        for channel in 0..<channels {
            for (frame, token) in owners.enumerated() { ev[channel * frames + frame] = dv[token * ds[1] + channel * ds[2]] }
        }
        for channel in 0..<textChannels {
            for (frame, token) in owners.enumerated() { av[channel * frames + frame] = tv[channel * ts[1] + token * ts[2]] }
        }
        return try MLDictionaryFeatureProvider(
            dictionary: ["en": MLFeatureValue(multiArray: en), "asr": MLFeatureValue(multiArray: asr)])
    }

    static func rebuild16(_ source: MLMultiArray, _ read: Read) throws -> MLMultiArray {
        let total = source.count
        guard raw(source) else { return try f16(source.shape.map(\.intValue), floats(source, read)) }
        let dst = try make(source.shape.map(\.intValue), .float16)
        withBase(source, read) { base in
            if source.dataType == .float16 {
                memcpy(dst.dataPointer, base, total * 2)
            } else {
                f32ToF16(base.assumingMemoryBound(to: Float.self), dst.dataPointer.bindMemory(to: UInt16.self, capacity: total), total)
            }
        }
        return dst
    }

    static func rebuild32(_ source: MLMultiArray, _ read: Read) throws -> MLMultiArray {
        let total = source.count
        guard raw(source) else { return try f32(source.shape.map(\.intValue), floats(source, read)) }
        let dst = try make(source.shape.map(\.intValue), .float32)
        withBase(source, read) { base in
            if source.dataType == .float32 {
                memcpy(dst.dataPointer, base, total * 4)
            } else {
                f16ToF32(base.assumingMemoryBound(to: UInt16.self), dst.dataPointer.bindMemory(to: Float.self, capacity: total), total)
            }
        }
        return dst
    }

    static func floats(_ a: MLMultiArray, _ read: Read) -> [Float] {
        let count = a.count
        guard raw(a) else { return (0..<count).map { Float(truncating: a[$0]) } }
        return withBase(a, read) { base in
            if a.dataType == .float32 { return Array(UnsafeBufferPointer(start: base.assumingMemoryBound(to: Float.self), count: count)) }
            var out = [Float](repeating: 0, count: count)
            out.withUnsafeMutableBufferPointer { f16ToF32(base.assumingMemoryBound(to: UInt16.self), $0.baseAddress!, count) }
            return out
        }
    }

    static func zeroShare(_ values: [Float]) -> Double {
        values.isEmpty ? 0 : Double(values.reduce(0) { $1 == 0 ? $0 + 1 : $0 }) / Double(values.count)
    }
}

let checked = ["d", "t_en", "en", "asr"]
let tapped = ["d", "t_en", "en", "asr", "F0", "N", "x_source_0", "x_source_1", "x_pre", "audio"]

struct Render {
    var failure: String?
    var rerunFailure: String?
    var stepCheck: [String: Any]?
    var taps: [String: [Float]] = [:]
    var firstZero: [String: Double] = [:]
    var secondZero: [String: Double] = [:]
    var lateZero: [String: Double] = [:]
    var rerunZero: [String: Double] = [:]
    var stageMs: [String: Double] = [:]
    var audio: [Float] { taps["audio"] ?? [] }
}

func predict(_ model: MLModel, _ inputs: [String: MLMultiArray], _ ms: inout Double) async throws -> MLFeatureProvider {
    let clock = ContinuousClock(), start = clock.now
    let out = try await model.prediction(from: MLDictionaryFeatureProvider(dictionary: inputs.mapValues { MLFeatureValue(multiArray: $0) }))
    let d = start.duration(to: clock.now).components
    ms = Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
    return out
}

struct RenderFailure: Error { let reason: String }

func output(_ p: MLFeatureProvider, _ key: String) -> MLMultiArray { p.featureValue(for: key)!.multiArrayValue! }

func render(_ store: KokoroAneModelStore, phonemes: String, voice: String) async throws -> Render {
    let read = Read.pointer
    var r = Render()
    var kept: [String: MLMultiArray] = [:]
    let vocab = try await store.vocabulary()
    let pack = try await store.voicePack(voice)
    let ids = try vocab.encode(phonemes)
    let (styleS, styleTimbre) = pack.slice(for: KokoroAneVocab.phonemeLength(phonemes))
    let idArr = try Arrays.i32(ids), mask = try Arrays.i32([Int32](repeating: 1, count: ids.count))
    let sArr = try Arrays.f16([1, 128], styleS)
    let tF32 = try Arrays.f32([1, 128], styleTimbre), tF16 = try Arrays.f16([1, 128], styleTimbre)
    let speed = try Arrays.f16([1], [KokoroAneConstants.defaultSpeed])

    func take16(_ p: MLFeatureProvider, _ key: String) throws -> MLMultiArray {
        let source = output(p, key)
        let copy = try Arrays.rebuild16(source, read)
        if checked.contains(key) {
            kept[key] = source
            r.firstZero[key] = Arrays.zeroShare(Arrays.floats(copy, .pointer))
            r.secondZero[key] = Arrays.zeroShare(Arrays.floats(source, read))
        }
        if tapped.contains(key) { r.taps[key] = Arrays.floats(copy, .pointer) }
        return copy
    }
    var ms = 0.0
    let albert = try await predict(store.model(for: .albert), ["input_ids": idArr, "attention_mask": mask], &ms)
    r.stageMs["albert"] = ms
    let bert = try take16(albert, "bert_dur")
    let postInputs: [String: MLMultiArray] = ["bert_dur": bert, "input_ids": idArr, "style_s": sArr, "speed": speed, "attention_mask": mask]
    let post = try await predict(store.model(for: .postAlbert), postInputs, &ms)
    r.stageMs["postAlbert"] = ms
    let cap = Float(KokoroAneConstants.maxAcousticFrames)
    let predicted = Arrays.floats(output(post, "duration"), read)
    guard predicted.allSatisfy(\.isFinite) else { throw RenderFailure(reason: "PostAlbert returned non-finite durations") }
    let durations = predicted.map { Int32(min(max($0.rounded(), 1), cap)) }
    guard durations.reduce(0, { $0 + Int($1) }) <= KokoroAneConstants.maxAcousticFrames else {
        throw RenderFailure(reason: "the predicted durations exceed the model's frame limit")
    }
    let d = try take16(post, "d"), tEn = try take16(post, "t_en")
    let alignStart = ContinuousClock.now
    let alignment = try Arrays.align(d: d, tEn: tEn, durations: durations)
    let aligned = alignStart.duration(to: .now)
    r.stageMs["alignment"] = Double(aligned.components.seconds) * 1000 + Double(aligned.components.attoseconds) / 1e15
    let en = try take16(alignment, "en"), asr = try take16(alignment, "asr")
    let prosody = try await predict(store.model(for: .prosody), ["en": en, "style_s": sArr], &ms)
    r.stageMs["prosody"] = ms
    let f0 = output(prosody, "F0"), n = output(prosody, "N")
    r.taps["F0"] = Arrays.floats(f0, read)
    r.taps["N"] = Arrays.floats(n, read)
    let noise = try await predict(store.model(for: .noise), ["F0_curve": try Arrays.rebuild32(f0, read), "style_timbre": tF32], &ms)
    r.stageMs["noise"] = ms
    let vocoder = try await predict(
        store.model(for: .vocoder),
        [
            "asr": asr, "F0_curve": try Arrays.rebuild16(f0, read), "N_pred": try Arrays.rebuild16(n, read),
            "x_source_0": try take16(noise, "x_source_0"), "x_source_1": try take16(noise, "x_source_1"), "style_timbre": tF16,
        ], &ms)
    r.stageMs["vocoder"] = ms
    let xPre = try Arrays.rebuild32(output(vocoder, "x_pre"), read)
    r.taps["x_pre"] = Arrays.floats(xPre, .pointer)
    let tail = try await predict(store.model(for: .tail), ["x_pre": xPre], &ms)
    r.stageMs["tail"] = ms
    r.taps["audio"] = Arrays.floats(output(tail, "audio"), read)

    for (key, source) in kept where Arrays.raw(source) { r.lateZero[key] = Arrays.zeroShare(Arrays.floats(source, .locked)) }
    let emptied = checked.filter { (r.firstZero[$0] ?? 0) > 0.5 }
    if emptied.contains(where: ["d", "t_en"].contains) {
        var ignored = 0.0
        do {
            let again = try await predict(store.model(for: .postAlbert), postInputs, &ignored)
            for key in ["d", "t_en"] { r.rerunZero[key] = Arrays.zeroShare(Arrays.floats(output(again, key), .locked)) }
        } catch {
            r.rerunFailure = "\(KokoroAneStage.postAlbert.rawValue) failed when run again"
        }
    }
    return r
}

enum System {
    static func pressure() -> Int {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 ? Int(level) : -1
    }

    static func vm() -> [String: UInt64] {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard ok == KERN_SUCCESS else { return [:] }
        return [
            "pageins": stats.pageins, "swapins": stats.swapins, "swapouts": stats.swapouts,
            "compressions": stats.compressions, "decompressions": stats.decompressions,
        ]
    }

    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return ok == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    static func load() -> Double {
        var loads = [Double](repeating: 0, count: 3)
        return getloadavg(&loads, 3) > 0 ? loads[0] : -1
    }

    static func thermal() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}

func relative(_ a: [Float], _ b: [Float]) -> Double {
    guard a.count == b.count, !a.isEmpty else { return .nan }
    var err = 0.0, ref = 0.0
    for i in a.indices { let e = Double(a[i] - b[i]); err += e * e; ref += Double(b[i]) * Double(b[i]) }
    return ref > 0 ? (err / ref).squareRoot() : err.squareRoot()
}

func correlation(_ a: [Float], _ b: [Float]) -> Double {
    guard a.count == b.count else { return .nan }
    var ab = 0.0, aa = 0.0, bb = 0.0
    for i in 0..<min(a.count, b.count) { ab += Double(a[i]) * Double(b[i]); aa += Double(a[i]) * Double(a[i]); bb += Double(b[i]) * Double(b[i]) }
    return aa > 0 && bb > 0 ? ab / (aa * bb).squareRoot() : 0
}

func usage() -> Never {
    print("""
    usage: voice-soak <voice-dir> <out-dir> [--cycles N] [--until-faults K] [--gap MIN-MAX seconds] [--phonemes file] [--prior-route]
    Renders a short name, then a reply, the way spoken replies are made, waits a random gap, and repeats, rotating its arms:
      A  the voice library as the app runs it, with its empty step check (default route)
      B  this tool's copy of the chain without the check, reading outputs as the library does (default route)
      C  with --prior-route: as A, with PostAlbert under .cpuAndNeuralEngine, the route before FluidAudio 0.18.7
    Writes log.jsonl (one line per render, no text) and the WAV of every fault.
    """)
    exit(2)
}

func stop(_ message: String) -> Never {
    print(message)
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name) else { return nil }
    guard i + 1 < args.count, !args[i + 1].hasPrefix("--") else { usage() }
    let v = args[i + 1]
    args.removeSubrange(i...i + 1)
    return v
}
let cycles = option("--cycles").flatMap(Int.init) ?? 300
let untilFaults = option("--until-faults").flatMap(Int.init) ?? 10
let gap = (option("--gap") ?? "60-600").split(separator: "-").compactMap { Double($0) }
let phonemesFile = option("--phonemes")
let priorRouteArm = args.contains("--prior-route")
args.removeAll { $0 == "--prior-route" }
guard args.count == 2, gap.count == 2, gap[0] <= gap[1], cycles > 0, untilFaults > 0 else { usage() }
let voiceDir = URL(fileURLWithPath: args[0])
let outDir = URL(fileURLWithPath: args[1])
let voice = KokoroAneConstants.defaultVoice
AppLogger.mirrorsToConsole = false
AppLogger.minimumLevel = .error

func installed(_ repository: URL) -> String? {
    let files = ModelNames.KokoroAne.requiredModels.union(["\(voice).bin"])
    if let missing = files.sorted().first(where: { !FileManager.default.fileExists(atPath: repository.appendingPathComponent($0).path) }) {
        return "\(missing) is missing"
    }
    for name in ModelNames.KokoroAne.requiredCoreMLModels.sorted() {
        if FileManager.default.fileExists(atPath: repository.appendingPathComponent(name + ".pre-flexible-shape-migration").path) {
            return "a model update was interrupted"
        }
        let mil = try? Data(contentsOf: repository.appendingPathComponent(name).appendingPathComponent("model.mil"), options: .mappedIfSafe)
        if mil?.range(of: Data("[FlexibleShapeInformation =".utf8)) == nil { return "\(name) is older than this voice library expects" }
    }
    return nil
}
if let problem = installed(voiceDir.appendingPathComponent(Repo.kokoroAne.folderName)) {
    stop("The natural voice in \(voiceDir.path) can't be used as installed (\(problem)), and the soak never downloads or updates it. Pass the kokoro-voice folder under the app's models folder, after the app has spoken a reply (README).")
}
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let runDir = try {
    let start = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
    for suffix in [""] + (2...99).map({ "-\($0)" }) {
        let url = outDir.appendingPathComponent(start + suffix)
        if (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)) != nil { return url }
    }
    throw RenderFailure(reason: "no free run folder in \(outDir.path)")
}()

let sentences = try phonemesFile.map {
    try String(contentsOfFile: $0, encoding: .utf8).split(separator: "\n")
        .map { ($0.hasPrefix("Phonemes:") ? $0.dropFirst("Phonemes:".count) : $0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
} ?? [
    "mˈɑɹvᵊn.",
    "ˈI ˈʌpdˌATᵻd ði ɹəlˈis skɹˈɪpt sˌO ɪt ʧˈɛks ði sˈInɪŋ IdˈɛntəTi bəfˈɔɹ bˈɪldɪŋ, ænd ði nˌOTəɹəzˈAʃən stˈɛp nˈW ɹᵻtɹˈIz twˈIs wˌɛn ði sˈɜɹvəs tˈImz ˈWt. ði tˈɛsts pˈæs, ænd ˈI lˈɛft ði ʧˈAnʤɛlˌɔɡ fɔɹ ju tu ɹəvjˈu.",
]
guard !sentences.isEmpty, sentences.allSatisfy({ KokoroAneVocab.phonemeLength($0) <= KokoroAneConstants.maxPhonemeLength }) else {
    stop("Each line of the phonemes file must be one sentence that fits one model call.")
}

var priorRoute = KokoroAneComputeUnits.default
priorRoute.postAlbert = .cpuAndNeuralEngine
let shipped = KokoroAneModelStore(directory: voiceDir, computeUnits: .default, variant: .english, version: .legacy, vocoderPrecision: .float16)
let moved = KokoroAneModelStore(directory: voiceDir, computeUnits: priorRoute, variant: .english, version: .legacy, vocoderPrecision: .float16)
try await shipped.loadIfNeeded()
if priorRouteArm { try await moved.loadIfNeeded() }
let shippedManager = KokoroAneManager(variant: .english, directory: voiceDir, modelStore: shipped)
let movedManager = KokoroAneManager(variant: .english, directory: voiceDir, computeUnits: priorRoute, modelStore: moved)

func describe(_ check: KokoroAneStepCheck?) -> [String: Any]? {
    guard let check else { return nil }
    let outcome: String = switch check.outcome {
    case .notNeeded: "not needed"
    case .fixedByReread: "fixed by re-read"
    case .fixedByRerun: "fixed by rerun"
    case .fellBack: "fell back"
    }
    let output: [KokoroAneStepCheck.Output: String] = [.d: "d", .tEn: "t_en", .en: "en", .asr: "asr"]
    var out: [String: Any] = [
        "outcome": outcome, "zero_share": check.zeroShare,
        "empty_on_first_read": KokoroAneStepCheck.Output.allCases.filter(check.outputs.contains).map { output[$0]! },
    ]
    if let step = check.step { out["step"] = step == .postAlbert ? "postAlbert" : "alignment" }
    if let shape = check.shape { out["shape"] = shape == .a ? "A" : shape == .b ? "B" : "first output only" }
    return out
}

func library(_ manager: KokoroAneManager, _ phonemes: String) async throws -> Render {
    var r = Render()
    let result = try await manager.synthesizeFromPhonemesDetailed(phonemes, voice: voice)
    r.stepCheck = describe(result.stepCheck)
    r.taps["audio"] = result.samples
    let t = result.timings
    r.stageMs = ["albert": t.albert, "postAlbert": t.postAlbert, "alignment": t.alignment, "prosody": t.prosody, "noise": t.noise, "vocoder": t.vocoder, "tail": t.tail]
    return r
}

struct Arm {
    let name: String
    let render: (String) async throws -> Render
}
let arms = [
    Arm(name: "A") { try await library(shippedManager, $0) },
    Arm(name: "B") { try await render(shipped, phonemes: $0, voice: voice) },
] + (priorRouteArm ? [Arm(name: "C") { try await library(movedManager, $0) }] : [])

let log = try FileHandle(forWritingTo: {
    let url = runDir.appendingPathComponent("log.jsonl")
    FileManager.default.createFile(atPath: url.path, contents: nil)
    return url
}())
let stamp = ISO8601DateFormatter()

func attempt(_ arm: Arm, _ phonemes: String) async -> Render {
    do { return try await arm.render(phonemes) } catch let failure as RenderFailure {
        return Render(failure: failure.reason)
    } catch KokoroAneError.emptyStageOutput(let check) {
        return Render(failure: "the step stayed empty", stepCheck: describe(check))
    } catch {
        return Render(failure: "a model prediction failed")
    }
}

var wavs = 0
func record(_ r: Render, renderer: String, sentence: Int, phase: String, reference: Render?, extra: [String: Any] = [:]) throws -> [String] {
    var why: [String] = []
    let corr = reference.map { correlation(r.audio, $0.audio) } ?? .nan
    if let failure = r.failure {
        why.append("render failed: \(failure)")
    } else if let reference {
        if r.audio.count != reference.audio.count { why.append("length") } else if !(corr >= 0.9) { why.append("audio") }
    }
    if let check = r.stepCheck, check["outcome"] as? String != "not needed" { why.append("step check") }
    if r.firstZero.values.contains(where: { $0 > 0.5 }) { why.append("empty output") }
    if let rerunFailure = r.rerunFailure { why.append("rerun failed: \(rerunFailure)") }

    var entry = extra.merging([
        "phase": phase, "at": stamp.string(from: Date()), "renderer": renderer, "sentence": sentence, "fault": why,
        "samples": r.audio.count, "stage_ms": r.stageMs,
    ]) { $1 }
    if let reference {
        entry["reference_samples"] = reference.audio.count
        entry["identical"] = r.audio == reference.audio
        if corr.isFinite { entry["corr"] = corr }
        if r.stepCheck == nil, r.audio != reference.audio, !r.audio.isEmpty {
            var off: [String: Double] = [:]
            for key in tapped {
                if let a = r.taps[key], let b = reference.taps[key], case let value = relative(a, b), value.isFinite { off[key] = value }
            }
            if !off.isEmpty {
                entry["relative_off"] = off
                entry["first_off"] = tapped.first { (off[$0] ?? 0) > 0.01 } ?? "none"
            }
        }
    }
    if let failure = r.failure { entry["failure"] = failure }
    if let rerunFailure = r.rerunFailure { entry["rerun_failure"] = rerunFailure }
    if let check = r.stepCheck { entry["step_check"] = check }
    if !r.firstZero.isEmpty {
        entry["first_zero"] = r.firstZero
        entry["second_zero"] = r.secondZero
        entry["late_zero"] = r.lateZero
        entry["rerun_zero"] = r.rerunZero
    }
    if !why.isEmpty, !r.audio.isEmpty {
        wavs += 1
        let name = "\(wavs)-\(phase)-\(renderer)-s\(sentence).wav".replacingOccurrences(of: " ", with: "-")
        try AudioWAV.data(from: r.audio, sampleRate: Double(KokoroAneConstants.sampleRate), normalize: false)
            .write(to: runDir.appendingPathComponent(name))
        entry["wav"] = name
    }
    try log.write(contentsOf: try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) + Data("\n".utf8))
    if !why.isEmpty {
        let detail = r.stepCheck.map { "step check \($0["outcome"]!), step \($0["step"] ?? "none"), empty \($0["empty_on_first_read"]!)" }
            ?? "empty on first read \(r.firstZero.filter { $0.value > 0.5 }.keys.sorted()), late read \(r.lateZero.filter { $0.value > 0.5 }.keys.sorted()), rerun \(r.rerunZero)"
        let match = corr.isFinite ? String(format: "corr %.3f", corr) : "\(r.audio.count) samples against \(reference?.audio.count ?? 0)"
        print("FAULT \(phase) \(renderer) sentence \(sentence): \(why.joined(separator: ", ")); \(match); \(detail)")
    }
    return why
}

var reference: [String: [Render]] = [:]
for arm in arms {
    var refs: [Render] = []
    let libraryRoute = arm.name == "C" ? "library with PostAlbert under .cpuAndNeuralEngine" : "library"
    let source = Arm(name: libraryRoute) { try await library(arm.name == "C" ? movedManager : shippedManager, $0) }
    for (index, phonemes) in sentences.enumerated() {
        var tries = 0
        while true {
            let clean = await attempt(source, phonemes)
            let a = await attempt(arm, phonemes), b = await attempt(arm, phonemes)
            var faulty = try record(clean, renderer: libraryRoute, sentence: index + 1, phase: "calibration", reference: nil).isEmpty ? 0 : 1
            for r in [a, b] where clean.failure == nil {
                if try !record(r, renderer: arm.name, sentence: index + 1, phase: "calibration", reference: clean).isEmpty { faulty += 1 }
            }
            let agreement = [a, b].map { correlation($0.audio, clean.audio) }
            if faulty == 0, agreement.allSatisfy({ $0.isFinite && $0 >= 0.999 }) {
                print(String(format: "self-check arm %@ sentence %d: lowest correlation with the voice library %.5f", arm.name, index + 1, agreement.min()!))
                refs.append(a)
                break
            }
            tries += 1
            if faulty > 0 { print("calibration arm \(arm.name) sentence \(index + 1): trying again") }
            guard tries < 5 else {
                stop(faulty == 0
                    ? "SELF-CHECK FAILED: arm \(arm.name) sentence \(index + 1) does not render like the voice library (correlations \(agreement))."
                    : "No clean reference render for arm \(arm.name) sentence \(index + 1) in five tries: the fault is happening on every try (see log.jsonl).")
            }
        }
    }
    reference[arm.name] = refs
}
print("self-check passed: every arm renders every sentence as the voice library does")
print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString); cycles \(cycles), gap \(Int(gap[0]))-\(Int(gap[1])) s, stop after \(untilFaults) faults in arm A; log and WAVs in \(runDir.path)")

var faults: [String: Int] = ["A": 0, "B": 0, "C": 0]
var renders: [String: Int] = ["A": 0, "B": 0, "C": 0]
var lastRender = Date()
for cycle in 0..<cycles {
    let arm = arms[cycle % arms.count]
    for (index, phonemes) in sentences.enumerated() {
        let before = System.vm()
        let started = Date()
        let r = await attempt(arm, phonemes)
        let after = System.vm()
        renders[arm.name, default: 0] += 1
        let why = try record(r, renderer: arm.name, sentence: index + 1, phase: "cycle \(cycle)", reference: reference[arm.name]![index], extra: [
            "cycle": cycle, "started": stamp.string(from: started), "idle_s": started.timeIntervalSince(lastRender),
            "pressure": System.pressure(), "footprint_mb": System.footprintMB(), "load": System.load(), "thermal": System.thermal(),
            "vm": after.reduce(into: [String: UInt64]()) { $0[$1.key] = $1.value &- (before[$1.key] ?? 0) },
        ])
        if !why.isEmpty { faults[arm.name, default: 0] += 1 }
        lastRender = Date()
        if index == 0 { try await Task.sleep(for: .milliseconds(400)) }
    }
    print("cycle \(cycle) arm \(arm.name) done; faults A \(faults["A"]!)/\(renders["A"]!) B \(faults["B"]!)/\(renders["B"]!) C \(faults["C"]!)/\(renders["C"]!)")
    if faults["A"]! >= untilFaults { break }
    if cycle < cycles - 1 { try await Task.sleep(for: .seconds(Double.random(in: gap[0]...gap[1]))) }
}
print("SUMMARY faults A \(faults["A"]!)/\(renders["A"]!) B \(faults["B"]!)/\(renders["B"]!) C \(faults["C"]!)/\(renders["C"]!)")
