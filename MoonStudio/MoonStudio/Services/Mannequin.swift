import SceneKit
import UIKit
import simd

/// 与 Moon Action FighterModel.buildSkeleton 完全相同的骨架（bulk = 1），用胶囊体做外形。
/// root → body（悬浮 0.28 m）→ hips（0.95 m）→ 10 个关节。面朝 +Z，左侧 +X。
@MainActor
final class Mannequin {
    static let hover: Float = 0.28
    static let jointPrefix = "__mannequin_joint_"

    let root = SCNNode()
    let body = SCNNode()
    let hips = SCNNode()
    private(set) var joints: [MAJoint: SCNNode] = [:]
    let fistL = SCNNode()
    let fistR = SCNNode()
    private var handles: [MAJoint: SCNNode] = [:]
    private let skin: SCNMaterial
    private let accent: SCNMaterial

    init(color: UIColor = UIColor(red: 0.78, green: 0.80, blue: 0.86, alpha: 1), accent accentColor: UIColor = .systemOrange,
         showHandles: Bool = true) {
        skin = Mannequin.material(color)
        accent = Mannequin.material(accentColor)
        build(showHandles: showHandles)
    }

    private static func material(_ color: UIColor) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = color
        m.roughness.contents = 0.55
        m.metalness.contents = 0.05
        return m
    }

    private func joint(_ j: MAJoint?, _ node: SCNNode = SCNNode(), parent: SCNNode, at p: SIMD3<Float>) -> SCNNode {
        node.simdPosition = p
        parent.addChildNode(node)
        if let j {
            node.name = j.rawValue
            joints[j] = node
        }
        return node
    }

    /// 从 parent 原点沿 offset 方向的一段胶囊。
    private func limb(_ parent: SCNNode, to offset: SIMD3<Float>, radius: Float, material: SCNMaterial? = nil) {
        let length = simd_length(offset)
        guard length > 1e-4 else { return }
        let capsule = SCNCapsule(capRadius: CGFloat(radius), height: CGFloat(length + radius * 2))
        capsule.firstMaterial = material ?? skin
        let n = SCNNode(geometry: capsule)
        n.simdPosition = offset / 2
        n.simdOrientation = simd_quatf(from: [0, 1, 0], to: offset / length)
        parent.addChildNode(n)
    }

    private func build(showHandles: Bool) {
        root.addChildNode(body)
        body.simdPosition = SIMD3(0, Mannequin.hover, 0)
        _ = joint(nil, hips, parent: body, at: SIMD3(0, 0.95, 0))
        let spine = joint(.spine, parent: hips, at: SIMD3(0, 0.07, 0))
        let head = joint(.head, parent: spine, at: SIMD3(0, 0.74, 0.01))
        let shL = joint(.shoulderL, parent: spine, at: SIMD3(0.27, 0.47, 0))
        let elL = joint(.elbowL, parent: shL, at: SIMD3(0, -0.3, 0))
        _ = joint(nil, fistL, parent: elL, at: SIMD3(0, -0.32, 0.01))
        let shR = joint(.shoulderR, parent: spine, at: SIMD3(-0.27, 0.47, 0))
        let elR = joint(.elbowR, parent: shR, at: SIMD3(0, -0.3, 0))
        _ = joint(nil, fistR, parent: elR, at: SIMD3(0, -0.32, 0.01))
        let hpL = joint(.hipL, parent: hips, at: SIMD3(0.1, -0.05, 0))
        let knL = joint(.kneeL, parent: hpL, at: SIMD3(0, -0.44, 0))
        let hpR = joint(.hipR, parent: hips, at: SIMD3(-0.1, -0.05, 0))
        let knR = joint(.kneeR, parent: hpR, at: SIMD3(0, -0.44, 0))

        // 躯干、骨盆、颈
        let torso = SCNBox(width: 0.44, height: 0.5, length: 0.24, chamferRadius: 0.1)
        torso.firstMaterial = skin
        let torsoNode = SCNNode(geometry: torso)
        torsoNode.simdPosition = SIMD3(0, 0.36, 0)
        spine.addChildNode(torsoNode)
        let pelvis = SCNBox(width: 0.34, height: 0.2, length: 0.2, chamferRadius: 0.08)
        pelvis.firstMaterial = skin
        let pelvisNode = SCNNode(geometry: pelvis)
        pelvisNode.simdPosition = SIMD3(0, -0.02, 0)
        hips.addChildNode(pelvisNode)
        limb(spine, to: SIMD3(0, 0.74, 0.01), radius: 0.05)

        // 头（带朝向标记：鼻尖朝 +Z）
        let skull = SCNSphere(radius: 0.13)
        skull.firstMaterial = skin
        let skullNode = SCNNode(geometry: skull)
        skullNode.simdPosition = SIMD3(0, 0.12, 0)
        head.addChildNode(skullNode)
        let visor = SCNBox(width: 0.16, height: 0.05, length: 0.04, chamferRadius: 0.02)
        visor.firstMaterial = accent
        let visorNode = SCNNode(geometry: visor)
        visorNode.simdPosition = SIMD3(0, 0.14, 0.12)
        head.addChildNode(visorNode)

        // 四肢
        limb(shL, to: SIMD3(0, -0.3, 0), radius: 0.055)
        limb(elL, to: SIMD3(0, -0.28, 0.01), radius: 0.045)
        limb(shR, to: SIMD3(0, -0.3, 0), radius: 0.055)
        limb(elR, to: SIMD3(0, -0.28, 0.01), radius: 0.045)
        limb(hpL, to: SIMD3(0, -0.44, 0), radius: 0.075)
        limb(knL, to: SIMD3(0, -0.44, 0), radius: 0.06)
        limb(hpR, to: SIMD3(0, -0.44, 0), radius: 0.075)
        limb(knR, to: SIMD3(0, -0.44, 0), radius: 0.06)
        for fist in [fistL, fistR] {
            let g = SCNSphere(radius: 0.065)
            g.firstMaterial = accent
            fist.addChildNode(SCNNode(geometry: g))
        }
        for knee in [knL, knR] {
            let foot = SCNBox(width: 0.1, height: 0.07, length: 0.22, chamferRadius: 0.03)
            foot.firstMaterial = skin
            let f = SCNNode(geometry: foot)
            f.simdPosition = SIMD3(0, -0.47, 0.05)
            knee.addChildNode(f)
        }

        // 可点选的关节球（不受深度遮挡）
        if showHandles {
            for (j, node) in joints {
                let s = SCNSphere(radius: 0.045)
                let m = SCNMaterial()
                m.lightingModel = .constant
                m.diffuse.contents = UIColor.systemCyan.withAlphaComponent(0.9)
                m.readsFromDepthBuffer = false
                s.firstMaterial = m
                let h = SCNNode(geometry: s)
                h.name = Mannequin.jointPrefix + j.rawValue
                h.renderingOrder = 5_000
                node.addChildNode(h)
                handles[j] = h
            }
        }
    }

    func highlight(_ joint: MAJoint?) {
        for (j, h) in handles {
            let selected = j == joint
            h.geometry?.firstMaterial?.diffuse.contents = selected ? UIColor.systemOrange : UIColor.systemCyan.withAlphaComponent(0.9)
            h.simdScale = SIMD3(repeating: selected ? 1.5 : 1)
        }
    }

    static func joint(fromHandle node: SCNNode) -> MAJoint? {
        var n: SCNNode? = node
        while let cur = n {
            if let name = cur.name, name.hasPrefix(jointPrefix) { return MAJoint(rawValue: String(name.dropFirst(jointPrefix.count))) }
            n = cur.parent
        }
        return nil
    }

    /// 与 Moon Action Animator.write() 相同。
    func apply(_ s: MoveEvaluator.Sample) {
        for (j, n) in joints { if let v = s.pose[j] { n.simdEulerAngles = v } }
        body.simdPosition = SIMD3(0, Mannequin.hover, 0) + s.body
        body.simdEulerAngles = s.rot
    }

    func apply(pose: [MAJoint: SIMD3<Float>], body offset: SIMD3<Float> = .zero, rot: SIMD3<Float> = .zero) {
        apply(MoveEvaluator.Sample(pose: pose, body: offset, rot: rot))
    }

    /// 身体外观：1 = 正常，0.25 = 半透明（叠加模型时），0 = 隐藏身体只留关节球（只看模型）。
    func setBodyOpacity(_ a: CGFloat) {
        root.enumerateHierarchy { n, _ in
            guard n.geometry != nil, !(n.name?.hasPrefix(Mannequin.jointPrefix) ?? false) else { return }
            n.opacity = a
            n.isHidden = a <= 0.001
            n.geometry?.materials.forEach { $0.writesToDepthBuffer = a >= 0.999 }
        }
    }

    var fistWorldL: SIMD3<Float> { fistL.presentation.simdWorldPosition }
    var fistWorldR: SIMD3<Float> { fistR.presentation.simdWorldPosition }
}

