import Foundation
import SceneKit
import simd
import AppKit

struct LoadedModel {
    let scene: SCNScene
    let cameraNode: SCNNode
    let center: SCNVector3
    let size: SIMD3<Float>       // millimetres (x, y, z in 3MF coordinates)
    let triangleCount: Int
    let objectCount: Int
}

enum SceneFactory {
    static let palette: [SIMD4<Float>] = [
        SIMD4(0.93, 0.56, 0.20, 1),   // amber
        SIMD4(0.27, 0.62, 0.86, 1),   // blue
        SIMD4(0.36, 0.74, 0.47, 1),   // green
        SIMD4(0.85, 0.36, 0.42, 1),   // red
        SIMD4(0.62, 0.48, 0.86, 1),   // violet
        SIMD4(0.90, 0.80, 0.30, 1),   // yellow
    ]

    /// Flat shading from screen-space derivatives: no per-vertex normals needed, so huge meshes stay cheap.
    static let flatShader = """
    #pragma body
    float3 dpx = dfdx(_surface.position);
    float3 dpy = dfdy(_surface.position);
    float3 fn = normalize(cross(dpx, dpy));
    if (dot(fn, _surface.position) > 0.0) { fn = -fn; }
    _surface.normal = fn;
    """

    static func load(url: URL) throws -> LoadedModel {
        let doc = try ThreeMFDocument(url: url)
        return try build(doc)
    }

