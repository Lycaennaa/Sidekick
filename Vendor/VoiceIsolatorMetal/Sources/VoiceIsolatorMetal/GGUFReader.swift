import Foundation

/// Zero-copy mmap GGUF v3 reader tailored for Inworld Voice Isolator F32 checkpoints.
public final class GGUFReader {
    public struct TensorInfo: Sendable {
        public let name: String
        public let dims: [Int]      // GGUF order: dims[0] is innermost (contiguous)
        public let ggmlType: UInt32 // 0 = F32, 1 = F16
        public let byteOffset: Int  // relative to tensorDataOffset
        public let elementCount: Int
    }

    private let mappedData: Data
    public let tensorDataOffset: Int
    public let tensors: [String: TensorInfo]
    public let embeddedConfigJSON: Data

    public init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        self.mappedData = data

        var cursor = 0
        func ensure(_ count: Int) throws {
            guard count >= 0, count <= data.count - cursor else {
                throw VoiceIsolatorError.invalidFormat("Unexpected EOF at offset \(cursor)")
            }
        }
        func read<T>(_ type: T.Type) throws -> T {
            let size = MemoryLayout<T>.stride
            try ensure(size)
            let value = data.withUnsafeBytes { raw in
                raw.loadUnaligned(fromByteOffset: cursor, as: T.self)
            }
            cursor += size
            return value
        }
        func readUInt32LE() throws -> UInt32 {
            UInt32(littleEndian: try read(UInt32.self))
        }
        func readUInt64LE() throws -> UInt64 {
            UInt64(littleEndian: try read(UInt64.self))
        }
        func readCount(_ label: String) throws -> Int {
            let raw = try readUInt64LE()
            guard let value = Int(exactly: raw) else {
                throw VoiceIsolatorError.invalidFormat("GGUF \(label) overflows Int: \(raw)")
            }
            return value
        }
        func readString() throws -> String {
            let len = try readCount("string length")
            try ensure(len)
            let sub = data.subdata(in: cursor..<(cursor + len))
            cursor += len
            return String(decoding: sub, as: UTF8.self)
        }
        func skipValue(_ vtype: UInt32, depth: Int = 0) throws -> Any? {
            guard depth <= 8 else {
                throw VoiceIsolatorError.invalidFormat("GGUF metadata array nesting too deep")
            }
            switch vtype {
            case 0: return try read(UInt8.self)
            case 1: return try read(Int8.self)
            case 2: return UInt16(littleEndian: try read(UInt16.self))
            case 3: return Int16(littleEndian: try read(Int16.self))
            case 4: return try readUInt32LE()
            case 5: return Int32(littleEndian: try read(Int32.self))
            case 6: return Float(bitPattern: try readUInt32LE())
            case 7: return try read(UInt8.self) != 0
            case 8: return try readString()
            case 9:
                let elemType = try readUInt32LE()
                let count = try readCount("array length")
                guard count <= data.count - cursor else {
                    throw VoiceIsolatorError.invalidFormat("GGUF array length \(count) exceeds remaining file bytes")
                }
                if elemType == 0 {
                    // Fast path for byte arrays (embedded_files.data)
                    try ensure(count)
                    let bytes = data.subdata(in: cursor..<(cursor + count))
                    cursor += count
                    return bytes
                }
                var arr: [Any] = []
                arr.reserveCapacity(min(count, 64))
                for _ in 0..<count {
                    if let v = try skipValue(elemType, depth: depth + 1) {
                        if arr.count < 64 { arr.append(v) }
                    }
                }
                return arr
            case 10: return try readUInt64LE()
            case 11: return Int64(littleEndian: try read(Int64.self))
            case 12: return Double(bitPattern: try readUInt64LE())
            default:
                throw VoiceIsolatorError.invalidFormat("Unknown GGUF metadata type \(vtype)")
            }
        }

