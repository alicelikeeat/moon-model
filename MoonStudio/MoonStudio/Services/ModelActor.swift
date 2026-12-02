import SceneKit
import UIKit
import simd

/// 把导入的人形模型（Mixamo / AccuRIG / Tripo 自动绑骨 / VRM / Blender .L/.R）绑定到 Moon Rig：
/// 正向：人偶关节旋转 → 模型骨骼（与 Moon Action Retargeter、Moon Wardrobe 相同的算法和命名表）；
/// 反向：模型骨骼（例如模型自带的动画）→ 人偶关节角度，用于把模型动画转成招式。
@MainActor
final class RigBinding {
    struct Link {
        let joint: MAJoint
        let bone: SCNNode
        /// 绑定姿态下骨骼在 container 坐标里的朝向
        let bind: simd_quatf
        /// 把骨骼静止方向转到 Moon Rig 静止方向（手臂、腿朝下，脊柱朝上）
        let correction: simd_quatf
        var rest: simd_quatf { correction * bind }
    }

    let container: SCNNode
    private(set) var links: [Link] = []
    private(set) var bones: [String: SCNNode] = [:]
    var mappedCount: Int { links.count }
    var isValid: Bool { links.count >= 6 }
    var mappedJoints: [MAJoint] { links.map(\.joint) }

    static let names: [String: [String]] = [
        "spine": ["spine1", "spine01", "spine2", "chest", "spine", "upperchest", "ccbasespine01", "jbipcspine1", "bip01spine1"],
        "neck": ["neck", "neck1", "ccbaseneck", "jbipcneck", "bip01neck"],
        "head": ["head", "ccbasehead", "jbipchead", "bip01head"],
        "shoulderL": ["leftarm", "leftupperarm", "upperarml", "upperarmleft", "luparm", "lupperarm", "ccbaselupperarm", "arml",
                      "jbiplupperarm", "bip01lupperarm"],
        "elbowL": ["leftforearm", "leftlowerarm", "forearml", "lowerarml", "lforearm", "ccbaselforearm", "jbipllowerarm", "bip01lforearm"],
        "handL": ["lefthand", "handl", "lhand", "ccbaselhand", "jbiplhand", "bip01lhand"],
        "shoulderR": ["rightarm", "rightupperarm", "upperarmr", "upperarmright", "ruparm", "rupperarm", "ccbaserupperarm", "armr",
                      "jbiprupperarm", "bip01rupperarm"],
        "elbowR": ["rightforearm", "rightlowerarm", "forearmr", "lowerarmr", "rforearm", "ccbaserforearm", "jbiprlowerarm", "bip01rforearm"],
        "handR": ["righthand", "handr", "rhand", "ccbaserhand", "jbiprhand", "bip01rhand"],
        "hipL": ["leftupleg", "leftupperleg", "thighl", "upperlegl", "lthigh", "leftthigh", "ccbaselthigh", "jbiplupperleg", "bip01lthigh"],
        "kneeL": ["leftleg", "leftlowerleg", "calfl", "lowerlegl", "shinl", "lcalf", "leftshin", "ccbaselcalf", "jbipllowerleg", "bip01lcalf"],
        "footL": ["leftfoot", "footl", "lfoot", "ccbaselfoot", "jbiplfoot", "bip01lfoot"],
        "hipR": ["rightupleg", "rightupperleg", "thighr", "upperlegr", "rthigh", "rightthigh", "ccbaserthigh", "jbiprupperleg", "bip01rthigh"],
        "kneeR": ["rightleg", "rightlowerleg", "calfr", "lowerlegr", "shinr", "rcalf", "rightshin", "ccbasercalf", "jbiprlowerleg", "bip01rcalf"],
        "footR": ["rightfoot", "footr", "rfoot", "ccbaserfoot", "jbiprfoot", "bip01rfoot"],
        "hips": ["hips", "pelvis", "hip", "ccbasehip", "jbipchips", "bip01pelvis", "root"],
    ]

    /// 人偶关节的父关节（与 Mannequin 层级一致；nil = 身体）。
    static let parent: [MAJoint: MAJoint] = [
        .head: .spine, .shoulderL: .spine, .shoulderR: .spine, .elbowL: .shoulderL, .elbowR: .shoulderR, .kneeL: .hipL, .kneeR: .hipR,
    ]

