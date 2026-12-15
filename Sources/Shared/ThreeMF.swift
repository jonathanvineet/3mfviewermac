import Foundation
import simd

// MARK: - Model

final class MeshData {
    var positions: [Float] = []          // packed xyz
    var indices: [UInt32] = []           // 3 per triangle
    var triangleColors: [UInt32]? = nil  // per-triangle index into document color table, or noColor
    static let noColor: UInt32 = .max

    var triangleCount: Int { indices.count / 3 }
}

struct ComponentRef {
    var path: String?          // normalized part path (nil = same part)
    var objectID: Int
    var transform: simd_float4x4
}

final class ObjectResource {
    let id: Int
    var name: String?
    var mesh: MeshData?
    var components: [ComponentRef] = []
    var colorIndex: UInt32 = MeshData.noColor   // from object pid/pindex
    init(id: Int) { self.id = id }
}

struct BuildItem {
    var objectID: Int
    var path: String?
    var transform: simd_float4x4
}

final class ModelPart {
    let path: String
    var objects: [Int: ObjectResource] = [:]
    var build: [BuildItem] = []
    var unitScale: Float = 1   // to millimetres
    init(path: String) { self.path = path }
}

// MARK: - Document

final class ThreeMFDocument {
    let url: URL
    let archive: ZipArchive
    let rootPath: String
    private(set) var parts: [String: ModelPart] = [:]
    private(set) var colors: [SIMD4<Float>] = []
    private var colorLookup: [UInt32: UInt32] = [:]
    /// Bambu/Orca: root object id -> filament color
    private(set) var slicerObjectColors: [Int: SIMD4<Float>] = [:]
    /// Bambu/Orca: root object id -> (component object id -> filament color) for multi-part objects
    private(set) var slicerPartColors: [Int: [Int: SIMD4<Float>]] = [:]

    var root: ModelPart { parts[rootPath]! }

    init(url: URL) throws {
        self.url = url
        archive = try ZipArchive(url: url)

        var rootPath: String? = nil
        if let rels = try? archive.extract(path: "_rels/.rels") {
            for rel in SimpleXML.elements(named: "Relationship", in: rels) {
                if let type = rel["Type"], type.hasSuffix("/3dmodel"), let target = rel["Target"] {
                    rootPath = ZipArchive.normalize(target)
                }
            }
        }
        if rootPath == nil || archive.entries[rootPath!] == nil {
            if archive.entries["3d/3dmodel.model"] != nil {
                rootPath = "3d/3dmodel.model"
            } else {
                rootPath = archive.entries.keys.sorted().first { $0.hasSuffix(".model") }
            }
        }
        guard let rp = rootPath else { throw ThreeMFError.missing("3D model part") }
        self.rootPath = rp
        _ = try part(rp)
        loadSlicerColors()
    }

