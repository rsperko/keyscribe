import Accelerate
@preconcurrency import CoreML
import FluidAudio
import Foundation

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

    static func known(_ a: MLMultiArray) -> Bool { a.dataType == .float16 || a.dataType == .float32 }

    static func contiguous(_ a: MLMultiArray) -> Bool {
        var expected = 1
        for (dimension, stride) in zip(a.shape.map(\.intValue).reversed(), a.strides.map(\.intValue).reversed()) {
            if dimension > 1, stride != expected { return false }
            expected *= max(dimension, 1)
        }
        return true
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

    static func rebuild16(_ source: MLMultiArray) throws -> MLMultiArray {
        let total = source.count
        guard contiguous(source), known(source) else { return try f16(source.shape.map(\.intValue), read(source)) }
        let dst = try make(source.shape.map(\.intValue), .float16)
        if source.dataType == .float16 {
            memcpy(dst.dataPointer, source.dataPointer, total * 2)
        } else {
            f32ToF16(source.dataPointer.bindMemory(to: Float.self, capacity: total), dst.dataPointer.bindMemory(to: UInt16.self, capacity: total), total)
        }
        return dst
    }

    static func rebuild32(_ source: MLMultiArray) throws -> MLMultiArray {
        let total = source.count
        guard contiguous(source), known(source) else { return try f32(source.shape.map(\.intValue), read(source)) }
        let dst = try make(source.shape.map(\.intValue), .float32)
        if source.dataType == .float32 {
            memcpy(dst.dataPointer, source.dataPointer, total * 4)
        } else {
            f16ToF32(source.dataPointer.bindMemory(to: UInt16.self, capacity: total), dst.dataPointer.bindMemory(to: Float.self, capacity: total), total)
        }
        return dst
    }

    static func read(_ a: MLMultiArray) -> [Float] {
        let count = a.count
        guard contiguous(a), known(a) else { return (0..<count).map { Float(truncating: a[$0]) } }
        if a.dataType == .float32 { return Array(UnsafeBufferPointer(start: a.dataPointer.bindMemory(to: Float.self, capacity: count), count: count)) }
        var out = [Float](repeating: 0, count: count)
        out.withUnsafeMutableBufferPointer { f16ToF32(a.dataPointer.bindMemory(to: UInt16.self, capacity: count), $0.baseAddress!, count) }
        return out
    }

    static func empty(_ a: MLMultiArray) {
        memset(a.dataPointer, 0, a.count * (a.dataType == .float16 ? 2 : 4))
    }
}

struct Variant {
    let name: String
    let emptied: Set<String>
    let note: String
}

let nearMatch = 0.999
let pinnedLibrary = "e5bb793867bc25e97b8a5d281dd8e89081fc2dda"
let rendersAlike = [
    pinnedLibrary,
    "c2279cf4381767b68d90e483b755629ebb0fadaa",
    "8ef7dc3d2e94cf8de85537cb47e17235fba256df",
    "3d59a7b1c9e713f334017df25c2dc3a09d051c43",
    "b8782d864bfe09805ae2247e9d23f033ae3f0ce5",
    "2c5ee11bb615068dece06869784579847a95ca66",
    "200031be20b961be0cf2089ab7445ca826b63125",
    "571cf4aa4606b16e9b71298438075665d2b41cd3",
    "b56d07c1849bde43a21f99ca88aa93ff41f48e09",
    "45656095521d78850951009a8e3ab5fdee7df748",
]

let variants = [
    Variant(name: "none", emptied: [], note: "a normal render"),
    Variant(name: "en+asr", emptied: ["en", "asr"], note: "both alignment outputs empty; the same as d and t_en empty"),
    Variant(name: "asr", emptied: ["asr"], note: "alignment's asr empty; the same as t_en empty"),
    Variant(name: "en", emptied: ["en"], note: "alignment's en empty; the same as d empty"),
]