    static func build(_ doc: ThreeMFDocument) throws -> LoadedModel {
        let scene = SCNScene()
        let content = SCNNode()
        // 3MF is Z-up; SceneKit is Y-up.
        content.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
        let units = SCNNode()
        units.simdScale = SIMD3(repeating: doc.root.unitScale)
        content.addChildNode(units)
        scene.rootNode.addChildNode(content)

        var geometryCache: [String: SCNGeometry] = [:]
        var materialCache: [UInt32: SCNMaterial] = [:]
        var triangles = 0
        var objects = 0

        func material(_ c: SIMD4<Float>) -> SCNMaterial {
            let q = simd_clamp(c, .zero, .one) * 255
            let key = UInt32(q.x) << 24 | UInt32(q.y) << 16 | UInt32(q.z) << 8 | UInt32(q.w)
            if let m = materialCache[key] { return m }
            let m = SCNMaterial()
            m.lightingModel = .blinn
            m.diffuse.contents = NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
            m.specular.contents = NSColor(white: 0.35, alpha: 1)
            m.shininess = 0.25
            m.isDoubleSided = true
            m.transparency = CGFloat(max(0.15, c.w))
            m.shaderModifiers = [.surface: flatShader]
            materialCache[key] = m
            return m
        }

        func geometry(for mesh: MeshData, key: String, fallback: SIMD4<Float>) -> SCNGeometry? {
            let fullKey = key + "|\(fallback)"
            if let g = geometryCache[fullKey] { return g }
            let vcount = mesh.positions.count / 3
            guard vcount > 0, mesh.triangleCount > 0 else { return nil }

            // Drop out-of-range indices defensively.
            let maxIndex = UInt32(vcount)
            let source = mesh.positions.withUnsafeBytes { Data($0) }
            let vsrc = SCNGeometrySource(data: source, semantic: .vertex, vectorCount: vcount,
                                         usesFloatComponents: true, componentsPerVector: 3,
                                         bytesPerComponent: 4, dataOffset: 0, dataStride: 12)

            var elements: [SCNGeometryElement] = []
            var materials: [SCNMaterial] = []

            func makeElement(_ idx: [UInt32]) -> SCNGeometryElement {
                let d = idx.withUnsafeBytes { Data($0) }
                return SCNGeometryElement(data: d, primitiveType: .triangles, primitiveCount: idx.count / 3, bytesPerIndex: 4)
            }

            let valid = !mesh.indices.contains { $0 >= maxIndex }
            let indices = valid ? mesh.indices : sanitize(mesh.indices, maxIndex)

            if let tc = mesh.triangleColors, tc.count * 3 == mesh.indices.count {
                var buckets: [UInt32: [UInt32]] = [:]
                for t in 0..<tc.count {
                    let a = indices[t * 3], b = indices[t * 3 + 1], c = indices[t * 3 + 2]
                    if a >= maxIndex || b >= maxIndex || c >= maxIndex { continue }
                    buckets[tc[t], default: []].append(contentsOf: [a, b, c])
                }
                for (color, idx) in buckets.sorted(by: { $0.key < $1.key }) where !idx.isEmpty {
                    elements.append(makeElement(idx))
                    let col = color == MeshData.noColor ? fallback : doc.colors[Int(color)]
                    materials.append(material(col))
                }
            } else {
                elements.append(makeElement(indices))
                materials.append(material(fallback))
            }
            let g = SCNGeometry(sources: [vsrc], elements: elements)
            g.materials = materials
            geometryCache[fullKey] = g
            return g
        }

        func node(partPath: String, objectID: Int, color: SIMD4<Float>, depth: Int,
                  partColors: [Int: SIMD4<Float>]? = nil) -> SCNNode? {
            guard depth < 32, let part = try? doc.part(partPath), let obj = part.objects[objectID] else { return nil }
            let n = SCNNode()
            n.name = obj.name
            let own = obj.colorIndex != MeshData.noColor ? doc.colors[Int(obj.colorIndex)] : color
            if let mesh = obj.mesh, let g = geometry(for: mesh, key: "\(partPath)#\(objectID)", fallback: own) {
                n.geometry = g
                triangles += mesh.triangleCount
            }
            for comp in obj.components {
                let childColor = partColors?[comp.objectID] ?? own
                if let child = node(partPath: comp.path ?? partPath, objectID: comp.objectID, color: childColor, depth: depth + 1) {
                    child.simdTransform = comp.transform
                    n.addChildNode(child)
                }
            }
            return n
        }

        let root = doc.root
        for (i, item) in root.build.enumerated() {
            let color = doc.slicerObjectColors[item.objectID] ?? palette[i % palette.count]
            if let n = node(partPath: item.path ?? root.path, objectID: item.objectID, color: color, depth: 0,
                            partColors: doc.slicerPartColors[item.objectID]) {
                n.simdTransform = item.transform
                units.addChildNode(n)
                objects += 1
            }
        }
        // No build section? Show every mesh object.
        if root.build.isEmpty {
            for (i, (id, _)) in root.objects.sorted(by: { $0.key < $1.key }).enumerated() {
                if let n = node(partPath: root.path, objectID: id, color: palette[i % palette.count], depth: 0) {
                    units.addChildNode(n)
                    objects += 1
                }
            }
        }
        guard triangles > 0 else { throw ThreeMFError.missing("no printable mesh found") }

        // Bounds in world (Y-up) space.
        let (minV, maxV) = content.boundingBox
        let lo = content.simdConvertPosition(SIMD3(Float(minV.x), Float(minV.y), Float(minV.z)), to: nil)
        let hi = content.simdConvertPosition(SIMD3(Float(maxV.x), Float(maxV.y), Float(maxV.z)), to: nil)
        let bmin = simd_min(lo, hi), bmax = simd_max(lo, hi)
        let center = (bmin + bmax) / 2
        let extent = bmax - bmin
        let radius = max(simd_length(extent) / 2, 0.001)

        addGrid(to: scene, center: center, floorY: bmin.y, extent: extent)
        let camera = addCameraAndLights(to: scene, center: center, radius: radius)

        return LoadedModel(scene: scene, cameraNode: camera,
                           center: SCNVector3(center.x, center.y, center.z),
                           size: SIMD3(extent.x, extent.z, extent.y),
                           triangleCount: triangles, objectCount: objects)
    }

    private static func sanitize(_ idx: [UInt32], _ maxIndex: UInt32) -> [UInt32] {
        var out: [UInt32] = []
        out.reserveCapacity(idx.count)
        var t = 0
        while t + 2 < idx.count {
            if idx[t] < maxIndex && idx[t + 1] < maxIndex && idx[t + 2] < maxIndex {
                out.append(idx[t]); out.append(idx[t + 1]); out.append(idx[t + 2])
            }
            t += 3
        }
        return out
    }

    private static func niceStep(_ span: Float) -> Float {
        let raw = span / 12
        let mag = pow(10, floor(log10(max(raw, 1e-6))))
        for m: Float in [1, 2, 5, 10] where raw <= m * mag { return m * mag }
        return 10 * mag
    }

