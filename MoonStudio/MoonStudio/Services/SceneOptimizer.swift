import SceneKit
import UIKit
import simd

/// 可执行的优化动作。Claude 和本地规则都产出这个类型，用户确认后再执行。
enum OptimizationKind: String, Codable, CaseIterable, Identifiable {
    case downscaleTextures = "downscale_textures"
    case compressTextures = "compress_textures"
    case mergeDuplicateMaterials = "merge_duplicate_materials"
    case removeEmptyNodes = "remove_empty_nodes"
    case decimateStaticMeshes = "decimate_static_meshes"
    case normalizeScale = "normalize_scale"
    case groundAndCenter = "ground_and_center"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .downscaleTextures: return "缩小贴图"
        case .compressTextures: return "压缩贴图"
        case .mergeDuplicateMaterials: return "合并重复材质"
        case .removeEmptyNodes: return "清理空节点"
        case .decimateStaticMeshes: return "静态网格减面"
        case .normalizeScale: return "统一尺寸"
        case .groundAndCenter: return "落地居中"
        }
    }

    var icon: String {
        switch self {
        case .downscaleTextures: return "photo.badge.arrow.down"
        case .compressTextures: return "rectangle.compress.vertical"
        case .mergeDuplicateMaterials: return "square.on.square.intersection.dashed"
        case .removeEmptyNodes: return "trash.slash"
        case .decimateStaticMeshes: return "triangle"
        case .normalizeScale: return "ruler"
        case .groundAndCenter: return "arrow.down.to.line"
        }
    }

    /// value 参数的含义，用于界面展示。
    func describe(_ value: Double) -> String {
        switch self {
        case .downscaleTextures: return "最长边 ≤ \(Int(value)) px"
        case .compressTextures: return "JPEG 质量 \(Int(value * 100))%"
        case .decimateStaticMeshes: return "保留 \(Int(value * 100))% 三角面"
        case .normalizeScale: return String(format: "高度 %.2f m", value)
        case .mergeDuplicateMaterials, .removeEmptyNodes, .groundAndCenter: return ""
        }
    }

    var valueRange: ClosedRange<Double>? {
        switch self {
        case .downscaleTextures: return 256...4096
        case .compressTextures: return 0.4...0.95
        case .decimateStaticMeshes: return 0.05...0.95
        case .normalizeScale: return 0.05...20
        default: return nil
        }
    }

    var defaultValue: Double {
        switch self {
        case .downscaleTextures: return 2048
        case .compressTextures: return 0.8
        case .decimateStaticMeshes: return 0.5
        case .normalizeScale: return 1.7
        default: return 0
        }
    }

    /// 执行顺序：先清理，再改网格，最后调整空间位置。
    var order: Int {
        switch self {
        case .removeEmptyNodes: return 0
        case .mergeDuplicateMaterials: return 1
        case .decimateStaticMeshes: return 2
        case .downscaleTextures: return 3
        case .compressTextures: return 4
        case .normalizeScale: return 5
        case .groundAndCenter: return 6
        }
    }
}

struct OptimizationAction: Identifiable, Hashable {
    let id = UUID()
    var kind: OptimizationKind
    var value: Double
    var reason: String
    var enabled = true
}

enum SceneOptimizer {
    /// 执行一组动作，返回每一步的结果说明。
    static func apply(_ actions: [OptimizationAction], to scene: SCNScene) -> [String] {
        actions.filter(\.enabled).sorted { $0.kind.order < $1.kind.order }.map { (action) -> String in
            switch action.kind {
            case .downscaleTextures:
                let n = transformTextures(scene) { downscale($0, maxEdge: CGFloat(action.value)) }
                return "缩小了 \(n) 张贴图"
            case .compressTextures:
                let n = transformTextures(scene) { compress($0, quality: action.value) }
                return "压缩了 \(n) 张不透明贴图"
            case .mergeDuplicateMaterials:
                return "合并了 \(mergeDuplicateMaterials(scene)) 个重复材质"
            case .removeEmptyNodes:
                return "删除了 \(removeEmptyNodes(scene)) 个空节点"
            case .decimateStaticMeshes:
                let (before, after) = decimateStatic(scene, ratio: action.value)
                return "静态网格 \(before.formatted()) → \(after.formatted()) 面"
            case .normalizeScale:
                return normalizeScale(scene, targetHeight: Float(action.value))
            case .groundAndCenter:
                return groundAndCenter(scene)
            }
        }
    }