    static func normalize(_ s: String) -> String {
        var n = s
        if let r = n.range(of: ":", options: .backwards) { n = String(n[r.upperBound...]) }
        if let r = n.range(of: "|", options: .backwards) { n = String(n[r.upperBound...]) }
        n = n.lowercased().replacingOccurrences(of: "mixamorig", with: "")
        return n.filter { $0.isLetter || $0.isNumber }
    }

    init(container: SCNNode) {
        self.container = container
        var byName: [String: SCNNode] = [:]
        container.enumerateHierarchy { n, _ in
            guard let name = n.name, n.geometry == nil else { return }
            let k = RigBinding.normalize(name)
            if byName[k] == nil { byName[k] = n }
        }
        func find(_ key: String) -> SCNNode? {
            for cand in RigBinding.names[key] ?? [] { if let n = byName[cand] { return n } }
            return nil
        }
        for key in RigBinding.names.keys { if let n = find(key) { bones[key] = n } }
        let down = SIMD3<Float>(0, -1, 0), up = SIMD3<Float>(0, 1, 0)
        let pairs: [(MAJoint, String, String?, SIMD3<Float>?)] = [
            (.spine, "spine", "neck", up), (.head, "head", nil, nil),
            (.shoulderL, "shoulderL", "elbowL", down), (.elbowL, "elbowL", "handL", down),
            (.shoulderR, "shoulderR", "elbowR", down), (.elbowR, "elbowR", "handR", down),
            (.hipL, "hipL", "kneeL", down), (.kneeL, "kneeL", "footL", down),
            (.hipR, "hipR", "kneeR", down), (.kneeR, "kneeR", "footR", down),
        ]
        for (joint, key, childKey, rest) in pairs {
            guard let bone = find(key) else { continue }
            let bind = RigBinding.orientation(of: bone, in: container)
            var corr = simd_quatf(angle: 0, axis: [0, 1, 0])
            if let rest, let ck = childKey, let child = find(ck) ?? (key == "spine" ? find("head") : nil) {
                let d = child.simdConvertPosition(.zero, to: container) - bone.simdConvertPosition(.zero, to: container)
                if simd_length(d) > 1e-5 { corr = simd_quatf(from: simd_normalize(d), to: rest) }
            }
            links.append(Link(joint: joint, bone: bone, bind: bind, correction: corr))
        }
    }

    static func orientation(of n: SCNNode, in c: SCNNode, presentation: Bool = false) -> simd_quatf {
        let node = presentation ? n.presentation : n
        let m = presentation ? node.simdWorldTransform : n.simdConvertTransform(matrix_identity_float4x4, to: c)
        let mc = presentation ? c.presentation.simdWorldTransform.inverse * m : m
        let x = simd_normalize(SIMD3(mc.columns.0.x, mc.columns.0.y, mc.columns.0.z))
        let y = simd_normalize(SIMD3(mc.columns.1.x, mc.columns.1.y, mc.columns.1.z))
        let z = simd_normalize(SIMD3(mc.columns.2.x, mc.columns.2.y, mc.columns.2.z))
        return simd_quatf(simd_float3x3(x, y, z))
    }

    /// 正向：人偶的当前姿势（各关节相对 reference，即人偶的 body 节点）→ 模型骨骼。
    /// container 的朝向必须与 reference 一致（ModelActor 保证这一点）。
    func sync(joints: [MAJoint: SCNNode], reference: SCNNode) {
        let refInv = reference.simdWorldOrientation.inverse
        let cInv = container.simdWorldOrientation.inverse
        for l in links {
            guard let j = joints[l.joint], let parent = l.bone.parent else { continue }
            let delta = refInv * j.simdWorldOrientation
            let desired = delta * l.rest
            let parentOri = cInv * parent.simdWorldOrientation
            l.bone.simdOrientation = parentOri.inverse * desired
        }
    }

    /// 反向：读取模型骨骼当前朝向，换算成人偶各关节的局部旋转（四元数，相对 container / 身体）。
    /// - Parameter yaw: 先从整体去掉的身体朝向（模型整个转身时，转身放进 body rot 而不是关节）
    func readPose(presentation: Bool, yaw: simd_quatf = simd_quatf(angle: 0, axis: [0, 1, 0])) -> [MAJoint: simd_quatf] {
        var world: [MAJoint: simd_quatf] = [:]
        let yawInv = yaw.inverse
        for l in links {
            let ori = RigBinding.orientation(of: l.bone, in: container, presentation: presentation)
            world[l.joint] = yawInv * ori * l.rest.inverse
        }
        var local: [MAJoint: simd_quatf] = [:]
        for (j, q) in world {
            if let p = RigBinding.parent[j] {
                // 父关节没有映射时（例如缺少脊柱骨骼），按父关节不转处理
                local[j] = (world[p] ?? simd_quatf(angle: 0, axis: [0, 1, 0])).inverse * q
            } else {
                local[j] = q
            }
        }
        return local
    }
}

