import Foundation
import SceneKit
import UIKit
import Metal
import simd

/// 把 SCNScene 写成 glTF 2.0 二进制（.glb）：
/// 节点层级、网格（位置 / 法线 / UV / 蒙皮）、PBR 材质与嵌入贴图、骨骼蒙皮、
/// 动画（逐帧采样 SceneKit 动画后写成 TRS 关键帧）。
enum GLBExporter {
    struct Summary {
        var nodes = 0
        var meshes = 0
        var materials = 0
        var images = 0
        var skins = 0
        var animations = 0
        var channels = 0
    }

    enum ExportError: LocalizedError {
        case empty
        var errorDescription: String? { "场景里没有可导出的网格。" }
    }

    static let fps: Double = 30

    @MainActor
    @discardableResult
    static func export(_ scene: SCNScene, to url: URL) throws -> Summary {
        SceneQuery.removeOverlays(scene)
        let builder = Builder(scene: scene)
        let summary = try builder.build()
        try builder.glbData().write(to: url, options: .atomic)
        return summary
    }

    // MARK: -

    @MainActor
    final class Builder {
        let scene: SCNScene
        var bin = Data()
        var bufferViews: [[String: Any]] = []
        var accessors: [[String: Any]] = []
        var nodesJSON: [[String: Any]] = []
        var meshesJSON: [[String: Any]] = []
        var materialsJSON: [[String: Any]] = []
        var texturesJSON: [[String: Any]] = []
        var imagesJSON: [[String: Any]] = []
        var skinsJSON: [[String: Any]] = []
        var animationsJSON: [[String: Any]] = []
        var rootIndices: [Int] = []

        var nodeList: [SCNNode] = []
        var nodeIndex: [ObjectIdentifier: Int] = [:]
        var materialIndex: [ObjectIdentifier: Int] = [:]
        var imageIndex: [ObjectIdentifier: Int] = [:]
        var meshCache: [String: Int] = [:]
        var summary = Summary()

        init(scene: SCNScene) { self.scene = scene }

        func build() throws -> Summary {
            // 1. 节点编号（深度优先，跳过辅助节点）
            func visit(_ node: SCNNode) {
                guard !SceneQuery.isOverlay(node) else { return }
                nodeIndex[ObjectIdentifier(node)] = nodeList.count
                nodeList.append(node)
                node.childNodes.forEach(visit)
            }
            scene.rootNode.childNodes.forEach(visit)
            rootIndices = scene.rootNode.childNodes.compactMap { nodeIndex[ObjectIdentifier($0)] }
            guard nodeList.contains(where: { $0.geometry != nil }) else { throw ExportError.empty }

            // 2. 节点 / 网格 / 蒙皮
            for node in nodeList {
                var json: [String: Any] = [:]
                if let name = node.name, !name.isEmpty { json["name"] = name }
                let t = node.simdPosition, r = node.simdOrientation, s = node.simdScale
                if t != .zero { json["translation"] = [t.x, t.y, t.z].map(Double.init) }
                if r.vector != SIMD4<Float>(0, 0, 0, 1) { json["rotation"] = [r.imag.x, r.imag.y, r.imag.z, r.real].map(Double.init) }
                if s != SIMD3<Float>(repeating: 1) { json["scale"] = [s.x, s.y, s.z].map(Double.init) }
                let children = node.childNodes.compactMap { nodeIndex[ObjectIdentifier($0)] }
                if !children.isEmpty { json["children"] = children }
                if let mesh = meshIndex(for: node) {
                    json["mesh"] = mesh
                    if let skinner = node.skinner, let skin = skinIndex(for: skinner) { json["skin"] = skin }
                }
                nodesJSON.append(json)
            }
            summary.nodes = nodesJSON.count
            summary.meshes = meshesJSON.count
            summary.materials = materialsJSON.count
            summary.images = imagesJSON.count
            summary.skins = skinsJSON.count

            // 3. 动画
            bakeAnimations()
            summary.animations = animationsJSON.count
            return summary
        }

        // MARK: 缓冲区

        func align4() { while bin.count % 4 != 0 { bin.append(0) } }

        func addBufferView(_ data: Data, target: Int? = nil) -> Int {
            align4()
            var view: [String: Any] = ["buffer": 0, "byteOffset": bin.count, "byteLength": data.count]
            if let target { view["target"] = target }
            bin.append(data)
            bufferViews.append(view)
            return bufferViews.count - 1
        }

