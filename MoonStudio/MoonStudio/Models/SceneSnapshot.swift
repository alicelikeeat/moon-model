import SceneKit
import simd

/// 轻量场景快照：记录节点层级、变换、几何、材质和贴图内容的引用（不复制数据），
/// 用来撤销 / 重做会替换这些对象的操作（AI 优化）。
@MainActor
final class SceneSnapshot {
    private struct NodeState {
        let node: SCNNode
        let parent: SCNNode
        let index: Int
        let transform: simd_float4x4
        let geometry: SCNGeometry?
        let isHidden: Bool
    }

    private struct MaterialState {
        let material: SCNMaterial
        let contents: [Any?]
        let intensities: [CGFloat]
    }

    private let scene: SCNScene
    private var nodes: [NodeState] = []
    private var geometryMaterials: [(SCNGeometry, [SCNMaterial])] = []
    private var materials: [MaterialState] = []

    init(_ scene: SCNScene) {
        self.scene = scene
        var seenGeometry = Set<ObjectIdentifier>()
        var seenMaterial = Set<ObjectIdentifier>()
        scene.rootNode.enumerateHierarchy { node, _ in
            guard node !== scene.rootNode, !SceneQuery.isOverlay(node), let parent = node.parent else { return }
            nodes.append(NodeState(node: node, parent: parent,
                                   index: parent.childNodes.firstIndex(of: node) ?? parent.childNodes.count,
                                   transform: node.simdTransform, geometry: node.geometry, isHidden: node.isHidden))
            guard let g = node.geometry, seenGeometry.insert(ObjectIdentifier(g)).inserted else { return }
            geometryMaterials.append((g, g.materials))
            for m in g.materials where seenMaterial.insert(ObjectIdentifier(m)).inserted {
                let props = SceneQuery.textureProperties(m)
                materials.append(MaterialState(material: m, contents: props.map(\.contents), intensities: props.map(\.intensity)))
            }
        }
    }

    func restore() {
        SceneQuery.removeOverlays(scene)
        // 先把快照里的节点全部摘下，再按原顺序挂回（处理被删除 / 新增的节点）
        let recorded = Set(nodes.map { ObjectIdentifier($0.node) })
        var extras: [SCNNode] = []
        scene.rootNode.enumerateHierarchy { node, _ in
            if node !== scene.rootNode, !SceneQuery.isOverlay(node), !recorded.contains(ObjectIdentifier(node)) {
                extras.append(node)
            }
        }
        extras.forEach { $0.removeFromParentNode() }
        for state in nodes { state.node.removeFromParentNode() }
        for state in nodes {
            state.parent.insertChildNode(state.node, at: min(state.index, state.parent.childNodes.count))
            state.node.simdTransform = state.transform
            state.node.geometry = state.geometry
            state.node.isHidden = state.isHidden
        }
        for (g, mats) in geometryMaterials { g.materials = mats }
        for state in materials {
            for (i, p) in SceneQuery.textureProperties(state.material).enumerated() {
                p.contents = state.contents[i]
                p.intensity = state.intensities[i]
            }
        }
    }
}