    /// Loads (and caches) a model part.
    func part(_ path: String) throws -> ModelPart {
        let key = ZipArchive.normalize(path)
        if let p = parts[key] { return p }
        let data = try archive.extract(path: key)
        let part = ModelPart(path: key)
        var parser = ModelParser(document: self, part: part)
        data.withUnsafeBytes { raw in
            if let b = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                parser.parse(b, b + raw.count)
            }
        }
        parts[key] = part
        return part
    }

    func addColor(_ c: SIMD4<Float>) -> UInt32 {
        let q = simd_clamp(c, SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 1)) * 255
        let key = UInt32(q.x) << 24 | UInt32(q.y) << 16 | UInt32(q.z) << 8 | UInt32(q.w)
        if let i = colorLookup[key] { return i }
        let i = UInt32(colors.count)
        colors.append(c)
        colorLookup[key] = i
        return i
    }

    /// Total uncompressed size of all model parts (for deciding whether rendering is cheap).
    var totalModelBytes: Int {
        archive.entries.values.filter { $0.name.lowercased().hasSuffix(".model") }.reduce(0) { $0 + $1.size }
    }

    // MARK: Slicer metadata (Bambu Studio / Orca Slicer)

    private func loadSlicerColors() {
        guard let settings = try? archive.extract(path: "Metadata/project_settings.config"),
              let json = try? JSONSerialization.jsonObject(with: settings) as? [String: Any],
              let filament = json["filament_colour"] as? [String] else { return }
        let palette = filament.compactMap { parseHexColor($0) }
        guard !palette.isEmpty else { return }
        func color(_ extruder: Int) -> SIMD4<Float> { palette[max(0, min(palette.count - 1, extruder - 1))] }

        var objectExtruder: [Int: Int] = [:]
        var partExtruders: [Int: [(partID: Int, extruder: Int)]] = [:]   // object id -> parts in file order
        if let cfg = try? archive.extract(path: "Metadata/model_settings.config") {
            // <object id="N"><metadata key="extruder" value="E"/>
            //   <part id="P"><metadata key="extruder" value="E2"/></part> ...
            var current: Int? = nil
            var part: Int? = nil
            SimpleXML.scan(cfg) { name, attrs, isClose in
                if name == "object" {
                    current = isClose ? nil : attrs["id"].flatMap { Int($0) }
                } else if name == "part" {
                    part = isClose ? nil : attrs["id"].flatMap { Int($0) }
                } else if name == "metadata", !isClose, let c = current, attrs["key"] == "extruder",
                          let v = attrs["value"].flatMap({ Int($0) }) {
                    if let p = part {
                        if v > 0 { partExtruders[c, default: []].append((p, v)) }   // 0 = inherit from object
                    } else if objectExtruder[c] == nil {
                        objectExtruder[c] = v
                    }
                }
            }
        }
        for item in root.build {
            let objColor = color(objectExtruder[item.objectID] ?? 1)
            slicerObjectColors[item.objectID] = objColor
            guard let parts = partExtruders[item.objectID],
                  let obj = root.objects[item.objectID], !obj.components.isEmpty else { continue }
            // Bambu/Orca write <part id> = the component's object id; fall back to component order.
            let ids = Set(obj.components.map(\.objectID))
            var map: [Int: SIMD4<Float>] = [:]
            for (i, p) in parts.enumerated() {
                if ids.contains(p.partID) {
                    map[p.partID] = color(p.extruder)
                } else if i < obj.components.count {
                    map[obj.components[i].objectID] = color(p.extruder)
                }
            }
            slicerPartColors[item.objectID] = map
        }
    }

    // MARK: Thumbnails

    /// Returns the embedded thumbnail PNG/JPEG data, if the package has one.
    func embeddedThumbnailData() -> Data? { ThreeMFDocument.embeddedThumbnailData(in: archive) }

    static func embeddedThumbnailData(in archive: ZipArchive) -> Data? {
        var candidates: [String] = []
        if let rels = try? archive.extract(path: "_rels/.rels") {
            for rel in SimpleXML.elements(named: "Relationship", in: rels) {
                if let type = rel["Type"], type.lowercased().hasSuffix("/thumbnail"), let t = rel["Target"] {
                    candidates.append(t)
                }
            }
        }
        candidates += ["Metadata/plate_1.png", "Metadata/thumbnail.png", "Metadata/thumbnail.jpg", "Metadata/top_1.png"]
        for c in candidates {
            if let e = archive.entry(c), e.size > 0, e.size < 20_000_000, let d = try? archive.extract(e) { return d }
        }
        return nil
    }
}

func parseHexColor(_ s: String) -> SIMD4<Float>? {
    var hex = s.trimmingCharacters(in: .whitespaces)
    if hex.hasPrefix("#") { hex.removeFirst() }
    guard hex.count == 6 || hex.count == 8, let v = UInt64(hex, radix: 16) else { return nil }
    if hex.count == 6 {
        return SIMD4(Float((v >> 16) & 0xFF) / 255, Float((v >> 8) & 0xFF) / 255, Float(v & 0xFF) / 255, 1)
    }
    return SIMD4(Float((v >> 24) & 0xFF) / 255, Float((v >> 16) & 0xFF) / 255, Float((v >> 8) & 0xFF) / 255, Float(v & 0xFF) / 255)
}