/// 预览 / 招式用的模型「演员」：加载资料库里的模型，按人偶的髋高缩放，绑定到 Moon Rig。
@MainActor
final class ModelActor {
    enum LoadError: LocalizedError {
        case notHumanoid(found: Int)
        var errorDescription: String? {
            switch self {
            case .notHumanoid(let found):
                return "这个模型没有可识别的人形骨骼（只匹配到 \(found) 个关节，至少需要 6 个）。"
                    + "Tripo 直接生成的模型通常没有骨骼：先用 Tripo 的自动绑骨，或 Mixamo / AccuRIG 绑定后再导入。"
            }
        }
    }

    /// 跟随人偶 body 的节点：位置 = 人偶 body + offset，朝向 = 人偶 body。
    let anchor = SCNNode()
    /// 缩放 + 平移（脚底落地、髋部居中），内含 container
    let holder = SCNNode()
    let container = SCNNode()
    let binding: RigBinding
    let clips: [AnimationClip]
    let name: String
    /// 模型单位 → 人偶单位的缩放
    private(set) var scale: Float = 1
    var offset = SIMD3<Float>(0, 0, 0)

    static func load(url: URL, name: String) async throws -> ModelActor {
        let scene = try await SceneLoader.load(url: url, timeout: 60)
        return try ModelActor(scene: scene, name: name)
    }

    init(scene: SCNScene, name: String) throws {
        self.name = name
        for child in scene.rootNode.childNodes where !SceneQuery.isOverlay(child) {
            child.removeFromParentNode()
            container.addChildNode(child)
        }
        container.enumerateHierarchy { n, _ in
            n.light = nil
            n.camera = nil
        }
        // 先记下模型自带的动画（转招式用），然后停掉，骨骼由人偶驱动
        let tmp = SCNScene()
        tmp.rootNode.addChildNode(container)
        clips = AnimationLibrary.collect(tmp)
        clips.forEach { $0.stop() }
        container.removeFromParentNode()

        let binding = RigBinding(container: container)
        guard binding.isValid else { throw LoadError.notHumanoid(found: binding.mappedCount) }
        self.binding = binding

        // 尺寸：蒙皮网格按骨骼算真实形状（FBX 常见 cm / m 混用）
        var geo: [SCNNode] = []
        container.enumerateHierarchy { n, _ in if n.geometry != nil { geo.append(n) } }
        let bounds = SceneQuery.worldBounds(of: geo)
        let lo = bounds?.min ?? .zero
        let hi = bounds?.max ?? SIMD3(0, 1.8, 0)
        let hipsNode = binding.bones["hips"] ?? binding.bones["hipL"]
        let hipsPos = hipsNode?.simdConvertPosition(.zero, to: container) ?? (lo + hi) / 2
        let hipHeight = hipsPos.y - lo.y
        let target = Mannequin.hover + 0.95
        if hipHeight > 1e-4, hipsNode != nil {
            scale = target / hipHeight
        } else {
            scale = 2.3 / max(1e-4, hi.y - lo.y)
        }
        container.simdPosition = SIMD3(-hipsPos.x, -lo.y, -hipsPos.z)
        holder.simdScale = SIMD3(repeating: scale)
        holder.addChildNode(container)
        // 人偶 body 悬浮 hover，脚底在 y = 0
        holder.simdPosition = SIMD3(0, -Mannequin.hover, 0)
        anchor.addChildNode(holder)
        anchor.name = SceneQuery.overlayPrefix + "actor"
    }

    var mappedJoints: [MAJoint] { binding.mappedJoints }

    /// 跟随人偶（每帧调用）。
    func follow(_ m: Mannequin) {
        anchor.simdPosition = m.body.simdPosition + offset
        anchor.simdOrientation = m.body.simdOrientation
        binding.sync(joints: m.joints, reference: m.body)
    }

    /// 点模型身上找最近的关节（「只看模型」时直接点手臂 / 腿选关节）。
    func nearestJoint(to world: SIMD3<Float>) -> MAJoint? {
        var best: (MAJoint, Float)?
        for l in binding.links {
            // 关节「中段」：骨骼起点和下一个骨骼的中点，点在胳膊中间也能选中
            let start = l.bone.simdWorldPosition
            let end = l.bone.childNodes.first.map(\.simdWorldPosition) ?? start
            let mid = (start + end) / 2
            let d = min(simd_distance(start, world), simd_distance(mid, world))
            if best == nil || d < best!.1 { best = (l.joint, d) }
        }
        return best?.0
    }