    // MARK: - 贴图

    @discardableResult
    static func transformTextures(_ scene: SCNScene, _ transform: (UIImage) -> UIImage?) -> Int {
        var cache: [ObjectIdentifier: UIImage] = [:]
        var changed = 0
        for m in SceneQuery.uniqueMaterials(scene) {
            for p in SceneQuery.textureProperties(m) {
                guard let contents = p.contents, SceneQuery.isImageContents(contents) else { continue }
                let key = ObjectIdentifier(contents as AnyObject)
                if let cached = cache[key] { p.contents = cached; continue }
                guard let image = SceneQuery.image(from: contents), let out = transform(image) else { continue }
                cache[key] = out
                p.contents = out
                changed += 1
            }
        }
        return changed
    }

    static func downscale(_ image: UIImage, maxEdge: CGFloat) -> UIImage? {
        let w = image.size.width * image.scale
        let h = image.size.height * image.scale
        guard max(w, h) > maxEdge else { return nil }
        let s = maxEdge / max(w, h)
        let size = CGSize(width: max(1, (w * s).rounded()), height: max(1, (h * s).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = !hasAlpha(image)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func compress(_ image: UIImage, quality: Double) -> UIImage? {
        guard !hasAlpha(image), let data = image.jpegData(compressionQuality: quality) else { return nil }
        return UIImage(data: data)
    }

    static func hasAlpha(_ image: UIImage) -> Bool {
        guard let info = image.cgImage?.alphaInfo else { return false }
        switch info {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }

    /// 把 CGImage / MDLTexture 贴图转成 UIImage，保证 .scn 存档时能完整写入。
    static func normalizeTextureContents(_ scene: SCNScene) {
        transformTextures(scene) { $0 }
    }

    // MARK: - 材质

    static func signature(_ m: SCNMaterial) -> String {
        var parts = [m.lightingModel.rawValue, "\(m.isDoubleSided)", "\(m.blendMode.rawValue)",
                     "\(m.transparency)", "\(m.transparencyMode.rawValue)", "\(m.cullMode.rawValue)"]
        for p in SceneQuery.textureProperties(m) {
            parts.append(contentsKey(p.contents))
            parts.append("\(p.intensity)/\(p.mappingChannel)/\(p.wrapS.rawValue)/\(p.wrapT.rawValue)")
        }
        return parts.joined(separator: "|")
    }

    private static func contentsKey(_ c: Any?) -> String {
        guard let c else { return "nil" }
        if let color = c as? UIColor {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            return String(format: "c%.4f,%.4f,%.4f,%.4f", r, g, b, a)
        }
        if let n = c as? NSNumber { return "n\(n)" }
        if let s = c as? String { return "s\(s)" }
        if let u = c as? URL { return "u\(u.absoluteString)" }
        return "o\(ObjectIdentifier(c as AnyObject).hashValue)"
    }

    static func mergeDuplicateMaterials(_ scene: SCNScene) -> Int {
        var canonical: [String: SCNMaterial] = [:]
        var merged = Set<ObjectIdentifier>()
        for node in SceneQuery.geometryNodes(scene) {
            guard let g = node.geometry else { continue }
            g.materials = g.materials.map { m in
                let key = signature(m)
                if let existing = canonical[key] {
                    if existing !== m { merged.insert(ObjectIdentifier(m)) }
                    return existing
                }
                canonical[key] = m
                return m
            }
        }
        return merged.count
    }

    // MARK: - 节点

    static func isRemovableEmpty(_ node: SCNNode, bones: Set<ObjectIdentifier>) -> Bool {
        node.geometry == nil && node.childNodes.isEmpty && node.light == nil && node.camera == nil
            && node.animationKeys.isEmpty && node.skinner == nil && !bones.contains(ObjectIdentifier(node))
            && !SceneQuery.isOverlay(node)
    }

    static func removeEmptyNodes(_ scene: SCNScene) -> Int {
        var bones = Set(SceneQuery.bones(scene).map(ObjectIdentifier.init))
        for node in SceneQuery.allNodes(scene) {
            if let skeleton = node.skinner?.skeleton { bones.insert(ObjectIdentifier(skeleton)) }
        }
        var removed = 0
        while true {
            let candidates = SceneQuery.allNodes(scene).filter { isRemovableEmpty($0, bones: bones) }
            if candidates.isEmpty { break }
            candidates.forEach { $0.removeFromParentNode() }
            removed += candidates.count
        }
        return removed
    }

    // MARK: - 空间

    private static func applyToRootChildren(_ scene: SCNScene, _ m: simd_float4x4) {
        for child in scene.rootNode.childNodes where !SceneQuery.isOverlay(child) {
            child.simdTransform = m * child.simdTransform
        }
    }

    static func normalizeScale(_ scene: SCNScene, targetHeight: Float) -> String {
        guard let b = SceneQuery.worldBounds(scene), b.size.y > 1e-6 else { return "没有可测量的网格" }
        let s = targetHeight / b.size.y
        let pivot = SIMD3<Float>(b.center.x, b.min.y, b.center.z)
        // 以底部中心为基准缩放，模型不会跑位
        let m = translation(pivot) * scaling(s) * translation(-pivot)
        applyToRootChildren(scene, m)
        return String(format: "缩放 ×%.3f，高度 %.2f m", s, targetHeight)
    }

    static func groundAndCenter(_ scene: SCNScene) -> String {
        guard let b = SceneQuery.worldBounds(scene) else { return "没有可测量的网格" }
        let offset = SIMD3<Float>(-b.center.x, -b.min.y, -b.center.z)
        applyToRootChildren(scene, translation(offset))
        return String(format: "平移 (%.2f, %.2f, %.2f)", offset.x, offset.y, offset.z)
    }

    private static func translation(_ t: SIMD3<Float>) -> simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4<Float>(t, 1)
        return m
    }

    private static func scaling(_ s: Float) -> simd_float4x4 {
        simd_float4x4(diagonal: SIMD4<Float>(s, s, s, 1))
    }

    // MARK: - 减面

    /// 只处理没有蒙皮/变形的网格，骨骼动画不受影响。
    static func decimateStatic(_ scene: SCNScene, ratio: Double) -> (Int, Int) {
        var replaced: [ObjectIdentifier: SCNGeometry] = [:]
        var before = 0, after = 0
        for node in SceneQuery.geometryNodes(scene) where node.skinner == nil && node.morpher == nil {
            guard let g = node.geometry else { continue }
            let key = ObjectIdentifier(g)
            if let done = replaced[key] { node.geometry = done; continue }
            let original = SceneAnalyzer.triangleCount(g)
            before += original
            if let simplified = MeshDecimator.decimate(g, ratio: ratio) {
                replaced[key] = simplified
                node.geometry = simplified
                after += SceneAnalyzer.triangleCount(simplified)
            } else {
                after += original
            }
        }
        return (before, after)
    }
}

/// 顶点聚类减面：快、稳，适合道具和场景类静态网格。
enum MeshDecimator {
    static func decimate(_ geometry: SCNGeometry, ratio: Double) -> SCNGeometry? {
        guard let posSource = geometry.sources(for: .vertex).first,
              let positions = readVectors(posSource, components: 3) else { return nil }
        let normals = geometry.sources(for: .normal).first.flatMap { readVectors($0, components: 3) }
        let uvs = geometry.sources(for: .texcoord).first.flatMap { readVectors($0, components: 2) }

        var elements: [[UInt32]] = []
        for e in geometry.elements {
            guard e.primitiveType == .triangles, let idx = readIndices(e) else { return nil }
            elements.append(idx)
        }
        let originalTris = elements.reduce(0) { $0 + $1.count / 3 }
        guard originalTris > 64 else { return nil }
        let target = max(32, Int(Double(originalTris) * ratio))

        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for p in positions { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let diag = simd_length(hi - lo)
        guard diag > 0 else { return nil }

        var resolution = max(8.0, sqrt(Double(target)) * 3)
        var best: (remap: [Int], reps: [Int], elements: [[UInt32]])?
        for _ in 0..<16 {
            let cell = diag / Float(resolution)
            var cells: [SIMD3<Int32>: Int] = [:]
            var remap = [Int](repeating: 0, count: positions.count)
            var reps: [Int] = []
            for (i, p) in positions.enumerated() {
                let q = (p - lo) / cell
                let key = SIMD3<Int32>(Int32(q.x), Int32(q.y), Int32(q.z))
                if let existing = cells[key] {
                    remap[i] = existing
                } else {
                    cells[key] = reps.count
                    remap[i] = reps.count
                    reps.append(i)
                }
            }
            var newElements: [[UInt32]] = []
            var tris = 0
            for idx in elements {
                var out: [UInt32] = []
                out.reserveCapacity(idx.count)
                var t = 0
                while t + 2 < idx.count {
                    let a = remap[Int(idx[t])], b = remap[Int(idx[t + 1])], c = remap[Int(idx[t + 2])]
                    if a != b && b != c && a != c {
                        out.append(UInt32(a)); out.append(UInt32(b)); out.append(UInt32(c))
                    }
                    t += 3
                }
                tris += out.count / 3
                newElements.append(out)
            }
            best = (remap, reps, newElements)
            if tris <= target || resolution < 4 { break }
            resolution *= 0.8
        }
        guard let result = best else { return nil }

        var sources: [SCNGeometrySource] = [
            SCNGeometrySource(vertices: result.reps.map { SCNVector3(positions[$0].x, positions[$0].y, positions[$0].z) })
        ]
        if let normals, normals.count == positions.count {
            sources.append(SCNGeometrySource(normals: result.reps.map { SCNVector3(normals[$0].x, normals[$0].y, normals[$0].z) }))
        }
        if let uvs, uvs.count == positions.count {
            sources.append(SCNGeometrySource(textureCoordinates: result.reps.map { CGPoint(x: CGFloat(uvs[$0].x), y: CGFloat(uvs[$0].y)) }))
        }
        let newElements = result.elements.map { SCNGeometryElement(indices: $0, primitiveType: .triangles) }
        let simplified = SCNGeometry(sources: sources, elements: newElements)
        simplified.name = geometry.name
        simplified.materials = geometry.materials
        return simplified
    }

    /// 读取浮点向量（2 或 3 分量），不足的分量补 0。
    static func readVectors(_ s: SCNGeometrySource, components: Int) -> [SIMD3<Float>]? {
        guard s.usesFloatComponents, s.bytesPerComponent == 4, s.componentsPerVector >= components else { return nil }
        let count = s.vectorCount
        let stride = s.dataStride == 0 ? s.componentsPerVector * 4 : s.dataStride
        let offset = s.dataOffset
        guard s.data.count >= offset + (count > 0 ? (count - 1) * stride + components * 4 : 0) else { return nil }
        return s.data.withUnsafeBytes { raw -> [SIMD3<Float>] in
            var out: [SIMD3<Float>] = []
            out.reserveCapacity(count)
            for i in 0..<count {
                let base = offset + i * stride
                let x = raw.loadUnaligned(fromByteOffset: base, as: Float.self)
                let y = raw.loadUnaligned(fromByteOffset: base + 4, as: Float.self)
                let z = components > 2 ? raw.loadUnaligned(fromByteOffset: base + 8, as: Float.self) : 0
                out.append(SIMD3<Float>(x, y, z))
            }
            return out
        }
    }

    static func readIndices(_ e: SCNGeometryElement) -> [UInt32]? {
        let count = e.primitiveCount * 3
        let bpi = e.bytesPerIndex
        guard [1, 2, 4].contains(bpi), e.data.count >= count * bpi else { return nil }
        return e.data.withUnsafeBytes { raw -> [UInt32] in
            (0..<count).map { (i) -> UInt32 in
                switch bpi {
                case 1: return UInt32(raw.load(fromByteOffset: i, as: UInt8.self))
                case 2: return UInt32(raw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self))
                default: return raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                }
            }
        }
    }
}
