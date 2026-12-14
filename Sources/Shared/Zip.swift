import Foundation
import Compression

enum ThreeMFError: LocalizedError {
    case notZip
    case corrupt(String)
    case unsupported(String)
    case missing(String)

    var errorDescription: String? {
        switch self {
        case .notZip: return "This file is not a valid 3MF package (not a ZIP archive)."
        case .corrupt(let s): return "The 3MF package is damaged: \(s)"
        case .unsupported(let s): return "Unsupported 3MF content: \(s)"
        case .missing(let s): return "Missing part in 3MF package: \(s)"
        }
    }
}

/// Minimal read-only ZIP reader (stored + deflate, ZIP64 aware). Memory-maps the archive.
final class ZipArchive {
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let size: Int
        let localHeaderOffset: Int
    }

    let data: Data
    private(set) var entries: [String: Entry] = [:]   // key: normalized (lowercased, no leading "/")
    private(set) var orderedNames: [String] = []

    static func normalize(_ path: String) -> String {
        var p = path.removingPercentEncoding ?? path
        p = p.replacingOccurrences(of: "\\", with: "/")
        while p.hasPrefix("/") { p.removeFirst() }
        return p.lowercased()
    }

    init(url: URL) throws {
        data = try Data(contentsOf: url, options: .alwaysMapped)
        try readDirectory()
    }

    func entry(_ path: String) -> Entry? { entries[ZipArchive.normalize(path)] }

    private func readDirectory() throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let n = raw.count
            guard n >= 22, let base = raw.baseAddress else { throw ThreeMFError.notZip }
            func u16(_ o: Int) -> Int { Int(base.loadUnaligned(fromByteOffset: o, as: UInt16.self).littleEndian) }
            func u32(_ o: Int) -> Int { Int(base.loadUnaligned(fromByteOffset: o, as: UInt32.self).littleEndian) }
            func u64(_ o: Int) -> Int { Int(base.loadUnaligned(fromByteOffset: o, as: UInt64.self).littleEndian) }

            // Locate End Of Central Directory record.
            var eocd = -1
            var i = n - 22
            let lowest = max(0, n - 22 - 65535)
            while i >= lowest {
                if u32(i) == 0x06054b50 { eocd = i; break }
                i -= 1
            }
            guard eocd >= 0 else { throw ThreeMFError.notZip }

            var count = u16(eocd + 10)
            var cdOffset = u32(eocd + 16)

            // ZIP64
            if eocd >= 20, u32(eocd - 20) == 0x07064b50 {
                let z64 = u64(eocd - 20 + 8)
                if z64 >= 0, z64 + 56 <= n, u32(z64) == 0x06064b50 {
                    count = u64(z64 + 32)
                    cdOffset = u64(z64 + 48)
                }
            }

            var p = cdOffset
            for _ in 0..<count {
                guard p + 46 <= n, u32(p) == 0x02014b50 else { throw ThreeMFError.corrupt("bad central directory") }
                let method = UInt16(u16(p + 10))
                var csize = u32(p + 20)
                var usize = u32(p + 24)
                let nameLen = u16(p + 28)
                let extraLen = u16(p + 30)
                let commentLen = u16(p + 32)
                var local = u32(p + 42)
                guard p + 46 + nameLen + extraLen <= n else { throw ThreeMFError.corrupt("bad entry") }
                let nameBuf = UnsafeRawBufferPointer(start: base + p + 46, count: nameLen)
                let name = String(decoding: nameBuf, as: UTF8.self)

                // ZIP64 extended info
                var e = p + 46 + nameLen
                let eEnd = e + extraLen
                while e + 4 <= eEnd {
                    let id = u16(e), sz = u16(e + 2)
                    if id == 0x0001 {
                        var q = e + 4
                        if usize == 0xFFFF_FFFF, q + 8 <= e + 4 + sz { usize = u64(q); q += 8 }
                        if csize == 0xFFFF_FFFF, q + 8 <= e + 4 + sz { csize = u64(q); q += 8 }
                        if local == 0xFFFF_FFFF, q + 8 <= e + 4 + sz { local = u64(q); q += 8 }
                    }
                    e += 4 + sz
                }

                let entry = Entry(name: name, method: method, compressedSize: csize, size: usize, localHeaderOffset: local)
                let key = ZipArchive.normalize(name)
                entries[key] = entry
                orderedNames.append(name)
                p += 46 + nameLen + extraLen + commentLen
            }
        }
    }

    /// Decompresses an entry fully into memory.
    func extract(_ entry: Entry) throws -> Data {
        if entry.size == 0 { return Data() }
        guard entry.size < 3_000_000_000 else { throw ThreeMFError.unsupported("part too large") }
        return try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Data in
            let n = raw.count
            guard let base = raw.baseAddress else { throw ThreeMFError.notZip }
            let lh = entry.localHeaderOffset
            guard lh + 30 <= n, base.loadUnaligned(fromByteOffset: lh, as: UInt32.self).littleEndian == 0x04034b50 else {
                throw ThreeMFError.corrupt("bad local header for \(entry.name)")
            }
            let nameLen = Int(base.loadUnaligned(fromByteOffset: lh + 26, as: UInt16.self).littleEndian)
            let extraLen = Int(base.loadUnaligned(fromByteOffset: lh + 28, as: UInt16.self).littleEndian)
            let start = lh + 30 + nameLen + extraLen
            guard start + entry.compressedSize <= n else { throw ThreeMFError.corrupt("truncated \(entry.name)") }
            let src = (base + start).assumingMemoryBound(to: UInt8.self)

            switch entry.method {
            case 0:
                return Data(bytes: src, count: entry.size)
            case 8:
                var out = Data(count: entry.size)
                let written = out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
                    compression_decode_buffer(dst.baseAddress!.assumingMemoryBound(to: UInt8.self), entry.size,
                                              src, entry.compressedSize, nil, COMPRESSION_ZLIB)
                }
                guard written == entry.size else { throw ThreeMFError.corrupt("could not inflate \(entry.name)") }
                return out
            default:
                throw ThreeMFError.unsupported("compression method \(entry.method)")
            }
        }
    }

    func extract(path: String) throws -> Data {
        guard let e = entry(path) else { throw ThreeMFError.missing(path) }
        return try extract(e)
    }
}