    func contains(_ node: SCNNode) -> Bool {
        var n: SCNNode? = node
        while let c = n {
            if c === anchor { return true }
            n = c.parent
        }
        return false
    }

    // MARK: 模型动画 → 招式

    struct ConversionOptions {
        var name = "模型动画招式"
        var category: MACategory = .strike
        var maxKeys = 12
        var tolerance: Float = 0.08
        var fps: Double = 30
        /// 最长截取（秒）：Moon Action 招式一般 0.3–1.5 秒
        var maxDuration: Double = 3
        var extractBody = true
    }

    /// 逐帧离屏推进模型自带动画（与 GLB 导出烘焙相同的方法），读取骨骼朝向，换算成人偶关节角度，再精简成关键帧。
    func makeMove(from clip: AnimationClip, options: ConversionOptions = ConversionOptions()) -> MoveFromClip? {
        let duration = min(clip.duration, options.maxDuration)
        guard duration > 0.05 else { return nil }
        let frames = min(max(4, Int((duration * options.fps).rounded(.up)) + 1), 600)
        // 放进临时场景采样
        let savedParent = holder.parent
        let savedTransform = holder.simdTransform
        holder.removeFromParentNode()
        let scene = SCNScene()
        scene.rootNode.addChildNode(holder)
        holder.simdPosition = .zero
        defer {
            for entry in clip.entries { entry.node.removeAnimation(forKey: ModelActor.sampleKey) }
            holder.removeFromParentNode()
            holder.simdTransform = savedTransform
            savedParent?.addChildNode(holder)
        }
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = scene
        renderer.sceneTime = 0
        _ = renderer.snapshot(atTime: 0, with: CGSize(width: 4, height: 4), antialiasingMode: .none)
        let hips = binding.bones["hips"]
        let hipsRest = hips.map { RigBinding.orientation(of: $0, in: container) }
        var times: [Double] = []
        var dense: [MoveEvaluator.Sample] = []
        // 偶尔新加的动画在前几次离屏渲染里还没生效（采到的全是静止姿势）：检测到就重新加动画、多预热几帧再采一次
        for attempt in 0..<3 {
            for entry in clip.entries { entry.node.removeAnimation(forKey: ModelActor.sampleKey) }
            times = []
            dense = []
            for entry in clip.entries {
                guard let copy = entry.player.animation.copy() as? SCNAnimation else { continue }
                copy.usesSceneTimeBase = true
                copy.repeatCount = 1
                copy.isRemovedOnCompletion = false
                copy.timeOffset = 0
                let temp = SCNAnimationPlayer(animation: copy)
                entry.node.addAnimationPlayer(temp, forKey: ModelActor.sampleKey)
                temp.play()
            }
            for _ in 0..<(2 + attempt * 4) {
                renderer.sceneTime = 0
                _ = renderer.snapshot(atTime: 0, with: CGSize(width: 4, height: 4), antialiasingMode: .none)
            }

            var hips0: SIMD3<Float>?
            var yaw0: Float?
            for f in 0..<frames {
                let t = duration * Double(f) / Double(frames - 1)
                renderer.sceneTime = t
                _ = renderer.snapshot(atTime: t, with: CGSize(width: 4, height: 4), antialiasingMode: .none)
                // 身体朝向：髋部骨骼的前方（+Z）在水平面上的角度
                var yaw: Float = 0
                if let hips, let hipsRest {
                    let now = RigBinding.orientation(of: hips, in: container, presentation: true)
                    let rel = now * hipsRest.inverse
                    let fwd = rel.act(SIMD3<Float>(0, 0, 1))
                    yaw = atan2(fwd.x, fwd.z)
                }
                if yaw0 == nil { yaw0 = yaw }
                let yawQ = simd_quatf(angle: yaw - (yaw0 ?? 0), axis: [0, 1, 0])
                let local = binding.readPose(presentation: true, yaw: yawQ)
                var pose: [MAJoint: SIMD3<Float>] = [:]
                for (j, q) in local { pose[j] = PoseRetargeter.euler(q) }
                var body = SIMD3<Float>(repeating: 0)
                if options.extractBody, let hips {
                    let p = hips.presentation.simdWorldPosition   // 临时场景世界 = 人偶 body 的父坐标（已缩放）
                    if hips0 == nil { hips0 = p }
                    body = p - hips0!
                }
                times.append(t)
                dense.append(MoveEvaluator.Sample(pose: pose, body: body, rot: SIMD3(0, yaw - (yaw0 ?? 0), 0)))
            }
            if ModelActor.moves(dense) { break }
            print("MODELACTOR sampling attempt \(attempt) saw no motion, retrying")
        }
        guard ModelActor.moves(dense) else { return nil }
        dense = MotionToMove.unwrapAndSmooth(dense, radius: 0)

        // 命中帧：手 / 脚末端相对身体速度最快的一帧（用人偶正向运动学算）
        let impact = ModelActor.fastestEffectorFrame(dense, times: times)
        let keyIdx = MotionToMove.reduce(dense, times: times, must: [0, impact, dense.count - 1],
                                         maxKeys: options.maxKeys, tolerance: options.tolerance)
        var keys: [MAKey] = []
        for (n, i) in keyIdx.enumerated() {
            let s = dense[i]
            var pose: [MAJoint: SIMD3<Float>] = [:]
            for (j, v) in s.pose {
                var c = simd_clamp(v, SIMD3(repeating: -6.5), SIMD3(repeating: 6.5))
                c.x = min(j.xRange.upperBound, max(j.xRange.lowerBound, c.x))
                pose[j] = c
            }
            let t = max(0.04, times[i] + 0.06)
            keys.append(MAKey(t: (t * 1000).rounded() / 1000, ease: i == impact ? .snap : (n == 0 ? .inOut : .out), pose: pose,
                              body: simd_clamp(s.body, SIMD3(repeating: -4.5), SIMD3(repeating: 4.5)),
                              rot: simd_clamp(s.rot, SIMD3(repeating: -24), SIMD3(repeating: 24))))
        }
        for i in 1..<keys.count where keys[i].t <= keys[i - 1].t { keys[i].t = keys[i - 1].t + 0.01 }
        let impactKey = keyIdx.firstIndex(of: impact) ?? 0
        let isStrike = options.category == .strike || options.category == .finisher
        let move = MAMove(id: "anim\(Int(Date().timeIntervalSince1970) % 1_000_000)", name: options.name, category: options.category,
                          impact: isStrike ? keys[impactKey].t : 0, blendOut: 0.2, loop: options.category == .idle,
                          hitReact: isStrike ? .head : nil, keys: keys)
        return MoveFromClip(move: move, dense: dense, times: times, impactFrame: impact)
    }