        func floatAccessor(_ values: [Float], type: String, components: Int, minMax: Bool, target: Int? = 34962) -> Int {
            let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
            var json: [String: Any] = ["bufferView": addBufferView(data, target: target), "componentType": 5126,
                                       "count": values.count / components, "type": type]
            if minMax {
                var lo = [Float](repeating: .greatestFiniteMagnitude, count: components)
                var hi = [Float](repeating: -.greatestFiniteMagnitude, count: components)
                for i in 0..<(values.count / components) {
                    for c in 0..<components {
                        lo[c] = min(lo[c], values[i * components + c])
                        hi[c] = max(hi[c], values[i * components + c])
                    }
                }
                json["min"] = lo.map(Double.init)
                json["max"] = hi.map(Double.init)
            }
            accessors.append(json)
            return accessors.count - 1
        }

        func uint16Accessor(_ values: [UInt16], type: String, components: Int) -> Int {
            let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
            accessors.append(["bufferView": addBufferView(data, target: 34962), "componentType": 5123,
                              "count": values.count / components, "type": type])
            return accessors.count - 1
        }

        func indexAccessor(_ values: [UInt32]) -> Int {
            let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
            accessors.append(["bufferView": addBufferView(data, target: 34963), "componentType": 5125,
                              "count": values.count, "type": "SCALAR"])
            return accessors.count - 1
        }

        // MARK: 网格

        func meshIndex(for node: SCNNode) -> Int? {
            guard let geometry = node.skinner?.baseGeometry ?? node.geometry else { return nil }
            let key = "\(ObjectIdentifier(geometry).hashValue)-\(node.skinner.map { "\(ObjectIdentifier($0).hashValue)" } ?? "static")"
            if let cached = meshCache[key] { return cached }

            guard let posSource = geometry.sources(for: .vertex).first,
                  let positions = MeshDecimator.readVectors(posSource, components: 3), !positions.isEmpty else { return nil }
            let count = positions.count
            var attributes: [String: Int] = [:]
            attributes["POSITION"] = floatAccessor(positions.flatMap { [$0.x, $0.y, $0.z] }, type: "VEC3", components: 3, minMax: true)
            if let n = geometry.sources(for: .normal).first.flatMap({ MeshDecimator.readVectors($0, components: 3) }), n.count == count {
                let normals = n.flatMap { v -> [Float] in
                    let l = simd_length(v)
                    let u = l > 1e-8 ? v / l : SIMD3<Float>(0, 1, 0)
                    return [u.x, u.y, u.z]
                }
                attributes["NORMAL"] = floatAccessor(normals, type: "VEC3", components: 3, minMax: false)
            }
            if let uv = geometry.sources(for: .texcoord).first.flatMap({ MeshDecimator.readVectors($0, components: 2) }), uv.count == count {
                attributes["TEXCOORD_0"] = floatAccessor(uv.flatMap { [$0.x, $0.y] }, type: "VEC2", components: 2, minMax: false)
            }
            if let skinner = node.skinner, let (joints, weights) = skinData(skinner, vertexCount: count) {
                attributes["JOINTS_0"] = uint16Accessor(joints, type: "VEC4", components: 4)
                attributes["WEIGHTS_0"] = floatAccessor(weights, type: "VEC4", components: 4, minMax: false)
            }

            var primitives: [[String: Any]] = []
            let materials = node.geometry?.materials ?? geometry.materials
            for (i, element) in geometry.elements.enumerated() {
                guard let indices = triangleIndices(element), !indices.isEmpty,
                      indices.allSatisfy({ Int($0) < count }) else { continue }
                var prim: [String: Any] = ["attributes": attributes, "indices": indexAccessor(indices), "mode": 4]
                if !materials.isEmpty { prim["material"] = materialIndex(for: materials[i % materials.count]) }
                primitives.append(prim)
            }
            guard !primitives.isEmpty else { return nil }
            var mesh: [String: Any] = ["primitives": primitives]
            if let name = geometry.name ?? node.name { mesh["name"] = name }
            meshesJSON.append(mesh)
            meshCache[key] = meshesJSON.count - 1
            return meshesJSON.count - 1
        }