    private static func addGrid(to scene: SCNScene, center: SIMD3<Float>, floorY: Float, extent: SIMD3<Float>) {
        let span = max(extent.x, extent.z, 1) * 1.6
        let step = niceStep(span)
        let half = ceil(span / 2 / step) * step
        var verts: [Float] = []
        var idx: [UInt32] = []
        var k: Float = -half
        let cx = (center.x / step).rounded() * step, cz = (center.z / step).rounded() * step
        while k <= half + step * 0.01 {
            for (a, b) in [(SIMD3(cx + k, 0, cz - half), SIMD3(cx + k, 0, cz + half)),
                           (SIMD3(cx - half, 0, cz + k), SIMD3(cx + half, 0, cz + k))] {
                idx.append(UInt32(verts.count / 3)); verts += [a.x, a.y, a.z]
                idx.append(UInt32(verts.count / 3)); verts += [b.x, b.y, b.z]
            }
            k += step
        }
        let src = SCNGeometrySource(data: verts.withUnsafeBytes { Data($0) }, semantic: .vertex,
                                    vectorCount: verts.count / 3, usesFloatComponents: true,
                                    componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let el = SCNGeometryElement(data: idx.withUnsafeBytes { Data($0) }, primitiveType: .line,
                                    primitiveCount: idx.count / 2, bytesPerIndex: 4)
        let g = SCNGeometry(sources: [src], elements: [el])
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = NSColor(white: 0.5, alpha: 1)
        m.transparency = 0.35
        m.writesToDepthBuffer = false
        g.materials = [m]
        let n = SCNNode(geometry: g)
        n.name = "grid"
        n.position = SCNVector3(0, CGFloat(floorY) - CGFloat(span) * 0.0005, 0)
        n.renderingOrder = -1
        scene.rootNode.addChildNode(n)
    }

    private static func addCameraAndLights(to scene: SCNScene, center: SIMD3<Float>, radius: Float) -> SCNNode {
        let cam = SCNCamera()
        cam.fieldOfView = 35
        cam.zNear = Double(radius) * 0.01
        cam.zFar = Double(radius) * 100
        cam.automaticallyAdjustsZRange = true
        let camNode = SCNNode()
        camNode.camera = cam
        let fov = Float(35.0 * .pi / 180)
        let dist = radius / sin(fov / 2) * 1.05
        let dir = simd_normalize(SIMD3<Float>(0.75, 0.6, 1.0))
        camNode.simdPosition = center + dir * dist
        camNode.simdLook(at: center, up: SIMD3(0, 1, 0), localFront: SIMD3(0, 0, -1))
        scene.rootNode.addChildNode(camNode)

        // Headlight that follows the camera.
        let key = SCNLight()
        key.type = .directional
        key.intensity = 850
        key.color = NSColor(white: 1, alpha: 1)
        let keyNode = SCNNode()
        keyNode.light = key
        keyNode.eulerAngles = SCNVector3(-0.35, 0.3, 0)
        camNode.addChildNode(keyNode)

        // Soft top light + ambient fill.
        let top = SCNLight()
        top.type = .directional
        top.intensity = 350
        let topNode = SCNNode()
        topNode.light = top
        topNode.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
        scene.rootNode.addChildNode(topNode)

        let amb = SCNLight()
        amb.type = .ambient
        amb.intensity = 320
        amb.color = NSColor(white: 1, alpha: 1)
        let ambNode = SCNNode()
        ambNode.light = amb
        scene.rootNode.addChildNode(ambNode)
        return camNode
    }

    /// Renders an offscreen image (used for thumbnails when no embedded preview exists).
    static func snapshot(_ model: LoadedModel, size: CGSize) -> NSImage? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let r = SCNRenderer(device: device, options: nil)
        model.scene.background.contents = NSColor.clear
        model.scene.rootNode.childNode(withName: "grid", recursively: false)?.isHidden = true
        r.scene = model.scene
        r.pointOfView = model.cameraNode
        return r.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
    }
}

// MARK: - Viewer view (shared by the app window and the Quick Look preview)