/// 3MF transform "m00 m01 m02 m10 m11 m12 m20 m21 m22 m30 m31 m32" (row-vector convention).
func parseTransform(_ s: String) -> simd_float4x4 {
    let v = s.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }).compactMap { Float($0) }
    guard v.count == 12 else { return matrix_identity_float4x4 }
    return simd_float4x4(columns: (
        SIMD4(v[0], v[1], v[2], 0),
        SIMD4(v[3], v[4], v[5], 0),
        SIMD4(v[6], v[7], v[8], 0),
        SIMD4(v[9], v[10], v[11], 1)))
}

// MARK: - Fast model parser

private let powersOf10: [Double] = (0...40).map { pow(10.0, Double($0)) }

@inline(__always) private func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 }
@inline(__always) private func isDigit(_ c: UInt8) -> Bool { c &- 0x30 < 10 }

@inline(__always) private func parseFloat(_ p: UnsafePointer<UInt8>, _ n: Int) -> Float {
    var i = 0
    while i < n && isSpace(p[i]) { i += 1 }
    var neg = false
    if i < n && (p[i] == 0x2D || p[i] == 0x2B) { neg = p[i] == 0x2D; i += 1 }
    var mant: UInt64 = 0
    var digits = 0
    var exp = 0
    while i < n && isDigit(p[i]) {
        if digits < 18 { mant = mant &* 10 &+ UInt64(p[i] &- 0x30); if mant > 0 { digits += 1 } } else { exp += 1 }
        i += 1
    }
    if i < n && p[i] == 0x2E {
        i += 1
        while i < n && isDigit(p[i]) {
            if digits < 18 { mant = mant &* 10 &+ UInt64(p[i] &- 0x30); if mant > 0 { digits += 1 }; exp -= 1 }
            i += 1
        }
    }
    if i < n && (p[i] == 0x65 || p[i] == 0x45) {
        i += 1
        var eneg = false
        if i < n && (p[i] == 0x2D || p[i] == 0x2B) { eneg = p[i] == 0x2D; i += 1 }
        var e = 0
        while i < n && isDigit(p[i]) { e = e * 10 + Int(p[i] &- 0x30); if e > 1000 { break }; i += 1 }
        exp += eneg ? -e : e
    }
    var v = Double(mant)
    if exp != 0 {
        let a = abs(exp)
        let f = a <= 40 ? powersOf10[a] : pow(10.0, Double(a))
        v = exp < 0 ? v / f : v * f
    }
    return Float(neg ? -v : v)
}

@inline(__always) private func parseInt(_ p: UnsafePointer<UInt8>, _ n: Int) -> Int {
    var i = 0
    while i < n && isSpace(p[i]) { i += 1 }
    var neg = false
    if i < n && p[i] == 0x2D { neg = true; i += 1 }
    var v = 0
    while i < n && isDigit(p[i]) { v = v &* 10 &+ Int(p[i] &- 0x30); i += 1 }
    return neg ? -v : v
}

@inline(__always) private func eq(_ p: UnsafePointer<UInt8>, _ n: Int, _ lit: StaticString) -> Bool {
    n == lit.utf8CodeUnitCount && memcmp(p, lit.utf8Start, n) == 0
}

private func string(_ p: UnsafePointer<UInt8>, _ n: Int) -> String {
    let s = String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self)
    return s.contains("&") ? SimpleXML.unescape(s) : s
}

struct ModelParser {
    let document: ThreeMFDocument
    let part: ModelPart

    // property groups: id -> color indices into document table
    var groups: [Int: [UInt32]] = [:]
    var currentGroup: (id: Int, colors: [UInt32])? = nil

