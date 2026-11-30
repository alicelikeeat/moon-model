import SceneKit
import UIKit
import ModelIO
import simd

/// 场景遍历和纹理读取的公共工具。
enum SceneQuery {
    static let overlayPrefix = "__moon_"

    static func isOverlay(_ node: SCNNode) -> Bool {
        var current: SCNNode? = node
        while let n = current {
            if let name = n.name, name.hasPrefix(overlayPrefix) { return true }
            current = n.parent
        }
        return false
    }

    /// 场景中所有非辅助节点（不含 rootNode）。
    static func allNodes(_ scene: SCNScene) -> [SCNNode] {
        var result: [SCNNode] = []
        scene.rootNode.enumerateHierarchy { node, _ in
            if node !== scene.rootNode, !isOverlay(node) { result.append(node) }
        }
        return result
    }

    static func geometryNodes(_ scene: SCNScene) -> [SCNNode] {
        allNodes(scene).filter { $0.geometry != nil }
    }

    static func uniqueMaterials(_ scene: SCNScene) -> [SCNMaterial] {
        var seen = Set<ObjectIdentifier>()
        var result: [SCNMaterial] = []
        for node in geometryNodes(scene) {
            for m in node.geometry?.materials ?? [] where seen.insert(ObjectIdentifier(m)).inserted {
                result.append(m)
            }
        }
        return result
    }

    static func textureProperties(_ m: SCNMaterial) -> [SCNMaterialProperty] {
        [m.diffuse, m.normal, m.metalness, m.roughness, m.emission, m.ambientOcclusion,
         m.specular, m.transparent, m.displacement, m.selfIllumination, m.multiply, m.reflective,
         m.clearCoat, m.clearCoatRoughness, m.clearCoatNormal]
    }

    /// 骨骼节点（来自所有 SCNSkinner），保持顺序去重。
    static func bones(_ scene: SCNScene) -> [SCNNode] {
        var seen = Set<ObjectIdentifier>()
        var result: [SCNNode] = []
        for node in allNodes(scene) {
            guard let skinner = node.skinner else { continue }
            for bone in skinner.bones where seen.insert(ObjectIdentifier(bone)).inserted {
                result.append(bone)
            }
        }
        return result
    }

    // MARK: - 纹理

    static func isImageContents(_ contents: Any?) -> Bool {
        pixelSize(of: contents) != nil
    }