        try ensure(4)
        let magic = data.subdata(in: 0..<4)
        cursor = 4
        guard magic == Data("GGUF".utf8) else {
            throw VoiceIsolatorError.invalidFormat("Not a GGUF file")
        }
        let version = try readUInt32LE()
        guard version == 3 else {
            throw VoiceIsolatorError.invalidFormat("Unsupported GGUF version \(version)")
        }
        let tensorCount = try readCount("tensor count")
        let kvCount = try readCount("KV count")
        guard kvCount <= data.count / 12 else {
            throw VoiceIsolatorError.invalidFormat("GGUF KV count \(kvCount) exceeds file bounds")
        }
        guard tensorCount <= data.count / 24 else {
            throw VoiceIsolatorError.invalidFormat("GGUF tensor count \(tensorCount) exceeds file bounds")
        }

        var alignment = 32
        var embeddedData: Data?
        var embeddedNames: [String] = []
        var embeddedOffsets: [Int] = []

        for _ in 0..<kvCount {
            let key = try readString()
            let vtype = try readUInt32LE()
            let val = try skipValue(vtype)
            if key == "general.alignment" {
                guard let a = val as? UInt32, a > 0 else {
                    throw VoiceIsolatorError.invalidFormat("Invalid GGUF general.alignment metadata")
                }
                alignment = Int(a)
            } else if key == "audiocpp.embedded_files.data" {
                guard let d = val as? Data else {
                    throw VoiceIsolatorError.invalidFormat("Invalid GGUF audiocpp.embedded_files.data metadata")
                }
                embeddedData = d
            } else if key == "audiocpp.embedded_files.names" {
                guard let arr = val as? [Any] else {
                    throw VoiceIsolatorError.invalidFormat("Invalid GGUF audiocpp.embedded_files.names metadata")
                }
                var names: [String] = []
                names.reserveCapacity(arr.count)
                for elem in arr {
                    guard let name = elem as? String else {
                        throw VoiceIsolatorError.invalidFormat("Non-string entry in GGUF audiocpp.embedded_files.names")
                    }
                    names.append(name)
                }
                embeddedNames = names
            } else if key == "audiocpp.embedded_files.offsets" {
                guard let arr = val as? [Any] else {
                    throw VoiceIsolatorError.invalidFormat("Invalid GGUF audiocpp.embedded_files.offsets metadata")
                }
                var offsets: [Int] = []
                offsets.reserveCapacity(arr.count)
                for elem in arr {
                    let parsed: Int?
                    if let u = elem as? UInt64 {
                        parsed = Int(exactly: u)
                    } else if let i = elem as? Int64 {
                        parsed = i >= 0 ? Int(exactly: i) : nil
                    } else if let u = elem as? UInt32 {
                        parsed = Int(exactly: u)
                    } else if let i = elem as? Int32 {
                        parsed = i >= 0 ? Int(exactly: i) : nil
                    } else {
                        parsed = nil
                    }
                    guard let offset = parsed else {
                        throw VoiceIsolatorError.invalidFormat("Invalid offset in GGUF audiocpp.embedded_files.offsets")
                    }
                    offsets.append(offset)
                }
                embeddedOffsets = offsets
            }
        }

        guard let allEmbedded = embeddedData else {
            throw VoiceIsolatorError.invalidFormat("GGUF missing audiocpp.embedded_files.data")
        }
        if let idx = embeddedNames.firstIndex(of: "config.json") {
            guard idx + 1 < embeddedOffsets.count else {
                throw VoiceIsolatorError.invalidFormat("GGUF embedded file offsets missing range for config.json")
            }
            let start = embeddedOffsets[idx]
            let end = embeddedOffsets[idx + 1]
            guard start >= 0, end >= start, end <= allEmbedded.count else {
                throw VoiceIsolatorError.invalidFormat(
                    "Invalid GGUF embedded config.json range \(start)..<\(end) for \(allEmbedded.count) bytes"
                )
            }
            self.embeddedConfigJSON = allEmbedded.subdata(in: start..<end)
        } else if !embeddedNames.isEmpty {
            throw VoiceIsolatorError.invalidFormat("GGUF embedded files missing config.json")
        } else {
            self.embeddedConfigJSON = allEmbedded
        }