        func triangleIndices(_ e: SCNGeometryElement) -> [UInt32]? {
            switch e.primitiveType {
            case .triangles:
                return MeshDecimator.readIndices(e)
            case .triangleStrip:
                let n = e.primitiveCount + 2
                let bpi = e.bytesPerIndex
                guard [1, 2, 4].contains(bpi), e.data.count >= n * bpi else { return nil }
                let strip: [UInt32] = e.data.withUnsafeBytes { raw in
                    (0..<n).map { i -> UInt32 in
                        switch bpi {
                        case 1: return UInt32(raw.load(fromByteOffset: i, as: UInt8.self))
                        case 2: return UInt32(raw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self))
                        default: return raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                        }
                    }
                }
                var out: [UInt32] = []
                for i in 0..<(n - 2) {
                    let a = strip[i], b = strip[i + 1], c = strip[i + 2]
                    if a == b || b == c || a == c { continue }
                    out += i % 2 == 0 ? [a, b, c] : [b, a, c]
                }
                return out
            default:
                return nil
            }
        }

        /// 每顶点取权重最大的 4 根骨骼并归一化。
        func skinData(_ skinner: SCNSkinner, vertexCount: Int) -> ([UInt16], [Float])? {
            guard let w = SceneQuery.readScalars(skinner.boneWeights),
                  let j = SceneQuery.readScalars(skinner.boneIndices) else { return nil }
            let comps = skinner.boneWeights.componentsPerVector
            guard comps > 0, skinner.boneIndices.componentsPerVector == comps,
                  w.count >= vertexCount * comps, j.count >= vertexCount * comps else { return nil }
            var joints = [UInt16](repeating: 0, count: vertexCount * 4)
            var weights = [Float](repeating: 0, count: vertexCount * 4)
            let boneCount = skinner.bones.count
            for v in 0..<vertexCount {
                var pairs: [(Float, UInt16)] = []
                for k in 0..<comps {
                    let weight = w[v * comps + k], joint = Int(j[v * comps + k])
                    if weight > 0, joint >= 0, joint < boneCount { pairs.append((weight, UInt16(joint))) }
                }
                pairs.sort { $0.0 > $1.0 }
                let top = pairs.prefix(4)
                let total = top.reduce(0) { $0 + $1.0 }
                if total <= 1e-6 {
                    weights[v * 4] = 1
                    continue
                }
                for (k, p) in top.enumerated() {
                    joints[v * 4 + k] = p.1
                    weights[v * 4 + k] = p.0 / total
                }
            }
            return (joints, weights)
        }

        var skinCache: [ObjectIdentifier: Int] = [:]

        func skinIndex(for skinner: SCNSkinner) -> Int? {
            if let cached = skinCache[ObjectIdentifier(skinner)] { return cached }
            let joints = skinner.bones.compactMap { nodeIndex[ObjectIdentifier($0)] }
            guard joints.count == skinner.bones.count, !joints.isEmpty,
                  let ibms = skinner.boneInverseBindTransforms, ibms.count == joints.count else { return nil }
            var matrices: [Float] = []
            for value in ibms {
                let m = simd_float4x4(value.scnMatrix4Value)
                for c in 0..<4 { matrices += [m[c].x, m[c].y, m[c].z, m[c].w] }
            }
            let accessor = floatAccessor(matrices, type: "MAT4", components: 16, minMax: false, target: nil)
            var skin: [String: Any] = ["joints": joints, "inverseBindMatrices": accessor]
            if let skeleton = skinner.skeleton, let idx = nodeIndex[ObjectIdentifier(skeleton)] { skin["skeleton"] = idx }
            skinsJSON.append(skin)
            skinCache[ObjectIdentifier(skinner)] = skinsJSON.count - 1
            return skinsJSON.count - 1
        }

        // MARK: 材质与贴图

