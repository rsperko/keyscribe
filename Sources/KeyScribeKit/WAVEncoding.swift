import Foundation

public enum WAVEncoding {
    public static func pcm16(_ samples: [Float], sampleRate: Int) -> Data {
        let sampleBytes = samples.count * MemoryLayout<Int16>.size
        let headerBytes = 44
        var wav = Data()
        wav.reserveCapacity(headerBytes + sampleBytes)

        func appendLE<Integer: FixedWidthInteger>(_ value: Integer) {
            withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
        }

        wav.append(contentsOf: "RIFF".utf8)
        appendLE(UInt32(36 + sampleBytes))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(UInt16(1))
        appendLE(UInt32(sampleRate))
        appendLE(UInt32(sampleRate * 2))
        appendLE(UInt16(2))
        appendLE(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        appendLE(UInt32(sampleBytes))

        wav.count += sampleBytes
        wav.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for (index, sample) in samples.enumerated() {
                let clamped = sample.isNaN ? 0 : min(max(sample, -1), 1)
                let encoded = Int16((clamped * Float(Int16.max)).rounded()).littleEndian
                bytes.storeBytes(of: encoded, toByteOffset: headerBytes + index * 2, as: Int16.self)
            }
        }
        return wav
    }
}
