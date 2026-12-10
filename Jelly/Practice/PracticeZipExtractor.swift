import Compression
import Foundation

enum PracticeZipError: LocalizedError {
    case invalidArchive
    case unsupportedCompression(UInt16)
    case decompressionFailed
    case unsafePath(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return "The .jellypractice file is not a valid ZIP archive."
        case .unsupportedCompression(let method):
            return "Unsupported ZIP compression method (\(method))."
        case .decompressionFailed:
            return "Failed to decompress an entry in the .jellypractice bundle."
        case .unsafePath(let path):
            return "Blocked unsafe path in bundle: \(path)"
        }
    }
}

/// Pure-Swift ZIP archive reader supporting Store (0) and Deflate (8) entries.
enum PracticeZipExtractor {
    private static let eocdSignature: UInt32 = 0x06054b50
    private static let centralSignature: UInt32 = 0x02014b50
    private static let localSignature: UInt32 = 0x04034b50

    static func extract(archiveData data: Data, to destinationDirectory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        guard let eocdOffset = findEOCD(in: data) else {
            throw PracticeZipError.invalidArchive
        }

        let entryCount = Int(readUInt16(data, at: eocdOffset + 10))
        let centralOffset = Int(readUInt32(data, at: eocdOffset + 16))
        guard centralOffset >= 0, centralOffset < data.count else {
            throw PracticeZipError.invalidArchive
        }

        var cursor = centralOffset
        for _ in 0..<entryCount {
            guard cursor + 46 <= data.count,
                  readUInt32(data, at: cursor) == centralSignature else {
                throw PracticeZipError.invalidArchive
            }

            let method = readUInt16(data, at: cursor + 10)
            let compressedSize = Int(readUInt32(data, at: cursor + 20))
            let uncompressedSize = Int(readUInt32(data, at: cursor + 24))
            let nameLen = Int(readUInt16(data, at: cursor + 28))
            let extraLen = Int(readUInt16(data, at: cursor + 30))
            let commentLen = Int(readUInt16(data, at: cursor + 32))
            let localHeaderOffset = Int(readUInt32(data, at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= data.count else { throw PracticeZipError.invalidArchive }
            let rawName = String(data: data.subdata(in: nameStart..<nameEnd), encoding: .utf8) ?? ""
            cursor = nameEnd + extraLen + commentLen

            if rawName.isEmpty || rawName.hasSuffix("/") {
                continue
            }
            if rawName.contains("..") || rawName.hasPrefix("/") {
                throw PracticeZipError.unsafePath(rawName)
            }

            guard localHeaderOffset + 30 <= data.count,
                  readUInt32(data, at: localHeaderOffset) == localSignature else {
                throw PracticeZipError.invalidArchive
            }
            let localNameLen = Int(readUInt16(data, at: localHeaderOffset + 26))
            let localExtraLen = Int(readUInt16(data, at: localHeaderOffset + 28))
            let payloadStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let payloadEnd = payloadStart + compressedSize
            guard payloadStart >= 0, payloadEnd <= data.count else {
                throw PracticeZipError.invalidArchive
            }

            let entryData: Data
            if method == 0 {
                entryData = data.subdata(in: payloadStart..<payloadEnd)
            } else if method == 8 {
                let compressed = data.subdata(in: payloadStart..<payloadEnd)
                entryData = try inflateDeflate(compressed, expectedSize: uncompressedSize)
            } else {
                throw PracticeZipError.unsupportedCompression(method)
            }

            let outURL = destinationDirectory.appendingPathComponent(rawName)
            try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try entryData.write(to: outURL, options: .atomic)
        }
    }

    private static func findEOCD(in data: Data) -> Int? {
        let minOffset = max(0, data.count - 65557)
        guard data.count >= 22 else { return nil }
        for offset in stride(from: data.count - 22, through: minOffset, by: -1) {
            if readUInt32(data, at: offset) == eocdSignature {
                return offset
            }
        }
        return nil
    }

    private static func inflateDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        if compressed.isEmpty { return Data() }
        let capacity = max(expectedSize, compressed.count * 4, 4096)
        var destination = Data(count: capacity)
        let decodedCount = compressed.withUnsafeBytes { srcPtr -> Int in
            guard let srcBase = srcPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            return destination.withUnsafeMutableBytes { dstPtr -> Int in
                guard let dstBase = dstPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                return compression_decode_buffer(dstBase, capacity, srcBase, compressed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard decodedCount > 0 || expectedSize == 0 else {
            throw PracticeZipError.decompressionFailed
        }
        destination.count = decodedCount
        return destination
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
