import SceneKit
import UIKit
import simd

/// 选中物体的显示：世界坐标包围框 + 中心处的坐标轴（锁定的轴高亮）。
enum SelectionOverlay {
    static let name = SceneQuery.overlayPrefix + "selection"

    static func show(_ nodes: [SCNNode], axis: AxisLock?, in scene: SCNScene) {
        hide(in: scene)
        guard !nodes.isEmpty else { return }
        let sceneRadius = max(SceneQuery.worldBounds(scene)?.radius ?? 1, 0.01)
        let container = SCNNode()
        container.name = name
        scene.rootNode.addChildNode(container)

        for node in nodes {
            if let b = SceneQuery.worldBounds(subtree: node) {
                container.addChildNode(box(b, color: .systemOrange))
            }
            if let axis {
                container.addChildNode(axes(at: node.simdWorldPosition, length: sceneRadius * 0.35, highlight: axis))
            }
        }
    }

    static func hide(in scene: SCNScene) {
        scene.rootNode.childNodes.filter { $0.name == name }.forEach { $0.removeFromParentNode() }
    }

    private static func material(_ color: UIColor) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = color
        m.readsFromDepthBuffer = false
        m.writesToDepthBuffer = false
        return m
    }

    private static func box(_ b: SceneQuery.Bounds, color: UIColor) -> SCNNode {
        let lo = b.min, hi = b.max
        let corners: [SIMD3<Float>] = (0..<8).map { i in
            SIMD3<Float>(i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z)
        }
        let edges: [Int32] = [0, 1, 2, 3, 4, 5, 6, 7, 0, 2, 1, 3, 4, 6, 5, 7, 0, 4, 1, 5, 2, 6, 3, 7]
        let source = SCNGeometrySource(vertices: corners.map { SCNVector3($0.x, $0.y, $0.z) })
        let element = SCNGeometryElement(indices: edges, primitiveType: .line)
        let geometry = SCNGeometry(sources: [source], elements: [element])
        geometry.firstMaterial = material(color)
        let node = SCNNode(geometry: geometry)
        node.name = name + "_box"
        node.renderingOrder = 10_001
        return node
    }

    private static func axes(at origin: SIMD3<Float>, length: Float, highlight: AxisLock) -> SCNNode {
        let group = SCNNode()
        group.name = name + "_axes"
        group.simdPosition = origin
        let specs: [(AxisLock, SIMD3<Float>, UIColor)] = [
            (.x, [1, 0, 0], .systemRed), (.y, [0, 1, 0], .systemGreen), (.z, [0, 0, 1], .systemBlue),
        ]
        for (axis, dir, color) in specs {
            let active = highlight == .free || highlight == axis
            let radius = CGFloat(length) * (active ? 0.022 : 0.01)
            let shaft = SCNCylinder(radius: radius, height: CGFloat(length))
            shaft.firstMaterial = material(active ? color : color.withAlphaComponent(0.3))
            let shaftNode = SCNNode(geometry: shaft)
            shaftNode.simdPosition = dir * (length / 2)
            shaftNode.simdOrientation = simd_quatf(from: [0, 1, 0], to: dir)
            shaftNode.renderingOrder = 10_002
            group.addChildNode(shaftNode)

            let cone = SCNCone(topRadius: 0, bottomRadius: radius * 3, height: CGFloat(length) * 0.18)
            cone.firstMaterial = shaft.firstMaterial
            let coneNode = SCNNode(geometry: cone)
            coneNode.simdPosition = dir * length
            coneNode.simdOrientation = simd_quatf(from: [0, 1, 0], to: dir)
            coneNode.renderingOrder = 10_002
            group.addChildNode(coneNode)
        }
        return group
    }
}