    /// 读取贴图像素尺寸，不解码整张图。
    static func pixelSize(of contents: Any?) -> CGSize? {
        guard let contents else { return nil }
        if let image = contents as? UIImage {
            return CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        }
        if CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
            let cg = contents as! CGImage
            return CGSize(width: cg.width, height: cg.height)
        }
        if let texture = contents as? MDLTexture {
            return CGSize(width: Int(texture.dimensions.x), height: Int(texture.dimensions.y))
        }
        if let url = fileURL(from: contents) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int,
                  let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
            return CGSize(width: w, height: h)
        }
        return nil
    }

    static func fileURL(from contents: Any) -> URL? {
        if let url = contents as? URL, url.isFileURL { return url }
        if let url = contents as? NSURL, url.isFileURL { return url as URL }
        if let path = contents as? String, FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    static func image(from contents: Any?) -> UIImage? {
        guard let contents else { return nil }
        if let image = contents as? UIImage { return image }
        if CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
            return UIImage(cgImage: contents as! CGImage)
        }
        if let texture = contents as? MDLTexture, let cg = texture.imageFromTexture()?.takeUnretainedValue() {
            return UIImage(cgImage: cg)
        }
        if let url = fileURL(from: contents) {
            return UIImage(contentsOfFile: url.path)
        }
        return nil
    }

    // MARK: - 包围盒

    struct Bounds {
        var min: SIMD3<Float>
        var max: SIMD3<Float>
        var size: SIMD3<Float> { max - min }
        var center: SIMD3<Float> { (min + max) / 2 }
        var radius: Float { simd_length(size) / 2 }
    }

    /// 世界坐标包围盒（按每个网格节点的 8 个角点计算）。
    static func worldBounds(_ scene: SCNScene) -> Bounds? {
        worldBounds(of: geometryNodes(scene))
    }

    /// 某个节点及其子节点的世界包围盒。
    static func worldBounds(subtree root: SCNNode) -> Bounds? {
        var nodes: [SCNNode] = []
        root.enumerateHierarchy { n, _ in
            if n.geometry != nil, !isOverlay(n) { nodes.append(n) }
        }
        return worldBounds(of: nodes)
    }

    /// 删除所有辅助显示节点（骨骼、选中框、坐标轴）。
    static func removeOverlays(_ scene: SCNScene) {
        var overlays: [SCNNode] = []
        scene.rootNode.enumerateHierarchy { n, _ in
            if let name = n.name, name.hasPrefix(overlayPrefix) { overlays.append(n) }
        }
        overlays.forEach { $0.removeFromParentNode() }
    }

    static func worldBounds(of geometryNodes: [SCNNode]) -> Bounds? {
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var found = false
        for node in geometryNodes {
            if node.skinner != nil, let points = skinnedPoints(node), !points.isEmpty {
                for p in points { lo = simd_min(lo, p); hi = simd_max(hi, p) }
                found = true
                continue
            }
            let (bmin, bmax) = node.boundingBox
            let a = SIMD3<Float>(Float(bmin.x), Float(bmin.y), Float(bmin.z))
            let b = SIMD3<Float>(Float(bmax.x), Float(bmax.y), Float(bmax.z))
            if a.x > b.x { continue }
            let m = node.simdWorldTransform
            for i in 0..<8 {
                let corner = SIMD3<Float>(i & 1 == 0 ? a.x : b.x, i & 2 == 0 ? a.y : b.y, i & 4 == 0 ? a.z : b.z)
                let w = m * SIMD4<Float>(corner, 1)
                let p = SIMD3<Float>(w.x, w.y, w.z)
                lo = simd_min(lo, p)
                hi = simd_max(hi, p)
                found = true
            }
        }
        return found ? Bounds(min: lo, max: hi) : nil
    }

    /// 蒙皮网格的世界坐标采样点：Σ w · boneWorld · inverseBind · v（与渲染一致）。
    static func skinnedPoints(_ node: SCNNode, maxSamples: Int = 6000) -> [SIMD3<Float>]? {
        guard let skinner = node.skinner,
              let geometry = skinner.baseGeometry ?? node.geometry,
              let source = geometry.sources(for: .vertex).first,
              let positions = MeshDecimator.readVectors(source, components: 3),
              let ibms = skinner.boneInverseBindTransforms,
              ibms.count == skinner.bones.count,
              let weights = readScalars(skinner.boneWeights),
              let joints = readScalars(skinner.boneIndices) else { return nil }
        let comps = skinner.boneWeights.componentsPerVector
        guard comps > 0, skinner.boneIndices.componentsPerVector == comps,
              weights.count >= positions.count * comps, joints.count >= positions.count * comps else { return nil }
        let matrices = zip(skinner.bones, ibms).map { bone, ibm in
            bone.simdWorldTransform * simd_float4x4(ibm.scnMatrix4Value)
        }
        let step = max(1, positions.count / maxSamples)
        var out: [SIMD3<Float>] = []
        out.reserveCapacity(positions.count / step + 1)
        var v = 0
        while v < positions.count {
            let p = SIMD4<Float>(positions[v], 1)
            var acc = SIMD4<Float>(repeating: 0)
            var total: Float = 0
            for k in 0..<comps {
                let w = weights[v * comps + k]
                let j = Int(joints[v * comps + k])
                guard w > 0, j >= 0, j < matrices.count else { continue }
                acc += w * (matrices[j] * p)
                total += w
            }
            if total > 1e-6 { out.append(SIMD3<Float>(acc.x, acc.y, acc.z) / total) }
            v += step
        }
        return out
    }

    /// 把几何源读成 Float 数组（支持 float32 与 8/16/32 位无符号整数）。
    static func readScalars(_ s: SCNGeometrySource) -> [Float]? {
        let comps = s.componentsPerVector, bpc = s.bytesPerComponent
        let stride = s.dataStride == 0 ? comps * bpc : s.dataStride
        let count = s.vectorCount
        guard count > 0, s.data.count >= s.dataOffset + (count - 1) * stride + comps * bpc else { return nil }
        return s.data.withUnsafeBytes { raw -> [Float]? in
            var out = [Float]()
            out.reserveCapacity(count * comps)
            for i in 0..<count {
                for c in 0..<comps {
                    let o = s.dataOffset + i * stride + c * bpc
                    if s.usesFloatComponents {
                        guard bpc == 4 else { return nil }
                        out.append(raw.loadUnaligned(fromByteOffset: o, as: Float.self))
                    } else {
                        switch bpc {
                        case 1: out.append(Float(raw.load(fromByteOffset: o, as: UInt8.self)))
                        case 2: out.append(Float(raw.loadUnaligned(fromByteOffset: o, as: UInt16.self)))
                        case 4: out.append(Float(raw.loadUnaligned(fromByteOffset: o, as: UInt32.self)))
                        default: return nil
                        }
                    }
                }
            }
            return out
        }
    }

    static func worldScale(_ node: SCNNode) -> Float {
        let c = node.simdWorldTransform.columns.0
        let s = simd_length(SIMD3<Float>(c.x, c.y, c.z))
        return s > 1e-6 ? s : 1
    }
}