func outputs(_ p: MLFeatureProvider, _ key: String) -> MLMultiArray { p.featureValue(for: key)!.multiArrayValue! }

func predict(_ model: MLModel, _ inputs: [String: MLMultiArray]) async throws -> MLFeatureProvider {
    try await model.prediction(from: MLDictionaryFeatureProvider(dictionary: inputs.mapValues { MLFeatureValue(multiArray: $0) }))
}

struct Rendered {
    var samples: [Float]
    var durations: [Int32]
    var emptyFromModel: [String]
}

let checkedOutputs = ["d", "t_en", "en", "asr"]

func isEmpty(_ a: MLMultiArray) -> Bool {
    let values = Arrays.read(a)
    return !values.isEmpty && Double(values.reduce(0) { $1 == 0 ? $0 + 1 : $0 }) / Double(values.count) > 0.5
}

func render(_ store: KokoroAneModelStore, phonemes: String, voice: String, emptied: Set<String>) async throws -> Rendered {
    let vocab = try await store.vocabulary()
    let pack = try await store.voicePack(voice)
    let ids = try vocab.encode(phonemes)
    let (styleS, styleTimbre) = pack.slice(for: KokoroAneVocab.phonemeLength(phonemes))
    let idArr = try Arrays.i32(ids), mask = try Arrays.i32([Int32](repeating: 1, count: ids.count))
    let sArr = try Arrays.f16([1, 128], styleS)
    let tF32 = try Arrays.f32([1, 128], styleTimbre), tF16 = try Arrays.f16([1, 128], styleTimbre)
    let speed = try Arrays.f16([1], [KokoroAneConstants.defaultSpeed])
    var emptyFromModel: [String] = []
    func take16(_ p: MLFeatureProvider, _ key: String) throws -> MLMultiArray {
        let a = try Arrays.rebuild16(outputs(p, key))
        if checkedOutputs.contains(key), isEmpty(a) { emptyFromModel.append(key) }
        if emptied.contains(key) { Arrays.empty(a) }
        return a
    }

    let albert = try await predict(store.model(for: .albert), ["input_ids": idArr, "attention_mask": mask])
    let bert = try take16(albert, "bert_dur")
    let post = try await predict(
        store.model(for: .postAlbert),
        ["bert_dur": bert, "input_ids": idArr, "style_s": sArr, "speed": speed, "attention_mask": mask])
    let cap = Float(KokoroAneConstants.maxAcousticFrames)
    let durations = Arrays.read(outputs(post, "duration")).map { Int32(min(max($0.rounded(), 1), cap)) }
    guard durations.reduce(0, { $0 + Int($1) }) <= KokoroAneConstants.maxAcousticFrames else { throw AlignmentInput() }
    let d = try take16(post, "d"), tEn = try take16(post, "t_en")
    let alignment = try Arrays.align(d: d, tEn: tEn, durations: durations)
    let en = try take16(alignment, "en"), asr = try take16(alignment, "asr")
    let prosody = try await predict(store.model(for: .prosody), ["en": en, "style_s": sArr])
    let f0 = outputs(prosody, "F0"), n = outputs(prosody, "N")
    let noise = try await predict(store.model(for: .noise), ["F0_curve": try Arrays.rebuild32(f0), "style_timbre": tF32])
    let vocoder = try await predict(
        store.model(for: .vocoder),
        [
            "asr": asr, "F0_curve": try Arrays.rebuild16(f0), "N_pred": try Arrays.rebuild16(n),
            "x_source_0": try take16(noise, "x_source_0"), "x_source_1": try take16(noise, "x_source_1"), "style_timbre": tF16,
        ])
    let tail = try await predict(store.model(for: .tail), ["x_pre": try Arrays.rebuild32(outputs(vocoder, "x_pre"))])
    return Rendered(samples: Arrays.read(outputs(tail, "audio")), durations: durations, emptyFromModel: emptyFromModel)
}

