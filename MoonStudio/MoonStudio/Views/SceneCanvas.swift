import SwiftUI
import SceneKit
import UIKit
import simd

/// SceneKit 视口：
/// - 「视角」工具：单指旋转视角，双指平移 / 缩放（SceneKit 默认相机控制）
/// - 「移动 / 旋转 / 缩放」工具：单指拖动直接变换选中物体，双指仍然控制视角
/// - 点按选择（多选模式下点按切换）
struct SceneCanvas: UIViewRepresentable {
    let scene: SCNScene
    let doc: SceneDocument
    var showsStatistics = false

    func makeCoordinator() -> Coordinator { Coordinator(doc: doc) }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        view.backgroundColor = .clear
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.antialiasingMode = .multisampling4X
        view.rendersContinuously = true
        view.isPlaying = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.inertiaEnabled = true
        view.showsStatistics = showsStatistics
        configure(scene)
        view.scene = scene

        let coordinator = context.coordinator
        coordinator.view = view
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        view.addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = coordinator
        view.addGestureRecognizer(pan)
        coordinator.manipulatePan = pan
        coordinator.linkCameraGestures()
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.doc = doc
        context.coordinator.linkCameraGestures()
        view.showsStatistics = showsStatistics
        if view.scene !== scene {
            configure(scene)
            view.scene = scene
        }
    }

    /// 没有环境贴图的模型（大多数 glTF）补一张柔和的天空渐变，让金属材质有反射。
    private func configure(_ scene: SCNScene) {
        if scene.lightingEnvironment.contents == nil {
            scene.lightingEnvironment.contents = Self.studioEnvironment
            scene.lightingEnvironment.intensity = 1.4
        }
    }

    static let studioEnvironment: UIImage = {
        let size = CGSize(width: 512, height: 256)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let colors = [UIColor(white: 1.0, alpha: 1).cgColor,
                          UIColor(red: 0.78, green: 0.82, blue: 0.92, alpha: 1).cgColor,
                          UIColor(white: 0.25, alpha: 1).cgColor,
                          UIColor(white: 0.08, alpha: 1).cgColor] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.4, 0.55, 1])!
            ctx.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
    }()

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var doc: SceneDocument
        weak var view: SCNView?
        weak var manipulatePan: UIPanGestureRecognizer?

        private var targets: [SCNNode] = []
        private var startLocal: [simd_float4x4] = []
        private var startWorldPos: [SIMD3<Float>] = []
        private var startWorldRot: [simd_quatf] = []
        private var startScale: [SIMD3<Float>] = []
        private var moveUnit: Float = 0.1

        init(doc: SceneDocument) { self.doc = doc }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            let point = gesture.location(in: view)
            let hits = view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue, .ignoreHiddenNodes: true])
            let node = hits.first { !SceneQuery.isOverlay($0.node) }?.node
            doc.select(node)
        }

        private var linked = Set<ObjectIdentifier>()

        /// 相机自带的拖动手势要等「变换拖动」失败（视角工具 / 没有选中物体）才生效。
        /// SceneKit 可能延迟安装相机手势，所以每次更新都检查一遍。
        func linkCameraGestures() {
            guard let view, let pan = manipulatePan else { return }
            for recognizer in view.gestureRecognizers ?? [] where recognizer !== pan && recognizer is UIPanGestureRecognizer {
                if linked.insert(ObjectIdentifier(recognizer)).inserted { recognizer.require(toFail: pan) }
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === manipulatePan else { return true }
            return doc.tool != .view && !doc.selection.isEmpty
        }

        @objc func panned(_ gesture: UIPanGestureRecognizer) {
            guard let view else { return }
            switch gesture.state {
            case .began:
                targets = doc.selection.filter { $0.parent != nil }
                startLocal = targets.map(\.simdTransform)
                startWorldPos = targets.map(\.simdWorldPosition)
                startWorldRot = targets.map(\.simdWorldOrientation)
                startScale = targets.map(\.simdScale)
                moveUnit = max(SceneQuery.worldBounds(doc.scene ?? SCNScene())?.radius ?? 1, 0.01) * 0.2
                linkCameraGestures()
            case .changed:
                let t = gesture.translation(in: view)
                apply(drag: SIMD2<Float>(Float(t.x), Float(t.y)), in: view)
                doc.refreshSelectionOverlay()
            case .ended, .cancelled, .failed:
                if !targets.isEmpty {
                    doc.commitTransforms(targets, from: startLocal, name: doc.tool.title)
                    doc.refreshSelectionOverlay()
                }
                targets = []
            default:
                break
            }
        }

        private func apply(drag: SIMD2<Float>, in view: SCNView) {
            guard let anchor = startWorldPos.last else { return }
            switch doc.tool {
            case .view:
                return
            case .move:
                let delta = worldMove(drag: drag, anchor: anchor, in: view)
                for (i, node) in targets.enumerated() { node.simdWorldPosition = startWorldPos[i] + delta }
            case .rotate:
                let right = cameraRight(in: view)
                let q = Manipulator.rotation(drag: drag, axis: doc.axis.vector, cameraRight: right)
                for (i, node) in targets.enumerated() { node.simdWorldOrientation = q * startWorldRot[i] }
            case .scale:
                let f = Manipulator.scaleFactor(drag: drag)
                for (i, node) in targets.enumerated() {
                    node.simdScale = Manipulator.applyScale(startScale[i], factor: f, axisIndex: doc.axis.index)
                }
            }
        }

        /// 手指位移 → 世界位移。自由模式在与屏幕平行的平面内移动；锁轴时只沿该轴。
        private func worldMove(drag: SIMD2<Float>, anchor: SIMD3<Float>, in view: SCNView) -> SIMD3<Float> {
            let s0 = view.projectPoint(SCNVector3(anchor.x, anchor.y, anchor.z))
            if let axis = doc.axis.vector {
                let unit = moveUnit
                let end = anchor + axis * unit
                let s1 = view.projectPoint(SCNVector3(end.x, end.y, end.z))
                let axisScreen = SIMD2<Float>(Float(s1.x - s0.x), Float(s1.y - s0.y))
                return Manipulator.axisMove(drag: drag, axisScreen: axisScreen, axis: axis, unit: unit)
            }
            let target = view.unprojectPoint(SCNVector3(s0.x + CGFloat(drag.x), s0.y + CGFloat(drag.y), s0.z))
            return SIMD3<Float>(Float(target.x), Float(target.y), Float(target.z)) - anchor
        }

        private func cameraRight(in view: SCNView) -> SIMD3<Float> {
            guard let pov = view.pointOfView else { return [1, 0, 0] }
            let m = pov.presentation.simdWorldTransform
            return SIMD3<Float>(m.columns.0.x, m.columns.0.y, m.columns.0.z)
        }
    }
}