    struct MoveFromClip {
        var move: MAMove
        var dense: [MoveEvaluator.Sample]
        var times: [Double]
        var impactFrame: Int
    }

    static let sampleKey = SceneQuery.overlayPrefix + "toMove"

    /// 采样结果里是否有任何关节在动。
    static func moves(_ s: [MoveEvaluator.Sample]) -> Bool {
        guard let first = s.first else { return false }
        for x in s.dropFirst() {
            for (j, v) in x.pose where simd_length(v - (first.pose[j] ?? v)) > 1e-3 { return true }
            if simd_length(x.body - first.body) > 1e-3 { return true }
        }
        return false
    }

    /// 用人偶正向运动学找末端（拳 / 脚）相对身体最快的帧。
    static func fastestEffectorFrame(_ s: [MoveEvaluator.Sample], times: [Double]) -> Int {
        guard s.count > 2 else { return 0 }
        let m = Mannequin(showHandles: false)
        func ends(_ x: MoveEvaluator.Sample) -> [SIMD3<Float>] {
            m.apply(MoveEvaluator.Sample(pose: x.pose, body: .zero, rot: .zero))
            let feet = [m.joints[.kneeL], m.joints[.kneeR]].compactMap { $0?.simdConvertPosition([0, -0.44, 0], to: m.root) }
            return [m.fistL.simdConvertPosition(.zero, to: m.root), m.fistR.simdConvertPosition(.zero, to: m.root)] + feet
        }
        var prev = ends(s[0])
        var best = (speed: Float(0), index: s.count / 2)
        for i in 1..<s.count {
            let cur = ends(s[i])
            let dt = Float(max(1e-3, times[i] - times[i - 1]))
            for k in cur.indices {
                let v = simd_distance(cur[k], prev[k]) / dt
                if v > best.speed { best = (v, i) }
            }
            prev = cur
        }
        return min(max(1, best.index), s.count - 1)
    }
}
