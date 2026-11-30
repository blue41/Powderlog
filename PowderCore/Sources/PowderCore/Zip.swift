import Compression
import Foundation

/// The small part of the zip format that activity backups need: entries that are stored or deflated,
/// located through the central directory. Encrypted, split and zip64 archives are refused.
enum Zip {
    enum Failure: Error, LocalizedError {
        case notZip
        case unsupported(String)
        case damaged(String)

        var errorDescription: String? {
            switch self {
            case .notZip: "This is not a zip archive."
            case .unsupported(let what): "This archive uses \(what), which is not supported."
            case .damaged(let what): "This archive is damaged: \(what)."
            }
        }
    }

    struct Entry: Hashable, Sendable {
        var name: String
        var method: UInt16
        var compressedSize: Int
        var size: Int
        var localOffset: Int
        var encrypted: Bool

        var isDirectory: Bool { name.hasSuffix("/") }
        /// The file name without any folders in front of it.
        var baseName: String { name.split(separator: "/").last.map(String.init) ?? name }
    }

    /// Largest single entry that will be unpacked, a guard against archives built to exhaust memory.
    static let maxEntrySize = 256 << 20

    static func looksLikeZip(_ data: Data) -> Bool { data.count > 22 && data.prefix(2) == Data([0x50, 0x4B]) }

    private static func u16(_ d: Data, _ at: Int) -> Int { Int(d[d.startIndex + at]) | Int(d[d.startIndex + at + 1]) << 8 }
    private static func u32(_ d: Data, _ at: Int) -> Int { u16(d, at) | u16(d, at + 2) << 16 }

    /// Lists the archive's entries from its central directory.
    static func entries(_ data: Data) throws -> [Entry] {
        guard looksLikeZip(data) else { throw Failure.notZip }
        // The end record sits in the last 22 bytes plus an optional comment of up to 65,535 bytes.
        var end = -1
        var i = data.count - 22
        let floor = max(0, data.count - 22 - 65_535)
        while i >= floor {
            if u32(data, i) == 0x0605_4B50 { end = i; break }
            i -= 1
        }
        guard end >= 0 else { throw Failure.damaged("no directory found") }
        let count = u16(data, end + 10), size = u32(data, end + 12), offset = u32(data, end + 16)
        // Compared as UInt32 so this also compiles for the watch, where Int is 32 bits wide.
        if count == 0xFFFF || UInt32(truncatingIfNeeded: offset) == UInt32.max { throw Failure.unsupported("the zip64 format") }
        guard offset + size <= data.count else { throw Failure.damaged("directory out of range") }

        var out: [Entry] = []
        var p = offset
        for _ in 0..<count {
            guard p + 46 <= data.count, u32(data, p) == 0x0201_4B50 else { throw Failure.damaged("bad directory entry") }
            let flags = u16(data, p + 8)
            let nameLen = u16(data, p + 28), extraLen = u16(data, p + 30), commentLen = u16(data, p + 32)
            guard p + 46 + nameLen <= data.count else { throw Failure.damaged("bad entry name") }
            let nameData = data.subdata(in: (data.startIndex + p + 46)..<(data.startIndex + p + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: Unicode.ASCII.self)
            out.append(Entry(
                name: name, method: UInt16(u16(data, p + 10)), compressedSize: u32(data, p + 20), size: u32(data, p + 24), localOffset: u32(data, p + 42),
                encrypted: flags & 1 == 1))
            p += 46 + nameLen + extraLen + commentLen
        }
        return out
    }

    /// Unpacks one entry.
    static func extract(_ e: Entry, from data: Data) throws -> Data {
        if e.encrypted { throw Failure.unsupported("encryption") }
        guard e.size <= maxEntrySize else { throw Failure.unsupported("a file larger than \(maxEntrySize >> 20) MB") }
        let h = e.localOffset
        guard h + 30 <= data.count, u32(data, h) == 0x0403_4B50 else { throw Failure.damaged("bad file header") }
        let start = h + 30 + u16(data, h + 26) + u16(data, h + 28)
        guard start + e.compressedSize <= data.count else { throw Failure.damaged("file runs past the end") }
        let body = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + e.compressedSize))
        switch e.method {
        case 0:
            return body
        case 8:
            guard e.size > 0 else { return Data() }
            var out = Data(count: e.size)
            let written = out.withUnsafeMutableBytes { dst in
                body.withUnsafeBytes { src in
                    compression_decode_buffer(
                        dst.bindMemory(to: UInt8.self).baseAddress!, e.size, src.bindMemory(to: UInt8.self).baseAddress!, body.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard written == e.size else { throw Failure.damaged("\(e.baseName) did not unpack cleanly") }
            return out
        default:
            throw Failure.unsupported("compression method \(e.method)")
        }
    }
}