struct Sentence {
    var phonemes: String
    var durations: [Int32]?
    var pauseAfter: Double
}

struct Reply {
    var voice = "af_heart"
    var route: String?
    var library: String?
    var macOS: String?
    var sentences: [Sentence] = []
}

func value(_ line: Substring, after prefix: String) -> String? {
    line.hasPrefix(prefix) ? String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces) : nil
}

func parseReport(_ text: String) -> Reply {
    var reply = Reply()
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    func next(_ index: Int, startsWith prefix: String) -> Bool { index + 1 < lines.count && lines[index + 1].hasPrefix(prefix) }
    func previous(_ index: Int, startsWith prefix: String) -> Bool { index > 0 && lines[index - 1].hasPrefix(prefix) }
    func isBlock(_ index: Int) -> Bool { lines[index].hasPrefix("Phonemes:") && next(index, startsWith: "Predicted durations:") }
    let header = lines.indices.last { index in
        lines[index].hasPrefix("Voice:") && next(index, startsWith: "Read by:") && lines.indices.suffix(from: index).contains(where: isBlock)
    }
    let start = header ?? 0
    let blocks = lines.indices.suffix(from: start).first(where: isBlock) ?? lines.count
    let announcement = lines.indices[start..<blocks].last { lines[$0].hasPrefix("Sentence: ") || lines[$0].hasPrefix("Sentence 1 of ") }
    if let header {
        reply.voice = value(lines[header], after: "Voice:") ?? reply.voice
        for line in lines[(header + 1)..<blocks] {
            if reply.route == nil, let v = value(line, after: "Voice route:") { reply.route = v }
            if reply.library == nil, let v = value(line, after: "FluidAudio:") { reply.library = v }
            if reply.macOS == nil, let v = value(line, after: "macOS:") { reply.macOS = v }
        }
    }
    var announced: Int?
    if let announcement {
        let line = lines[announcement]
        announced = line.hasPrefix("Sentence: ") ? 1 : Int(line.dropFirst("Sentence 1 of ".count).prefix { $0.isNumber })
    }
    for (index, line) in lines.enumerated() where index >= start {
        if let v = value(line, after: "Phonemes:"), isBlock(index) {
            let durations = value(lines[index + 1], after: "Predicted durations:")?.split(separator: " ").map { Int32($0) }
            reply.sentences.append(Sentence(
                phonemes: v, durations: durations?.isEmpty == false && durations?.contains(nil) == false ? durations?.compactMap { $0 } : nil,
                pauseAfter: 0))
        }
        if let v = value(line, after: "Silence after it:"), previous(index, startsWith: "Audio: "), !reply.sentences.isEmpty {
            reply.sentences[reply.sentences.count - 1].pauseAfter = Double(v.replacingOccurrences(of: " s", with: "")) ?? 0
        }
    }
    if let announced, announced != reply.sentences.count { reply.sentences = [] }
    return reply
}

func units(route: String?, override: String?) -> KokoroAneComputeUnits? {
    if override == "cpu" { return .aneTailCpu }
    if override == "gpu" { return .aneTailGpu }
    if override != nil { return nil }
    guard let route else { return .default }
    func place(_ name: String) -> MLComputeUnits? {
        guard let range = route.range(of: "\(name) on ") else { return nil }
        let rest = route[range.upperBound...].prefix { $0 != "," }
        switch rest.trimmingCharacters(in: .whitespaces) {
        case "CPU": return .cpuOnly
        case "CPU and GPU": return .cpuAndGPU
        case "CPU and Neural Engine": return .cpuAndNeuralEngine
        case "any": return .all
        default: return nil
        }
    }
    guard let vocoder = place("vocoder"), let noise = place("noise"), let tail = place("tail") else { return nil }
    var units = KokoroAneComputeUnits()
    units.vocoder = vocoder
    units.noise = noise
    units.tail = tail
    return units
}

