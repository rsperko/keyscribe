import Accelerate
@preconcurrency import CoreML
import FluidAudio
import Foundation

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

let pinnedLibrary = "45656095521d78850951009a8e3ab5fdee7df748"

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

func render(_ store: KokoroAneModelStore, phonemes: String, voice: String, emptied: Set<String>) async throws -> [Float] {
    let vocab = try await store.vocabulary()
    let pack = try await store.voicePack(voice)
    let ids = try vocab.encode(phonemes)
    let (styleS, styleTimbre) = pack.slice(for: KokoroAneVocab.phonemeLength(phonemes))
    let idArr = try Arrays.i32(ids), mask = try Arrays.i32([Int32](repeating: 1, count: ids.count))
    let sArr = try Arrays.f16([1, 128], styleS)
    let tF32 = try Arrays.f32([1, 128], styleTimbre), tF16 = try Arrays.f16([1, 128], styleTimbre)
    let speed = try Arrays.f16([1], [KokoroAneConstants.defaultSpeed])
    func take16(_ p: MLFeatureProvider, _ key: String) throws -> MLMultiArray {
        let a = try Arrays.rebuild16(outputs(p, key))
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
    let d = try take16(post, "d"), tEn = try take16(post, "t_en")
    let alignment = try await predict(store.model(for: .alignment), ["pred_dur": try Arrays.i32(durations), "d": d, "t_en": tEn])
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
    return Arrays.read(outputs(tail, "audio"))
}

struct Sentence {
    var phonemes: String
    var pauseAfter: Double
}

struct Reply {
    var voice = "af_heart"
    var route: String?
    var library: String?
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
    var header: Int?
    for (index, line) in lines.enumerated() {
        if header == nil, let v = value(line, after: "Voice:"), next(index, startsWith: "Read by:") {
            reply.voice = v
            header = index
        }
        if let header, index > header, reply.sentences.isEmpty {
            if reply.route == nil, let v = value(line, after: "Voice route:") { reply.route = v }
            if reply.library == nil, let v = value(line, after: "FluidAudio:") { reply.library = v }
        }
        if let v = value(line, after: "Phonemes:"), next(index, startsWith: "Predicted durations:") {
            reply.sentences.append(Sentence(phonemes: v, pauseAfter: 0))
        }
        if let v = value(line, after: "Silence after it:"), previous(index, startsWith: "Audio: "), !reply.sentences.isEmpty {
            reply.sentences[reply.sentences.count - 1].pauseAfter = Double(v.replacingOccurrences(of: " s", with: "")) ?? 0
        }
    }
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
      voice-replay <voice-dir> <report.txt> <audio.wav> [--route cpu|gpu] [--normalized]
      voice-replay <voice-dir> --phonemes <phonemes.txt> <audio.wav> [--voice af_heart] [--route cpu|gpu] [--normalized]
      voice-replay <voice-dir> <report.txt> --make <variant> <sentence> <out.wav>
    variants: \(variants.map(\.name).joined(separator: ", "))
    """)
    exit(2)
}

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...i + 1)
    return v
}

let normalized = flag("--normalized")
let routeOverride = option("--route")
let voiceOverride = option("--voice")
let phonemesFile = option("--phonemes")
guard args.count >= 2 else { usage() }
let voiceDir = URL(fileURLWithPath: args.removeFirst())

var reply = Reply()
if let phonemesFile {
    let phonemes = try String(contentsOfFile: phonemesFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    reply.sentences = [Sentence(phonemes: phonemes, pauseAfter: 0)]
} else {
    reply = parseReport(try String(contentsOfFile: args.removeFirst(), encoding: .utf8))
}
if let voiceOverride { reply.voice = voiceOverride }
guard !reply.sentences.isEmpty else {
    print("No phonemes found. Pass the report written beside the kept reply, or --phonemes.")
    exit(1)
}
if let long = reply.sentences.firstIndex(where: { KokoroAneVocab.phonemeLength($0.phonemes) > KokoroAneConstants.maxPhonemeLength }) {
    print("Sentence \(long + 1) is longer than one model call, which this tool does not split. Stopping.")
    exit(1)
}

guard let computeUnits = units(route: reply.route, override: routeOverride) else {
    print(routeOverride.map { "--route takes cpu or gpu, not \($0)." } ?? "The report's voice route is not one this tool knows: \(reply.route ?? ""). Pass --route cpu or --route gpu.")
    exit(1)
}
let repository = voiceDir.appendingPathComponent(Repo.kokoroAne.folderName)
guard ModelNames.KokoroAne.requiredModels.allSatisfy({ FileManager.default.fileExists(atPath: repository.appendingPathComponent($0).path) }) else {
    print("No installed natural voice in \(voiceDir.path). Pass the kokoro-voice folder under the app's models folder (README).")
    exit(1)
}
let store = KokoroAneModelStore(directory: voiceDir, computeUnits: computeUnits, variant: .english, version: .legacy)
try await store.loadIfNeeded()
let manager = KokoroAneManager(variant: .english, directory: voiceDir, computeUnits: computeUnits, modelStore: store)
try await manager.initialize()

print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(reply.sentences.count) sentence(s), voice \(reply.voice)")
func label(_ unit: MLComputeUnits) -> String {
    switch unit {
    case .cpuOnly: "CPU"
    case .cpuAndGPU: "CPU and GPU"
    case .cpuAndNeuralEngine: "CPU and Neural Engine"
    default: "any"
    }
}
print("route used: vocoder on \(label(computeUnits.vocoder)), noise on \(label(computeUnits.noise)), tail on \(label(computeUnits.tail))\(reply.route == nil && routeOverride == nil ? " (this OS's default)" : "")")
if let library = reply.library {
    print("voice library in the report: \(library); this tool: \(pinnedLibrary)")
    if library != "unknown", !pinnedLibrary.hasPrefix(library), !library.hasPrefix(pinnedLibrary) {
        print("NOTE: the reply was made by another voice library build, so a bit-identical match is not expected. Report the numbers; they name no step.")
    }
}

var normal: [[Float]] = []
for (index, sentence) in reply.sentences.enumerated() {
    let library = try await manager.synthesizeFromPhonemesDetailed(sentence.phonemes, voice: reply.voice).samples
    let own = try await render(store, phonemes: sentence.phonemes, voice: reply.voice, emptied: [])
    guard own.map(\.bitPattern) == library.map(\.bitPattern) else {
        print("SELF-CHECK FAILED: sentence \(index + 1) rendered by this tool differs from the voice library's own render. Results would mean nothing. Stopping.")
        exit(1)
    }
    normal.append(own)
}
print("self-check: this tool's normal render matches the voice library's, sample for sample")

func whole(replacing index: Int, with samples: [Float]) -> [Float] {
    var out: [Float] = []
    for (i, sentence) in reply.sentences.enumerated() {
        out += i == index ? samples : normal[i]
        out += [Float](repeating: 0, count: Int((sentence.pauseAfter * Double(KokoroAneConstants.sampleRate)).rounded()))
    }
    return out
}

func span(_ index: Int) -> Range<Int> {
    var start = 0
    for i in 0..<index {
        start += normal[i].count + Int((reply.sentences[i].pauseAfter * Double(KokoroAneConstants.sampleRate)).rounded())
    }
    return start..<start + normal[index].count
}

if let make = option("--make") {
    guard let variant = variants.first(where: { $0.name == make }), args.count >= 2, let sentence = Int(args[0]),
          (1...reply.sentences.count).contains(sentence) else { usage() }
    let samples = try await render(store, phonemes: reply.sentences[sentence - 1].phonemes, voice: reply.voice, emptied: variant.emptied)
    try AudioWAV.data(from: whole(replacing: sentence - 1, with: samples), sampleRate: Double(KokoroAneConstants.sampleRate), normalize: normalized)
        .write(to: URL(fileURLWithPath: args[1]))
    print("wrote \(args[1]) with \(variant.name) emptied in sentence \(sentence)")
    exit(0)
}

guard let wavPath = args.first else { usage() }
let kept = try pcm(Data(contentsOf: URL(fileURLWithPath: wavPath)))
let expected = whole(replacing: -1, with: []).count
print("kept audio: \(kept.count) samples; a normal render of the same input: \(expected) samples")
let covered = reply.sentences.indices.first { span($0).upperBound + Int((reply.sentences[$0].pauseAfter * Double(KokoroAneConstants.sampleRate)).rounded()) == kept.count }
    ?? reply.sentences.indices.first { span($0).upperBound == kept.count }
guard let covered, !normalized || covered == reply.sentences.count - 1 else {
    print("The kept audio's length fits neither this input nor a leading run of its sentences. It was made from another input, or by another voice library build or route, so a replay cannot name a step.")
    exit(1)
}
if covered < reply.sentences.count - 1 {
    print("The kept audio holds the first \(covered + 1) of \(reply.sentences.count) sentences, as a reply kept while it was still playing does. Comparing those.")
}

var matches: [String] = []
var results: [String] = []
for index in 0...covered {
    let range = span(index)
    print("\nsentence \(index + 1): samples \(range.lowerBound)..<\(range.upperBound)")
    for variant in variants {
        let samples = variant.emptied.isEmpty ? normal[index] : try await render(store, phonemes: reply.sentences[index].phonemes, voice: reply.voice, emptied: variant.emptied)
        let candidate = try encoded(whole(replacing: index, with: samples), normalized: normalized)
        let same = zip(candidate[range], kept[range]).filter { $0 == $1 }.count
        let identical = same == range.count
        let line = "  " + variant.name.padding(toLength: 7, withPad: " ", startingAt: 0) + String(format: " identical samples %6.2f%%, correlation %7.4f%@  (%@)",
                          100 * Double(same) / Double(range.count), correlation(candidate[range], kept[range]),
                          identical ? ", BIT-IDENTICAL" : "", variant.note)
        print(line)
        if identical { matches.append(variant.name) }
    }
    results.append("sentence \(index + 1): " + (matches.isEmpty ? "no variant bit-identical" : matches.joined(separator: ", ")))
    matches = []
}
print("\nRESULT: " + results.joined(separator: "; "))