    var object: ObjectResource? = nil
    var mesh: MeshData? = nil
    var objectPid: Int? = nil

    init(document: ThreeMFDocument, part: ModelPart) {
        self.document = document
        self.part = part
    }

    mutating func parse(_ start: UnsafePointer<UInt8>, _ end: UnsafePointer<UInt8>) {
        var p = start
        // attribute scratch
        var aName = [UnsafePointer<UInt8>](repeating: start, count: 32)
        var aNameLen = [Int](repeating: 0, count: 32)
        var aVal = [UnsafePointer<UInt8>](repeating: start, count: 32)
        var aValLen = [Int](repeating: 0, count: 32)

        while p < end {
            guard let lt = memchr(p, 0x3C, end - p) else { break }
            p = UnsafePointer(lt.assumingMemoryBound(to: UInt8.self)) + 1
            if p >= end { break }
            let c = p.pointee

            if c == 0x21 { // <!
                if end - p >= 3 && p[1] == 0x2D && p[2] == 0x2D {
                    // comment: find -->
                    var q = p + 3
                    while q + 2 < end && !(q[0] == 0x2D && q[1] == 0x2D && q[2] == 0x3E) { q += 1 }
                    p = q + 3
                } else if let gt = memchr(p, 0x3E, end - p) {
                    p = UnsafePointer(gt.assumingMemoryBound(to: UInt8.self)) + 1
                } else { break }
                continue
            }
            if c == 0x3F { // <?
                if let gt = memchr(p, 0x3E, end - p) { p = UnsafePointer(gt.assumingMemoryBound(to: UInt8.self)) + 1 } else { break }
                continue
            }

            let closing = c == 0x2F
            if closing { p += 1 }

            // tag name (local part)
            var nameStart = p
            while p < end && !isSpace(p.pointee) && p.pointee != 0x3E && p.pointee != 0x2F {
                if p.pointee == 0x3A { nameStart = p + 1 }
                p += 1
            }
            let nameLen = p - nameStart

            if closing {
                handleClose(nameStart, nameLen)
                if let gt = memchr(p, 0x3E, end - p) { p = UnsafePointer(gt.assumingMemoryBound(to: UInt8.self)) + 1 } else { break }
                continue
            }

            // attributes
            var count = 0
            var selfClosing = false
            while p < end {
                while p < end && isSpace(p.pointee) { p += 1 }
                guard p < end else { break }
                if p.pointee == 0x3E { p += 1; break }
                if p.pointee == 0x2F { selfClosing = true; p += 1; continue }
                var an = p
                while p < end && p.pointee != 0x3D && !isSpace(p.pointee) && p.pointee != 0x3E {
                    if p.pointee == 0x3A { an = p + 1 }
                    p += 1
                }
                let anLen = p - an
                while p < end && p.pointee != 0x3D && p.pointee != 0x3E { p += 1 }
                guard p < end, p.pointee == 0x3D else { continue }
                p += 1
                while p < end && isSpace(p.pointee) { p += 1 }
                guard p < end else { break }
                let q = p.pointee
                guard q == 0x22 || q == 0x27 else { continue }
                p += 1
                let vs = p
                if let qe = memchr(p, Int32(q), end - p) { p = UnsafePointer(qe.assumingMemoryBound(to: UInt8.self)) } else { p = end; break }
                if count < 32 {
                    aName[count] = an; aNameLen[count] = anLen
                    aVal[count] = vs; aValLen[count] = p - vs
                    count += 1
                }
                p += 1
            }

            handleOpen(nameStart, nameLen, count, aName, aNameLen, aVal, aValLen)
            if selfClosing { handleClose(nameStart, nameLen) }
        }
    }