/// 预览用的靶子：在命中帧按受击反应做一个简短动作。
@MainActor
final class TargetDummy {
    let mannequin = Mannequin(color: UIColor(red: 0.55, green: 0.32, blue: 0.36, alpha: 1), accent: .systemRed, showHandles: false)
    private let stance = MoveEvaluator.defaultStance
    private var reaction: MoveEvaluator?
    private var reactionStart = 0.0

    init(distance: Float = 1.25) {
        mannequin.root.simdPosition = SIMD3(0, 0, distance)
        mannequin.root.simdEulerAngles = SIMD3(0, .pi, 0)
        mannequin.apply(pose: stance)
    }

    func react(_ kind: MAHitReact, heavy: Bool, at time: Double) {
        reaction = MoveEvaluator(TargetDummy.reaction(kind, heavy: heavy), stance: stance, juice: false)
        reactionStart = time
    }

    func reset() {
        reaction = nil
        mannequin.apply(pose: stance)
    }

    func update(_ time: Double) {
        guard let reaction else { return }
        let t = time - reactionStart
        guard t >= 0 else { mannequin.apply(pose: stance); return }
        mannequin.apply(reaction.sample(at: t))
    }

    /// 受击动作（参考 Moon Action 的受击反应）。z 为身体后退（靶子朝向 -Z，后退 = 局部 -z）。
    static func reaction(_ kind: MAHitReact, heavy: Bool) -> MAMove {
        let k: Float = heavy ? 1.4 : 1
        var keys: [MAKey]
        switch kind {
        case .head:
            keys = [MAKey(t: 0.06, ease: .snap, pose: [.spine: [-0.35 * k, 0, 0], .head: [-0.5 * k, 0, 0]], body: [0, 0, -0.12 * k]),
                    MAKey(t: 0.3, pose: [.spine: [-0.1, 0, 0]], body: [0, 0, -0.15 * k])]
        case .gut:
            keys = [MAKey(t: 0.06, ease: .snap, pose: [.spine: [0.7 * k, 0, 0], .head: [0.3, 0, 0], .kneeL: [1.0, 0, 0], .kneeR: [1.0, 0, 0]],
                          body: [0, -0.1, -0.15 * k]),
                    MAKey(t: 0.34, pose: [.spine: [0.4, 0, 0]], body: [0, -0.05, -0.18 * k])]
        case .spin:
            keys = [MAKey(t: 0.08, ease: .snap, pose: [.spine: [0, 0.6, 0.2]], body: [0, 0, -0.14 * k], rot: [0, 1.4 * k, 0]),
                    MAKey(t: 0.34, body: [0, 0, -0.18 * k], rot: [0, 2 * .pi, 0])]
        case .trip:
            keys = [MAKey(t: 0.1, ease: .snap, pose: [.hipL: [-1.2, 0, 0], .hipR: [-1.0, 0, 0]], body: [0, 0.1, -0.1], rot: [-1.2, 0, 0]),
                    MAKey(t: 0.4, body: [0, -0.9, -0.2], rot: [-1.5, 0, 0]),
                    MAKey(t: 0.8, body: [0, -0.9, -0.2], rot: [-1.5, 0, 0])]
        case .slam:
            keys = [MAKey(t: 0.08, ease: .snap, pose: [.spine: [0.9, 0, 0], .kneeL: [1.6, 0, 0], .kneeR: [1.6, 0, 0]], body: [0, -0.5, 0]),
                    MAKey(t: 0.5, pose: [.spine: [0.6, 0, 0]], body: [0, -0.45, -0.05])]
        case .launch, .blast:
            keys = [MAKey(t: 0.1, ease: .snap, pose: [.spine: [-0.6, 0, 0], .shoulderL: [0.4, 0, 1.2], .shoulderR: [0.4, 0, -1.2]],
                          body: [0, 0.6 * k, -0.4 * k], rot: [-0.8, 0, 0]),
                    MAKey(t: 0.45, body: [0, 0.9 * k, -0.9 * k], rot: [-2.0, 0, 0]),
                    MAKey(t: 0.75, body: [0, 0, -1.1 * k], rot: [-2 * .pi, 0, 0])]
        }
        return MAMove(id: "react", name: kind.title, category: .other, blendOut: 0.3, hitReact: nil, keys: keys)
    }
}