        func materialIndex(for m: SCNMaterial) -> Int {
            if let cached = materialIndex[ObjectIdentifier(m)] { return cached }
            var pbr: [String: Any] = [:]
            var json: [String: Any] = [:]
            if let name = m.name { json["name"] = name }

            var baseFactor: [Double] = [1, 1, 1, Double(m.transparency)]
            if let color = m.diffuse.contents as? UIColor {
                let c = rgba(color)
                baseFactor = [c.0, c.1, c.2, c.3 * Double(m.transparency)]
            } else if let tex = textureIndex(m.diffuse.contents) {
                pbr["baseColorTexture"] = ["index": tex]
                if let tint = m.multiply.contents as? UIColor {
                    let c = rgba(tint)
                    baseFactor = [c.0, c.1, c.2, Double(m.transparency)]
                }
            }
            pbr["baseColorFactor"] = baseFactor
            var metallic = scalar(m.metalness.contents, fallback: 0)
            var roughness = scalar(m.roughness.contents, fallback: 0.6)
            if let tex = metallicRoughnessTexture(m) {
                pbr["metallicRoughnessTexture"] = ["index": tex]
                if SceneQuery.isImageContents(m.metalness.contents) { metallic = 1 }
                if SceneQuery.isImageContents(m.roughness.contents) { roughness = 1 }
            }
            pbr["metallicFactor"] = metallic
            pbr["roughnessFactor"] = roughness
            json["pbrMetallicRoughness"] = pbr
            if let tex = textureIndex(m.normal.contents) { json["normalTexture"] = ["index": tex] }
            if let tex = textureIndex(m.ambientOcclusion.contents) { json["occlusionTexture"] = ["index": tex] }
            if let tex = textureIndex(m.emission.contents) {
                json["emissiveTexture"] = ["index": tex]
                json["emissiveFactor"] = [1.0, 1.0, 1.0]
            } else if let e = m.emission.contents as? UIColor {
                let c = rgba(e)
                if c.0 + c.1 + c.2 > 0.001 { json["emissiveFactor"] = [c.0, c.1, c.2] }
            }
            if m.isDoubleSided { json["doubleSided"] = true }
            if baseFactor[3] < 0.999 || m.blendMode == .alpha && m.transparency < 1 { json["alphaMode"] = "BLEND" }
            if m.lightingModel == .constant { json["extensions"] = ["KHR_materials_unlit": [String: Any]()] }

            materialsJSON.append(json)
            materialIndex[ObjectIdentifier(m)] = materialsJSON.count - 1
            return materialsJSON.count - 1
        }

        func rgba(_ color: UIColor) -> (Double, Double, Double, Double) {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            if !color.getRed(&r, green: &g, blue: &b, alpha: &a) {
                var w: CGFloat = 0
                color.getWhite(&w, alpha: &a)
                r = w; g = w; b = w
            }
            func clamp(_ v: CGFloat) -> Double { Double(min(max(v, 0), 1)) }
            return (clamp(r), clamp(g), clamp(b), clamp(a))
        }

        func scalar(_ contents: Any?, fallback: Double) -> Double {
            if let n = contents as? NSNumber { return min(max(n.doubleValue, 0), 1) }
            if let c = contents as? UIColor {
                var w: CGFloat = 0, a: CGFloat = 0
                c.getWhite(&w, alpha: &a)
                return Double(min(max(w, 0), 1))
            }
            return fallback
        }

        func textureIndex(_ contents: Any?) -> Int? {
            guard let contents, SceneQuery.isImageContents(contents) else { return nil }
            let key = ObjectIdentifier(contents as AnyObject)
            if let cached = imageIndex[key] { return cached }
            guard let image = SceneQuery.image(from: contents) else { return nil }
            return addTexture(image, key: key)
        }

        func addTexture(_ image: UIImage, key: ObjectIdentifier?) -> Int? {
            let alpha = SceneOptimizer.hasAlpha(image)
            guard let data = alpha ? image.pngData() : image.jpegData(compressionQuality: 0.9) else { return nil }
            let view = addBufferView(data)
            imagesJSON.append(["bufferView": view, "mimeType": alpha ? "image/png" : "image/jpeg"])
            texturesJSON.append(["source": imagesJSON.count - 1, "sampler": 0])
            let index = texturesJSON.count - 1
            if let key { imageIndex[key] = index }
            return index
        }