    @inline(__always)
    private mutating func handleOpen(_ n: UnsafePointer<UInt8>, _ nl: Int, _ count: Int,
                                     _ an: [UnsafePointer<UInt8>], _ anl: [Int],
                                     _ av: [UnsafePointer<UInt8>], _ avl: [Int]) {
        // Hot paths first.
        if eq(n, nl, "vertex") {
            guard let m = mesh else { return }
            var x: Float = 0, y: Float = 0, z: Float = 0
            for i in 0..<count where anl[i] == 1 {
                switch an[i].pointee {
                case 0x78: x = parseFloat(av[i], avl[i])
                case 0x79: y = parseFloat(av[i], avl[i])
                case 0x7A: z = parseFloat(av[i], avl[i])
                default: break
                }
            }
            m.positions.append(x); m.positions.append(y); m.positions.append(z)
            return
        }
        if eq(n, nl, "triangle") {
            guard let m = mesh else { return }
            var v1 = 0, v2 = 0, v3 = 0
            var pid: Int? = nil, p1: Int? = nil
            for i in 0..<count {
                let a = an[i], l = anl[i]
                if l == 2 && a[0] == 0x76 {          // v1 v2 v3
                    switch a[1] {
                    case 0x31: v1 = parseInt(av[i], avl[i])
                    case 0x32: v2 = parseInt(av[i], avl[i])
                    case 0x33: v3 = parseInt(av[i], avl[i])
                    default: break
                    }
                } else if l == 2 && a[0] == 0x70 && a[1] == 0x31 {
                    p1 = parseInt(av[i], avl[i])
                } else if l == 3 && eq(a, l, "pid") {
                    pid = parseInt(av[i], avl[i])
                }
            }
            m.indices.append(UInt32(truncatingIfNeeded: v1))
            m.indices.append(UInt32(truncatingIfNeeded: v2))
            m.indices.append(UInt32(truncatingIfNeeded: v3))
            if p1 != nil || pid != nil {
                let g = pid ?? objectPid
                var color = MeshData.noColor
                if let g, let p1, let cols = groups[g], p1 >= 0, p1 < cols.count { color = cols[p1] }
                if m.triangleColors == nil {
                    if color != MeshData.noColor {
                        m.triangleColors = [UInt32](repeating: MeshData.noColor, count: m.triangleCount - 1)
                        m.triangleColors!.append(color)
                    }
                } else {
                    m.triangleColors!.append(color)
                }
            } else if m.triangleColors != nil {
                m.triangleColors!.append(MeshData.noColor)
            }
            return
        }

        func attr(_ name: StaticString) -> (UnsafePointer<UInt8>, Int)? {
            for i in 0..<count where eq(an[i], anl[i], name) { return (av[i], avl[i]) }
            return nil
        }
        func intAttr(_ name: StaticString) -> Int? { attr(name).map { parseInt($0.0, $0.1) } }
        func strAttr(_ name: StaticString) -> String? { attr(name).map { string($0.0, $0.1) } }

        if eq(n, nl, "object") {
            let o = ObjectResource(id: intAttr("id") ?? -1)
            o.name = strAttr("name")
            objectPid = intAttr("pid")
            if let pid = objectPid, let pi = intAttr("pindex"), let cols = groups[pid], pi >= 0, pi < cols.count {
                o.colorIndex = cols[pi]
            }
            object = o
        } else if eq(n, nl, "mesh") {
            if let o = object {
                let m = MeshData()
                o.mesh = m
                mesh = m
            }
        } else if eq(n, nl, "component") {
            guard let o = object, let oid = intAttr("objectid") else { return }
            let t = strAttr("transform").map(parseTransform) ?? matrix_identity_float4x4
            o.components.append(ComponentRef(path: strAttr("path").map(ZipArchive.normalize), objectID: oid, transform: t))
        } else if eq(n, nl, "item") {
            guard let oid = intAttr("objectid") else { return }
            let t = strAttr("transform").map(parseTransform) ?? matrix_identity_float4x4
            part.build.append(BuildItem(objectID: oid, path: strAttr("path").map(ZipArchive.normalize), transform: t))
        } else if eq(n, nl, "basematerials") || eq(n, nl, "colorgroup") {
            currentGroup = (intAttr("id") ?? -1, [])
        } else if eq(n, nl, "base") || eq(n, nl, "color") {
            guard currentGroup != nil else { return }
            let key: StaticString = eq(n, nl, "base") ? "displaycolor" : "color"
            let c = strAttr(key).flatMap(parseHexColor) ?? SIMD4<Float>(0.8, 0.8, 0.8, 1)
            currentGroup!.colors.append(document.addColor(c))
        } else if eq(n, nl, "model") {
            switch strAttr("unit") ?? "millimeter" {
            case "micron": part.unitScale = 0.001
            case "centimeter": part.unitScale = 10
            case "inch": part.unitScale = 25.4
            case "foot": part.unitScale = 304.8
            case "meter": part.unitScale = 1000
            default: part.unitScale = 1
            }
        }
    }

