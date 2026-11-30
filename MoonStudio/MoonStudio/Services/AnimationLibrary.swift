import SceneKit
import UIKit
import simd

/// 一个可播放的动画片段，可能由多个节点上的同名播放器组成。
struct AnimationClip: Identifiable {
    struct Entry {
        let node: SCNNode
        let key: String
        let player: SCNAnimationPlayer
    }

    let id: String
    let name: String
    let entries: [Entry]
    var players: [SCNAnimationPlayer] { entries.map(\.player) }

    var duration: TimeInterval {
        players.map { $0.animation.duration }.max() ?? 0
    }

    func play(speed: Double, loop: Bool) {
        for p in players {
            p.animation.repeatCount = loop ? .greatestFiniteMagnitude : 1
            p.animation.usesSceneTimeBase = false
            p.speed = CGFloat(speed)
            p.play()
        }
    }

    func stop() { players.forEach { $0.stop() } }

    func setPaused(_ paused: Bool) { players.forEach { $0.paused = paused } }

    func setSpeed(_ speed: Double) { players.forEach { $0.speed = CGFloat(speed) } }
}

enum AnimationLibrary {
    static func collect(_ scene: SCNScene) -> [AnimationClip] {
        var order: [String] = []
        var groups: [String: [AnimationClip.Entry]] = [:]
        scene.rootNode.enumerateHierarchy { node, _ in
            guard !SceneQuery.isOverlay(node) else { return }
            for key in node.animationKeys where !key.hasPrefix(SceneQuery.overlayPrefix) {
                guard let player = node.animationPlayer(forKey: key) else { continue }
                if groups[key] == nil { order.append(key) }
                groups[key, default: []].append(.init(node: node, key: key, player: player))
            }
        }
        // USD/SCN 导入时常把一段动画拆成「每个节点一个 key」，太多时合成一段。
        if order.count > 12 {
            let all = order.flatMap { groups[$0] ?? [] }
            return [AnimationClip(id: "__all__", name: "全部动画（\(order.count) 条轨道）", entries: all)]
        }
        return order.map { AnimationClip(id: $0, name: $0, entries: groups[$0] ?? []) }
    }

    static func stopAll(_ scene: SCNScene) {
        collect(scene).forEach { $0.stop() }
    }
}

/// 骨骼树（用于大纲列表）。
struct BoneTreeItem: Identifiable {
    let id: ObjectIdentifier
    let node: SCNNode
    var children: [BoneTreeItem]?

    var name: String { node.name ?? "未命名骨骼" }
}

enum SkeletonInspector {
    static func tree(_ bones: [SCNNode]) -> [BoneTreeItem] {
        let set = Set(bones.map(ObjectIdentifier.init))
        func build(_ node: SCNNode) -> BoneTreeItem {
            let kids = node.childNodes.filter { set.contains(ObjectIdentifier($0)) }.map(build)
            return BoneTreeItem(id: ObjectIdentifier(node), node: node, children: kids.isEmpty ? nil : kids)
        }
        let roots = bones.filter { bone in
            guard let parent = bone.parent else { return true }
            return !set.contains(ObjectIdentifier(parent))
        }
        return roots.map(build)
    }
}

/// 在骨骼上叠加可视化（关节球 + 骨段），随动画一起运动。
enum BoneOverlay {
    static let jointName = SceneQuery.overlayPrefix + "joint"
    static let linkName = SceneQuery.overlayPrefix + "link"

    static func show(bones: [SCNNode], in scene: SCNScene, selected: SCNNode?) {
        hide(in: scene)
        guard !bones.isEmpty else { return }
        let radius = max((SceneQuery.worldBounds(scene)?.radius ?? 1) / 90, 0.002)
        let set = Set(bones.map(ObjectIdentifier.init))

        for bone in bones {
            let s = SceneQuery.worldScale(bone)
            let r = CGFloat(radius / s)
            let isSelected = bone === selected

            let sphere = SCNSphere(radius: isSelected ? r * 1.8 : r)
            sphere.segmentCount = 12
            sphere.firstMaterial = overlayMaterial(isSelected ? .systemOrange : .systemCyan)
            let joint = SCNNode(geometry: sphere)
            joint.name = jointName
            joint.renderingOrder = 10_000
            bone.addChildNode(joint)

            guard let parent = bone.parent, set.contains(ObjectIdentifier(parent)) else { continue }
            let v = bone.simdPosition
            let length = simd_length(v)
            guard length > 1e-5 else { continue }
            let ps = SceneQuery.worldScale(parent)
            let cylinder = SCNCylinder(radius: CGFloat(radius * 0.35 / ps), height: CGFloat(length))
            cylinder.radialSegmentCount = 6
            cylinder.firstMaterial = overlayMaterial(UIColor.white.withAlphaComponent(0.75))
            let link = SCNNode(geometry: cylinder)
            link.name = linkName
            link.renderingOrder = 9_999
            link.simdPosition = v / 2
            link.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: simd_normalize(v))
            parent.addChildNode(link)
        }
    }

    static func hide(in scene: SCNScene) {
        var overlays: [SCNNode] = []
        scene.rootNode.enumerateHierarchy { node, _ in
            if node.name == jointName || node.name == linkName { overlays.append(node) }
        }
        overlays.forEach { $0.removeFromParentNode() }
    }

    private static func overlayMaterial(_ color: UIColor) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = color
        m.readsFromDepthBuffer = false
        m.writesToDepthBuffer = false
        return m
    }
}