        /// glTF 要求金属度在 B 通道、粗糙度在 G 通道的合成贴图。
        func metallicRoughnessTexture(_ m: SCNMaterial) -> Int? {
            let metal = SceneQuery.isImageContents(m.metalness.contents) ? SceneQuery.image(from: m.metalness.contents) : nil
            let rough = SceneQuery.isImageContents(m.roughness.contents) ? SceneQuery.image(from: m.roughness.contents) : nil
            guard metal != nil || rough != nil else { return nil }
            if let metal, let rough, metal === rough { return textureIndex(m.metalness.contents) }
            let size = (metal ?? rough)!.cgImage.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 512, height: 512)
            func gray(_ image: UIImage?, fill: Double) -> [UInt8] {
                let w = Int(size.width), h = Int(size.height)
                var px = [UInt8](repeating: UInt8(fill * 255), count: w * h)
                guard let cg = image?.cgImage,
                      let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return px }
                ctx.draw(cg, in: CGRect(origin: .zero, size: size))
                return px
            }
            let mPx = gray(metal, fill: scalar(m.metalness.contents, fallback: 0))
            let rPx = gray(rough, fill: scalar(m.roughness.contents, fallback: 0.6))
            let w = Int(size.width), h = Int(size.height)
            var rgba = [UInt8](repeating: 255, count: w * h * 4)
            for i in 0..<(w * h) {
                rgba[i * 4] = 255
                rgba[i * 4 + 1] = rPx[i]
                rgba[i * 4 + 2] = mPx[i]
            }
            guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
                  let cg = ctx.makeImage() else { return nil }
            return addTexture(UIImage(cgImage: cg), key: nil)
        }

        // MARK: 动画

        /// 逐帧离屏渲染推进 SceneKit 动画，读取每个节点的呈现变换。
        /// 用动画的临时副本（改为场景时间轴），不影响原播放器。
        func bakeAnimations() {
            let clips = AnimationLibrary.collect(scene)
            guard !clips.isEmpty else { return }
            let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
            renderer.scene = scene
            AnimationLibrary.stopAll(scene)
            let rest = nodeList.map(\.simdTransform)
            let bakeKey = SceneQuery.overlayPrefix + "bake"

            // 预热：第一次渲染会编译管线、建立动画时间基准
            renderer.sceneTime = 0
            _ = renderer.snapshot(atTime: 0, with: CGSize(width: 4, height: 4), antialiasingMode: .none)

            for clip in clips {
                guard clip.duration > 0 else { continue }
                var json = sample(clip, renderer: renderer, bakeKey: bakeKey, rest: rest)
                if json == nil { json = sample(clip, renderer: renderer, bakeKey: bakeKey, rest: rest) }  // 偶发首帧未生效时重试
                print("GLBBAKE \(clip.name) channels \((json?["channels"] as? [Any])?.count ?? 0)")
                if let json { animationsJSON.append(json) }
            }
        }

        private func sample(_ clip: AnimationClip, renderer: SCNRenderer, bakeKey: String, rest: [simd_float4x4]) -> [String: Any]? {
            let duration = clip.duration
            let frames = min(max(2, Int((duration * fps).rounded(.up)) + 1), 3000)
            for entry in clip.entries {
                guard let copy = entry.player.animation.copy() as? SCNAnimation else { continue }
                copy.usesSceneTimeBase = true
                copy.repeatCount = 1
                copy.isRemovedOnCompletion = false
                copy.timeOffset = 0
                let temp = SCNAnimationPlayer(animation: copy)
                entry.node.addAnimationPlayer(temp, forKey: bakeKey)
                temp.play()
            }
            // 新加的动画在下一次渲染才开始生效
            for _ in 0..<2 {
                renderer.sceneTime = 0
                _ = renderer.snapshot(atTime: 0, with: CGSize(width: 4, height: 4), antialiasingMode: .none)
            }
            var samples = [[simd_float4x4]](repeating: [], count: nodeList.count)
            var times: [Float] = []
            for f in 0..<frames {
                // 均匀分布在 [0, duration]：时间戳严格递增（glTF 规范要求）
                let t = duration * Double(f) / Double(frames - 1)
                times.append(Float(t))
                renderer.sceneTime = t
                _ = renderer.snapshot(atTime: t, with: CGSize(width: 4, height: 4), antialiasingMode: .none)
                for (i, node) in nodeList.enumerated() {
                    samples[i].append(node.presentation.simdTransform)
                }
            }
            for entry in clip.entries { entry.node.removeAnimation(forKey: bakeKey) }
            for (i, node) in nodeList.enumerated() { node.simdTransform = rest[i] }
            return animationJSON(name: clip.name, times: times, samples: samples)
        }

        func decompose(_ m: simd_float4x4) -> (SIMD3<Float>, simd_quatf, SIMD3<Float>) {
            let t = SIMD3<Float>(m.columns.3.x, m.columns.3.y, m.columns.3.z)
            var c0 = SIMD3<Float>(m.columns.0.x, m.columns.0.y, m.columns.0.z)
            var c1 = SIMD3<Float>(m.columns.1.x, m.columns.1.y, m.columns.1.z)
            var c2 = SIMD3<Float>(m.columns.2.x, m.columns.2.y, m.columns.2.z)
            var s = SIMD3<Float>(simd_length(c0), simd_length(c1), simd_length(c2))
            if simd_dot(simd_cross(c0, c1), c2) < 0 { s.x = -s.x }
            if s.x != 0 { c0 /= s.x }
            if s.y != 0 { c1 /= s.y }
            if s.z != 0 { c2 /= s.z }
            let q = simd_quatf(simd_float3x3(c0, c1, c2))
            return (t, simd_normalize(q), s)
        }

        func animationJSON(name: String, times: [Float], samples: [[simd_float4x4]]) -> [String: Any]? {
            var samplers: [[String: Any]] = []
            var channels: [[String: Any]] = []
            var inputAccessor: Int?
            func input() -> Int {
                if let inputAccessor { return inputAccessor }
                let a = floatAccessor(times, type: "SCALAR", components: 1, minMax: true, target: nil)
                inputAccessor = a
                return a
            }
            for (i, frames) in samples.enumerated() where frames.count == times.count {
                let parts = frames.map(decompose)
                let tr = parts.map(\.0), sc = parts.map(\.2)
                var rot = parts.map(\.1)
                // 四元数连续性：避免插值绕远路
                for k in 1..<rot.count where simd_dot(rot[k].vector, rot[k - 1].vector) < 0 { rot[k] = simd_quatf(vector: -rot[k].vector) }
                func varies<T>(_ values: [T], _ distance: (T, T) -> Float) -> Bool {
                    values.contains { distance($0, values[0]) > 1e-5 }
                }
                let restT = decompose(nodeList[i].simdTransform)
                let tVaries = varies(tr) { simd_length($0 - $1) } || simd_length(tr[0] - restT.0) > 1e-5
                let rVaries = varies(rot) { 1 - abs(simd_dot($0.vector, $1.vector)) } || 1 - abs(simd_dot(rot[0].vector, restT.1.vector)) > 1e-6
                let sVaries = varies(sc) { simd_length($0 - $1) } || simd_length(sc[0] - restT.2) > 1e-5
                if tVaries {
                    samplers.append(["input": input(), "output": floatAccessor(tr.flatMap { [$0.x, $0.y, $0.z] }, type: "VEC3", components: 3, minMax: false, target: nil), "interpolation": "LINEAR"])
                    channels.append(["sampler": samplers.count - 1, "target": ["node": i, "path": "translation"]])
                }
                if rVaries {
                    samplers.append(["input": input(), "output": floatAccessor(rot.flatMap { [$0.imag.x, $0.imag.y, $0.imag.z, $0.real] }, type: "VEC4", components: 4, minMax: false, target: nil), "interpolation": "LINEAR"])
                    channels.append(["sampler": samplers.count - 1, "target": ["node": i, "path": "rotation"]])
                }
                if sVaries {
                    samplers.append(["input": input(), "output": floatAccessor(sc.flatMap { [$0.x, $0.y, $0.z] }, type: "VEC3", components: 3, minMax: false, target: nil), "interpolation": "LINEAR"])
                    channels.append(["sampler": samplers.count - 1, "target": ["node": i, "path": "scale"]])
                }
            }
            guard !channels.isEmpty else { return nil }
            summary.channels += channels.count
            return ["name": name, "samplers": samplers, "channels": channels]
        }

        // MARK: 输出

        func glbData() throws -> Data {
            var json: [String: Any] = [
                "asset": ["version": "2.0", "generator": "Moon Studio"],
                "scene": 0,
                "scenes": [["nodes": rootIndices]],
                "nodes": nodesJSON,
                "meshes": meshesJSON,
                "buffers": [["byteLength": 0]],
            ]
            if !materialsJSON.isEmpty { json["materials"] = materialsJSON }
            if !texturesJSON.isEmpty {
                json["textures"] = texturesJSON
                json["images"] = imagesJSON
                json["samplers"] = [["magFilter": 9729, "minFilter": 9987, "wrapS": 10497, "wrapT": 10497]]
            }
            if !skinsJSON.isEmpty { json["skins"] = skinsJSON }
            if !animationsJSON.isEmpty { json["animations"] = animationsJSON }
            if materialsJSON.contains(where: { $0["extensions"] != nil }) { json["extensionsUsed"] = ["KHR_materials_unlit"] }
            align4()
            json["buffers"] = [["byteLength": bin.count]]
            json["bufferViews"] = bufferViews
            json["accessors"] = accessors

            var jsonData = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
            while jsonData.count % 4 != 0 { jsonData.append(0x20) }

            var out = Data()
            func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { out.append(contentsOf: $0) } }
            out.append(contentsOf: Array("glTF".utf8))
            u32(2)
            u32(12 + 8 + jsonData.count + 8 + bin.count)
            u32(jsonData.count)
            out.append(contentsOf: Array("JSON".utf8))
            out.append(jsonData)
            u32(bin.count)
            out.append(contentsOf: [0x42, 0x49, 0x4E, 0x00])
            out.append(bin)
            return out
        }
    }
}