    @inline(__always)
    private mutating func handleClose(_ n: UnsafePointer<UInt8>, _ nl: Int) {
        if eq(n, nl, "vertex") || eq(n, nl, "triangle") { return }
        if eq(n, nl, "object") {
            if let o = object { part.objects[o.id] = o }
            object = nil; mesh = nil; objectPid = nil
        } else if eq(n, nl, "mesh") {
            if let m = mesh, let tc = m.triangleColors, tc.count < m.triangleCount {
                m.triangleColors!.append(contentsOf: repeatElement(MeshData.noColor, count: m.triangleCount - tc.count))
            }
            mesh = nil
        } else if eq(n, nl, "basematerials") || eq(n, nl, "colorgroup") {
            if let g = currentGroup { groups[g.id] = g.colors }
            currentGroup = nil
        }
    }
}

// MARK: - Tiny XML helper for small metadata files

enum SimpleXML {
    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Calls `visit(localName, attributes, isClose)` for each tag. Self-closing tags get an open + close.
    static func scan(_ data: Data, _ visit: (String, [String: String], Bool) -> Void) {
        let text = String(decoding: data, as: UTF8.self)
        var i = text.startIndex
        while let lt = text[i...].firstIndex(of: "<") {
            guard let gt = text[lt...].firstIndex(of: ">") else { break }
            var body = text[text.index(after: lt)..<gt]
            i = text.index(after: gt)
            if body.hasPrefix("?") || body.hasPrefix("!") { continue }
            var isClose = false
            if body.hasPrefix("/") { isClose = true; body = body.dropFirst() }
            var selfClose = false
            if body.hasSuffix("/") { selfClose = true; body = body.dropLast() }
            let nameEnd = body.firstIndex(where: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" }) ?? body.endIndex
            var name = String(body[..<nameEnd])
            if let colon = name.lastIndex(of: ":") { name = String(name[name.index(after: colon)...]) }
            var attrs: [String: String] = [:]
            var rest = body[nameEnd...]
            while let eqIdx = rest.firstIndex(of: "=") {
                var key = rest[..<eqIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                if let colon = key.lastIndex(of: ":") { key = String(key[key.index(after: colon)...]) }
                let afterEq = rest[rest.index(after: eqIdx)...].drop(while: { $0 == " " })
                guard let q = afterEq.first, q == "\"" || q == "'" else { break }
                let vStart = afterEq.index(after: afterEq.startIndex)
                guard let vEnd = afterEq[vStart...].firstIndex(of: q) else { break }
                attrs[key] = unescape(String(afterEq[vStart..<vEnd]))
                rest = afterEq[afterEq.index(after: vEnd)...]
            }
            visit(name, attrs, isClose)
            if selfClose { visit(name, attrs, true) }
        }
    }

    static func elements(named target: String, in data: Data) -> [[String: String]] {
        var out: [[String: String]] = []
        scan(data) { name, attrs, isClose in if !isClose && name == target { out.append(attrs) } }
        return out
    }
}