final class ModelViewerView: NSView {
    let scnView = SCNView(frame: .zero, options: [SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue])
    private let infoLabel = NSTextField(labelWithString: "")
    private let placeholder = NSImageView()
    private let spinner = NSProgressIndicator()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private var homeCamera: SCNMatrix4?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setup()
    }
    required init?(coder: NSCoder) { super.init(coder: coder); setup() }

    private func setup() {
        wantsLayer = true
        for v in [scnView, placeholder, infoLabel, spinner, messageLabel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        scnView.allowsCameraControl = true
        scnView.antialiasingMode = .multisampling4X
        scnView.isHidden = true
        scnView.defaultCameraController.interactionMode = .orbitTurntable
        scnView.defaultCameraController.inertiaEnabled = true

        placeholder.imageScaling = .scaleProportionallyUpOrDown
        placeholder.alphaValue = 0.85

        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isDisplayedWhenStopped = false

        infoLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.isHidden = true

        messageLabel.alignment = .center
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.isHidden = true

        NSLayoutConstraint.activate([
            scnView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scnView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scnView.topAnchor.constraint(equalTo: topAnchor),
            scnView.bottomAnchor.constraint(equalTo: bottomAnchor),
            placeholder.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: centerYAnchor),
            placeholder.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.8),
            placeholder.heightAnchor.constraint(lessThanOrEqualTo: heightAnchor, multiplier: 0.8),
            spinner.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            spinner.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            infoLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            infoLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            messageLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            messageLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.8),
        ])
        updateBackground()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    private func updateBackground() {
        let bg = isDark ? NSColor(srgbRed: 0.12, green: 0.125, blue: 0.135, alpha: 1)
                        : NSColor(srgbRed: 0.93, green: 0.935, blue: 0.945, alpha: 1)
        layer?.backgroundColor = bg.cgColor
        scnView.backgroundColor = bg
    }

    func showLoading(placeholderImage: NSImage?) {
        placeholder.image = placeholderImage
        placeholder.isHidden = placeholderImage == nil
        spinner.startAnimation(nil)
    }

    func show(_ model: LoadedModel) {
        spinner.stopAnimation(nil)
        placeholder.isHidden = true
        messageLabel.isHidden = true
        scnView.scene = model.scene
        scnView.pointOfView = model.cameraNode
        homeCamera = model.cameraNode.transform
        scnView.defaultCameraController.target = model.center
        scnView.defaultCameraController.worldUp = SCNVector3(0, 1, 0)
        scnView.isHidden = false

        let s = model.size
        let dims = String(format: "%.1f × %.1f × %.1f mm", s.x, s.y, s.z)
        let tris = NumberFormatter.localizedString(from: NSNumber(value: model.triangleCount), number: .decimal)
        var info = "\(dims)   ·   \(tris) triangles"
        if model.objectCount > 1 { info += "   ·   \(model.objectCount) objects" }
        infoLabel.stringValue = info
        infoLabel.isHidden = false
    }

    func showError(_ message: String, keepPlaceholder: Bool) {
        spinner.stopAnimation(nil)
        if keepPlaceholder && placeholder.image != nil {
            placeholder.isHidden = false
            infoLabel.stringValue = "Showing embedded preview — \(message)"
            infoLabel.isHidden = false
        } else {
            placeholder.isHidden = true
            messageLabel.stringValue = message
            messageLabel.isHidden = false
        }
    }

    func resetCamera() {
        guard let home = homeCamera, let cam = scnView.pointOfView else { return }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.35
        cam.transform = home
        SCNTransaction.commit()
    }

    /// Loads a 3MF file asynchronously, showing the embedded slicer thumbnail while parsing.
    func load(url: URL, completion: (() -> Void)? = nil) {
        let thumb = (try? ZipArchive(url: url)).flatMap { ThreeMFDocument.embeddedThumbnailData(in: $0) }.flatMap { NSImage(data: $0) }
        showLoading(placeholderImage: thumb)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try SceneFactory.load(url: url) }
            DispatchQueue.main.async {
                switch result {
                case .success(let m): self.show(m)
                case .failure(let e): self.showError(e.localizedDescription, keepPlaceholder: true)
                }
                completion?()
            }
        }
    }
}