func label(_ unit: MLComputeUnits) -> String {
    switch unit {
    case .cpuOnly: "CPU"
    case .cpuAndGPU: "CPU and GPU"
    case .cpuAndNeuralEngine: "CPU and Neural Engine"
    default: "any"
    }
}

func pcm(_ data: Data) throws -> [Int16] {
    struct NotPCM: Error, CustomStringConvertible { let description: String }
    let bytes = [UInt8](data)
    func u32(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24 }
    func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
    guard bytes.count > 12, String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF" else { throw NotPCM(description: "not a WAV file") }
    var at = 12
    var bits = 0, channels = 0
    while at + 8 <= bytes.count {
        let id = String(bytes: bytes[at..<at + 4], encoding: .ascii) ?? ""
        let size = u32(at + 4)
        if id == "fmt " { channels = u16(at + 10); bits = u16(at + 22) }
        if id == "data" {
            guard bits == 16, channels == 1 else { throw NotPCM(description: "expected 16-bit mono, found \(bits)-bit \(channels) channels") }
            let end = min(at + 8 + size, bytes.count)
            return stride(from: at + 8, to: end - 1, by: 2).map { Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8) }
        }
        at += 8 + size + (size & 1)
    }
    throw NotPCM(description: "no audio data in the WAV file")
}

func encoded(_ samples: [Float], normalized: Bool) throws -> [Int16] {
    try pcm(AudioWAV.data(from: samples, sampleRate: Double(KokoroAneConstants.sampleRate), normalize: normalized))
}

func correlation(_ a: ArraySlice<Int16>, _ b: ArraySlice<Int16>) -> Double {
    var ab = 0.0, aa = 0.0, bb = 0.0
    for (x, y) in zip(a, b) { ab += Double(x) * Double(y); aa += Double(x) * Double(x); bb += Double(y) * Double(y) }
    return aa > 0 && bb > 0 ? ab / (aa * bb).squareRoot() : 0
}

func usage() -> Never {
    print("""
    usage:
      voice-replay <voice-dir> <report.txt> <audio.wav> [--route cpu|gpu] [--other-library]
      voice-replay <voice-dir> --phonemes <phonemes.txt> <audio.wav> [--voice af_heart] [--route cpu|gpu] [--normalized]
      voice-replay <voice-dir> <report.txt> --make <variant> <sentence> <out.wav>
    variants: \(variants.map(\.name).joined(separator: ", "))
    """)
    exit(2)
}

var setAside = 0
var setAsideShapes: Set<String> = []

var repaired = 0

func reportSetAside() {
    if repaired > 0 {
        print("NOTE: the voice library's own check repaired an empty step in \(repaired) of its render(s) during this replay: this Mac shows the fault right now.")
    }
    if setAside > 0 {
        print("NOTE: \(setAside) render(s) during this replay came out with an empty step (\(setAsideShapes.sorted().joined(separator: ", "))) and were set aside: this Mac shows the fault right now.")
    }
}

func stop(_ message: String) -> Never {
    reportSetAside()
    print(message)
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name) else { return nil }
    guard i + 1 < args.count, !args[i + 1].hasPrefix("--") else { usage() }
    let v = args[i + 1]
    args.removeSubrange(i...i + 1)
    return v
}

let normalized = flag("--normalized")
let otherLibrary = flag("--other-library")
let routeOverride = option("--route")
let voiceOverride = option("--voice")
let phonemesFile = option("--phonemes")
let make = option("--make")
guard args.count >= 2 else { usage() }
let voiceDir = URL(fileURLWithPath: args.removeFirst())
if normalized, phonemesFile == nil { stop("--normalized is for one sentence given with --phonemes.") }