        var map: [String: TensorInfo] = [:]
        map.reserveCapacity(tensorCount)
        for _ in 0..<tensorCount {
            let name = try readString()
            let ndims = Int(try readUInt32LE())
            guard ndims <= 16 else {
                throw VoiceIsolatorError.invalidFormat("GGUF tensor \(name) has unsupported rank \(ndims)")
            }
            var dims: [Int] = []
            dims.reserveCapacity(ndims)
            var elems = 1
            for _ in 0..<ndims {
                let d = try readCount("tensor dimension")
                dims.append(d)
                let (nextElems, overflow) = elems.multipliedReportingOverflow(by: d)
                guard !overflow else {
                    throw VoiceIsolatorError.invalidFormat("GGUF tensor \(name) element count overflow")
                }
                elems = nextElems
            }
            let ggmlType = try readUInt32LE()
            let offset = try readCount("tensor byte offset")
            map[name] = TensorInfo(
                name: name,
                dims: dims,
                ggmlType: ggmlType,
                byteOffset: offset,
                elementCount: elems
            )
        }
        self.tensors = map
        let rem = cursor % alignment
        let pad = rem == 0 ? 0 : (alignment - rem)
        let (alignedOffset, offsetOverflow) = cursor.addingReportingOverflow(pad)
        guard !offsetOverflow else {
            throw VoiceIsolatorError.invalidFormat("GGUF tensor data offset overflow")
        }
        if tensorCount > 0 && alignedOffset > data.count {
            throw VoiceIsolatorError.invalidFormat("GGUF tensor data offset \(alignedOffset) exceeds file size \(data.count)")
        }
        self.tensorDataOffset = alignedOffset
    }

    public func decodeConfig() throws -> VoiceIsolatorConfig {
        try JSONDecoder().decode(VoiceIsolatorConfig.self, from: embeddedConfigJSON)
    }

    public func readF32(_ name: String, expectedCount: Int? = nil) throws -> [Float] {
        let key = tensors[name] != nil ? name : "weights/\(name)"
        guard let info = tensors[key] else {
            throw VoiceIsolatorError.missingTensor(name)
        }
        guard info.ggmlType == 0 else {
            throw VoiceIsolatorError.invalidFormat("Expected F32 tensor for \(key), got type \(info.ggmlType)")
        }
        if let expectedCount, info.elementCount != expectedCount {
            throw VoiceIsolatorError.invalidFormat(
                "Tensor \(key) element count \(info.elementCount) != expected \(expectedCount)"
            )
        }
        let (start, startOverflow) = tensorDataOffset.addingReportingOverflow(info.byteOffset)
        let (byteCount, bytesOverflow) = info.elementCount.multipliedReportingOverflow(by: MemoryLayout<Float>.stride)
        let (end, endOverflow) = start.addingReportingOverflow(byteCount)
        guard !startOverflow, !bytesOverflow, !endOverflow, start >= 0, byteCount >= 0, end <= mappedData.count else {
            throw VoiceIsolatorError.invalidFormat("Tensor \(key) out of file bounds")
        }
        var out = [Float](repeating: 0, count: info.elementCount)
        if byteCount > 0 {
            mappedData.withUnsafeBytes { src in
                out.withUnsafeMutableBytes { dst in
                    _ = memcpy(dst.baseAddress!, src.baseAddress!.advanced(by: start), byteCount)
                }
            }
        }
        guard out.allSatisfy(\.isFinite) else {
            throw VoiceIsolatorError.invalidFormat("Tensor \(key) contains non-finite values")
        }
        return out
    }
}