var reply = Reply()
if let phonemesFile {
    let phonemes = try String(contentsOfFile: phonemesFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    reply.sentences = [Sentence(phonemes: phonemes, durations: nil, pauseAfter: 0)]
} else {
    reply = parseReport(try String(contentsOfFile: args.removeFirst(), encoding: .utf8))
}
if let voiceOverride { reply.voice = voiceOverride }
guard !reply.sentences.isEmpty else {
    stop("No sentences could be read unambiguously. Pass the report written beside the kept reply, or --phonemes.")
}
guard KokoroAneConstants.englishVoices.contains(reply.voice) else {
    stop("The voice is not one of the natural voice's English speakers. Pass --voice with the id the report names.")
}
if let long = reply.sentences.firstIndex(where: { KokoroAneVocab.phonemeLength($0.phonemes) > KokoroAneConstants.maxPhonemeLength }) {
    stop("Sentence \(long + 1) is longer than one model call, which this tool does not split.")
}
let library = reply.library?.split(separator: " ").first.map(String.init).flatMap { $0.count >= 7 && $0.allSatisfy(\.isHexDigit) ? $0 : nil }
if let library {
    print("voice library in the report: \(library); this tool: \(pinnedLibrary)")
    if !rendersAlike.contains(where: { $0.hasPrefix(library) || library.hasPrefix($0) }) {
        guard otherLibrary else {
            stop("The reply was made by another voice library build, so a match is not expected, and loading the voice with this one could change the installed models. Pass --other-library to replay it anyway; the numbers then name no step.")
        }
        print("NOTE: replaying with another voice library build; the numbers name no step.")
    }
} else if phonemesFile == nil {
    guard otherLibrary else {
        stop("The report does not name the voice library build that made the reply, and loading the voice with another build could change the installed models. Pass --other-library to replay it anyway.")
    }
    print("NOTE: the report does not name the voice library build; the numbers name no step unless a sentence matches.")
}
if let made = reply.macOS, made != ProcessInfo.processInfo.operatingSystemVersionString {
    print("NOTE: the reply was made on another macOS version; a bit-identical match is not expected.")
}
guard let computeUnits = units(route: reply.route, override: routeOverride) else {
    stop(routeOverride == nil ? "The report's voice route is not one this tool knows. Pass --route cpu or --route gpu." : "--route takes cpu or gpu.")
}
let repository = voiceDir.appendingPathComponent(Repo.kokoroAne.folderName)
let needed = ModelNames.KokoroAne.requiredModels.union(["\(reply.voice).bin", "\(KokoroAneConstants.defaultVoice).bin"])
guard needed.allSatisfy({ FileManager.default.fileExists(atPath: repository.appendingPathComponent($0).path) }) else {
    stop("No installed natural voice with this speaker in \(voiceDir.path). Pass the kokoro-voice folder under the app's models folder (README).")
}
let current = ModelNames.KokoroAne.requiredCoreMLModels.allSatisfy { name in
    let mil = try? Data(contentsOf: repository.appendingPathComponent(name).appendingPathComponent("model.mil"), options: .mappedIfSafe)
    return mil?.range(of: Data("[FlexibleShapeInformation =".utf8)) != nil
        && !FileManager.default.fileExists(atPath: repository.appendingPathComponent(name + ".pre-flexible-shape-migration").path)
}
guard current else {
    stop("The installed natural voice is older than this tool's voice library expects, and loading it would update it. Speak one reply with an up-to-date app first.")
}

let store = KokoroAneModelStore(directory: voiceDir, computeUnits: computeUnits, variant: .english, version: .legacy, vocoderPrecision: .float16)
try await store.loadIfNeeded()
let manager = KokoroAneManager(variant: .english, directory: voiceDir, computeUnits: computeUnits, modelStore: store)

print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(reply.sentences.count) sentence(s), voice \(reply.voice)")
print("route used: vocoder on \(label(computeUnits.vocoder)), noise on \(label(computeUnits.noise)), tail on \(label(computeUnits.tail))\(reply.route == nil && routeOverride == nil ? " (this OS's default)" : "")")

func agreement(_ a: [Float], _ b: [Float]) throws -> Double {
    guard a.count == b.count else { return 0 }
    return a.map(\.bitPattern) == b.map(\.bitPattern) ? 1 : try correlation(encoded(a, normalized: false)[...], encoded(b, normalized: false)[...])
}


func clean(_ phonemes: String, emptied: Set<String>) async throws -> Rendered {
    for _ in 0..<6 {
        let rendered = try await render(store, phonemes: phonemes, voice: reply.voice, emptied: emptied)
        if rendered.emptyFromModel.isEmpty { return rendered }
        setAside += 1
        setAsideShapes.insert(rendered.emptyFromModel.joined(separator: "+"))
    }
    stop("Six renders in a row came out with an empty step, so no clean render could be made here.")
}

var durationsDiffer = false
var normal: [[Float]] = []
var spread: [Double] = []
for (index, sentence) in reply.sentences.enumerated() {
    let own = [try await clean(sentence.phonemes, emptied: []), try await clean(sentence.phonemes, emptied: [])]
    if let reported = sentence.durations, reported != own[0].durations {
        durationsDiffer = true
        print("sentence \(index + 1): its predicted durations differ from the report's, so the difference starts before the alignment step, or the input differs.")
    }
    var library: [[Float]] = []
    for _ in 0..<3 {
        let result: KokoroAneSynthesisResult
        do {
            result = try await manager.synthesizeFromPhonemesDetailed(sentence.phonemes, voice: reply.voice)
        } catch KokoroAneError.emptyStageOutput {
            setAside += 1
            setAsideShapes.insert("a library render that stayed empty when run again")
            continue
        }
        if let check = result.stepCheck, check.outcome != .notNeeded {
            repaired += 1
        }
        let made = result.samples
        if try agreement(made, own[0].samples) < 0.9 {
            setAside += 1
            setAsideShapes.insert("a library render far from a clean one")
        } else {
            library.append(made)
        }
    }
    guard !library.isEmpty else { stop("SELF-CHECK FAILED: no render through the voice library came close to this tool's render of sentence \(index + 1).") }
    let ownSame = own[0].samples.map(\.bitPattern) == own[1].samples.map(\.bitPattern)
    let librarySame = try library.count > 1 && library.allSatisfy { try agreement($0, library[0]) == 1 }
    let matched = try library.contains { try agreement($0, own[0].samples) == 1 || agreement($0, own[1].samples) == 1 }
    if !matched, ownSame, librarySame {
        stop("SELF-CHECK FAILED: the voice library and this tool each render sentence \(index + 1) the same every time, but differently from each other, so this tool's copy of the chain no longer matches the library.")
    }
    let lowest = try (library + [own[1].samples]).map { try agreement($0, own[0].samples) }.min()!
    let closest = try library.map { try max(agreement($0, own[0].samples), agreement($0, own[1].samples)) }.max()!
    if !matched, closest < nearMatch {
        stop(String(format: "SELF-CHECK FAILED: no render through the voice library matches this tool's render of sentence %d, and the closest correlation is only %.5f.", index + 1, closest))
    }
    if lowest < 1 {
        print(String(format: "sentence %d: its clean renders vary slightly on this Mac (lowest correlation %.5f), so a match may be near rather than bit for bit.", index + 1, lowest))
    }
    normal.append(own[0].samples)
    spread.append(lowest)
}
print(spread.allSatisfy { $0 == 1 } ? "self-check: this tool renders as the voice library does, sample for sample"
    : "self-check: this tool renders as the voice library does, within this Mac's variation")


func pause(_ index: Int) -> Int { Int((reply.sentences[index].pauseAfter * Double(KokoroAneConstants.sampleRate)).rounded()) }

func whole(replacing index: Int, with samples: [Float]) -> [Float] {
    var out: [Float] = []
    for i in reply.sentences.indices {
        out += i == index ? samples : normal[i]
        out += [Float](repeating: 0, count: pause(i))
    }
    return out
}

func span(_ index: Int) -> Range<Int> {
    let start = (0..<index).reduce(0) { $0 + normal[$1].count + pause($1) }
    return start..<start + normal[index].count
}

if let make {
    guard let variant = variants.first(where: { $0.name == make }), args.count >= 2, let sentence = Int(args[0]),
          (1...reply.sentences.count).contains(sentence) else { usage() }
    let samples = try await clean(reply.sentences[sentence - 1].phonemes, emptied: variant.emptied).samples
    try AudioWAV.data(from: whole(replacing: sentence - 1, with: samples), sampleRate: Double(KokoroAneConstants.sampleRate), normalize: normalized)
        .write(to: URL(fileURLWithPath: args[1]))
    print("wrote \(args[1]) with \(variant.name) emptied in sentence \(sentence)")
    reportSetAside()
    exit(0)
}

guard let wavPath = args.first else { usage() }
let kept = try pcm(Data(contentsOf: URL(fileURLWithPath: wavPath)))
let expected = whole(replacing: -1, with: []).count
print("kept audio: \(kept.count) samples; a normal render of the same input: \(expected) samples")
let covered = reply.sentences.indices.first { span($0).upperBound + pause($0) == kept.count }
    ?? reply.sentences.indices.first { span($0).upperBound == kept.count }
guard let covered else {
    let durationsAgree = !durationsDiffer && reply.sentences.allSatisfy { $0.durations != nil }
    stop("The kept audio's length fits neither this input nor a leading run of its sentences. It was made from another input, by another voice library build or route"
        + (durationsAgree ? "." : ", or a step before the alignment step changed its length."))
}
if covered < reply.sentences.count - 1 {
    print("The kept audio holds the first \(covered + 1) of \(reply.sentences.count) sentences, as a reply kept while it was still playing does. Comparing those.")
}

var results: [String] = []
var matchedAny = false
for index in 0...covered {
    let range = span(index)
    print("\nsentence \(index + 1): samples \(range.lowerBound)..<\(range.upperBound)")
    var scores: [(name: String, identical: Bool, correlation: Double)] = []
    for variant in variants {
        let samples = variant.emptied.isEmpty ? normal[index] : try await clean(reply.sentences[index].phonemes, emptied: variant.emptied).samples
        let candidate = try encoded(whole(replacing: index, with: samples), normalized: normalized)
        let same = zip(candidate[range], kept[range]).filter { $0 == $1 }.count
        let score = (name: variant.name, identical: same == range.count, correlation: correlation(candidate[range], kept[range]))
        print("  " + variant.name.padding(toLength: 7, withPad: " ", startingAt: 0) + String(
            format: " identical samples %6.2f%%, correlation %7.4f%@  (%@)", 100 * Double(same) / Double(range.count),
            score.correlation, score.identical ? ", BIT-IDENTICAL" : "", variant.note))
        scores.append(score)
    }
    let exact = scores.filter(\.identical).map(\.name)
    let near = scores.filter { $0.correlation >= nearMatch }
    let nearOnly = near.count == 1 && scores.filter { $0.correlation < 0.9 }.count == scores.count - 1
    if !exact.isEmpty {
        results.append("sentence \(index + 1): " + exact.joined(separator: ", "))
    } else if nearOnly {
        results.append("sentence \(index + 1): \(near[0].name) (near" + (spread[index] < 1 ? ": this Mac's renders of it vary)" : ")"))
    } else {
        results.append("sentence \(index + 1): no variant matched")
    }
    matchedAny = matchedAny || !exact.isEmpty || nearOnly
}
reportSetAside()
print("\nRESULT: " + results.joined(separator: "; "))
if !matchedAny {
    print("No sentence matched any variant, not even a normal render: this Mac, macOS version, route or voice library build cannot reproduce the reply, or the change is in a step this tool does not empty.")
} else if results.contains(where: { $0.hasSuffix("no variant matched") }) {
    print("A sentence that matched no variant while others matched most likely changed in a step this tool does not empty.")
}
