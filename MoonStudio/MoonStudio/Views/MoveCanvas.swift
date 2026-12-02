import SwiftUI
import SceneKit
import UIKit
import simd

/// 招式编辑视口：人偶 + 靶子 + 地面。
/// - 点关节球选中关节；单指拖动旋转关节（可锁定关节自身的 X/Y/Z 轴）
/// - 「身体位移 / 旋转」工具：单指拖动移动或转动整个身体
/// - 双指平移 / 缩放视角；没有选中关节时单指旋转视角
struct MoveCanvas: UIViewRepresentable {
    let model: MoveEditorModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        view.backgroundColor = UIColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1)
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.inertiaEnabled = true
        view.rendersContinuously = true
        let c = context.coordinator
        view.scene = c.scene
        view.pointOfView = c.cameraNode
        view.delegate = c
        c.view = view

        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tapped(_:)))
        view.addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = c
        view.addGestureRecognizer(pan)
        c.posePan = pan
        c.linkCameraGestures()
        c.updatePreview()
        c.refresh()
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.linkCameraGestures()
        context.coordinator.updatePreview()
        context.coordinator.refresh()
    }

    @MainActor
    final class Coordinator: NSObject, SCNSceneRendererDelegate, UIGestureRecognizerDelegate {
        let model: MoveEditorModel
        let scene = SCNScene()
        let mannequin = Mannequin()
        let dummy = TargetDummy()
        private(set) var actor: ModelActor?
        private var actorURL: URL?
        let cameraNode = SCNNode()
        weak var view: SCNView?
        weak var posePan: UIPanGestureRecognizer?
        private var linked = Set<ObjectIdentifier>()
        private var lastTime: TimeInterval?
        private var dragStart: (local: simd_quatf, world: simd_quatf, parent: simd_quatf, body: SIMD3<Float>, rot: SIMD3<Float>)?

        init(model: MoveEditorModel) {
            self.model = model
            super.init()
            scene.rootNode.addChildNode(mannequin.root)
            scene.rootNode.addChildNode(dummy.mannequin.root)
            scene.lightingEnvironment.contents = SceneCanvas.studioEnvironment
            scene.lightingEnvironment.intensity = 1.2

            let key = SCNNode()
            key.light = SCNLight()
            key.light?.type = .directional
            key.light?.intensity = 900
            key.light?.castsShadow = true
            key.simdEulerAngles = SIMD3(-0.9, 0.5, 0)
            scene.rootNode.addChildNode(key)

            let floor = SCNFloor()
            floor.reflectivity = 0.05
            let fm = SCNMaterial()
            fm.diffuse.contents = UIColor(red: 0.12, green: 0.13, blue: 0.17, alpha: 1)
            fm.lightingModel = .physicallyBased
            fm.roughness.contents = 0.9
            floor.firstMaterial = fm
            scene.rootNode.addChildNode(SCNNode(geometry: floor))

            let camera = SCNCamera()
            camera.fieldOfView = 40
            camera.zNear = 0.05
            cameraNode.camera = camera
            cameraNode.simdPosition = SIMD3(3.2, 1.6, 2.4)
            cameraNode.simdLook(at: SIMD3(0, 1.05, 0.5))
            scene.rootNode.addChildNode(cameraNode)

            model.onImpact = { [weak self] react, heavy in
                guard let self else { return }
                self.dummy.react(react, heavy: heavy, at: model.playhead)
            }
        }

        // MARK: 渲染循环

        nonisolated func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
            Task { @MainActor [weak self] in self?.frame(time) }
        }

        private func frame(_ time: TimeInterval) {
            let dt = lastTime.map { min(0.05, max(0, time - $0)) } ?? 0
            lastTime = time
            if model.isPlaying {
                model.tick(dt)
                refresh()
            } else if model.shakeAmount > 0 {
                model.tick(dt)
            }
        }

        // MARK: 模型预览

        /// 加载 / 切换 / 移除预览模型，并按显示模式摆放。
        func updatePreview() {
            let want = model.previewModel
            if want?.url != actorURL {
                actorURL = want?.url
                actor?.anchor.removeFromParentNode()
                actor = nil
                model.previewMapped = 0
                if let want {
                    model.previewLoading = true
                    Task { @MainActor in
                        do {
                            let a = try await ModelActor.load(url: want.url, name: want.name)
                            guard self.actorURL == want.url else { return }
                            self.actor = a
                            self.scene.rootNode.addChildNode(a.anchor)
                            self.model.previewMapped = a.mappedJoints.count
                            self.model.previewLoading = false
                            self.applyPreviewMode()
                            self.refresh()
                        } catch {
                            guard self.actorURL == want.url else { return }
                            self.model.previewLoading = false
                            self.model.previewError = error.localizedDescription
                            self.model.previewModel = nil
                            self.model.previewMode = .mannequin
                            self.actorURL = nil
                            self.applyPreviewMode()
                        }
                    }
                }
            }
            applyPreviewMode()
        }

        private func applyPreviewMode() {
            let mode = actor == nil ? .mannequin : model.previewMode
            actor?.anchor.isHidden = mode == .mannequin
            switch mode {
            case .mannequin: mannequin.setBodyOpacity(1)
            case .overlay: mannequin.setBodyOpacity(0.22)
            case .side: mannequin.setBodyOpacity(1)
            case .model: mannequin.setBodyOpacity(0)
            }
            // 并排：模型站在人偶右侧（人偶的右 = -X），靶子仍在正前方
            actor?.offset = mode == .side ? SIMD3(-1.25, 0, 0) : .zero
        }

        func refresh() {
            let sample = model.currentSample()
            mannequin.apply(sample)
            actor?.follow(mannequin)
            mannequin.highlight(model.selectedJoint)
            dummy.mannequin.root.isHidden = !model.showDummy
            if model.isPlaying {
                dummy.update(model.playhead)
            } else if model.playhead < max(0.001, model.move.impact) || model.move.impact <= 0 {
                dummy.reset()
            }
            // 震屏
            let s = model.shakeAmount
            mannequin.root.simdPosition = s > 0 ? SIMD3(Float.random(in: -s...s), 0, Float.random(in: -s...s)) * 0.6 : .zero
        }

        // MARK: 手势

        func linkCameraGestures() {
            guard let view, let pan = posePan else { return }
            for r in view.gestureRecognizers ?? [] where r !== pan && r is UIPanGestureRecognizer {
                if linked.insert(ObjectIdentifier(r)).inserted { r.require(toFail: pan) }
            }
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === posePan else { return true }
            guard !model.isPlaying, model.selectedKey != nil else { return false }
            return model.tool != .joint || model.selectedJoint != nil
        }

        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard let view else { return }
            let hits = view.hitTest(g.location(in: view), options: [.searchMode: SCNHitTestSearchMode.all.rawValue])
            var joint = hits.lazy.compactMap { Mannequin.joint(fromHandle: $0.node) }.first
            // 点在模型身上：选离点击位置最近的关节
            if joint == nil, let actor, !actor.anchor.isHidden, let hit = hits.first(where: { actor.contains($0.node) }) {
                let world = hit.simdWorldCoordinates
                if let j = actor.nearestJoint(to: world) {
                    joint = j
                }
            }
            model.selectedJoint = joint
            if joint != nil { model.tool = .joint }
            model.revision += 1
            refresh()
        }

        @objc func panned(_ g: UIPanGestureRecognizer) {
            guard let view, let k = model.selectedKey else { return }
            switch g.state {
            case .began:
                let parentWorld = model.selectedJoint.flatMap { mannequin.joints[$0]?.parent?.simdWorldOrientation } ?? simd_quatf(angle: 0, axis: [0, 1, 0])
                let node = model.selectedJoint.flatMap { mannequin.joints[$0] }
                dragStart = (node?.simdOrientation ?? simd_quatf(angle: 0, axis: [0, 1, 0]),
                             node?.simdWorldOrientation ?? simd_quatf(angle: 0, axis: [0, 1, 0]),
                             parentWorld, model.effectiveBody(key: k), model.effectiveRot(key: k))
            case .changed:
                guard let start = dragStart else { return }
                let t = g.translation(in: view)
                let drag = SIMD2<Float>(Float(t.x), Float(t.y))
                let right = cameraRight()
                switch model.tool {
                case .joint:
                    guard let j = model.selectedJoint, let node = mannequin.joints[j] else { return }
                    // 锁轴时绕关节自身的轴转（X 俯仰 / Y 偏航 / Z 翻滚）
                    let axisWorld = model.axis.vector.map { start.world.act($0) }
                    let q = Manipulator.rotation(drag: drag, axis: axisWorld, cameraRight: right, radiansPerPoint: 0.012)
                    node.simdOrientation = start.parent.inverse * (q * start.world)
                    model.setJoint(j, node.simdEulerAngles, coalesce: "drag\(k)\(j.rawValue)")
                case .bodyMove:
                    // 屏幕上 100pt ≈ 0.5 m；锁轴时只沿该轴
                    var d = SIMD3<Float>(0, 0, 0)
                    let scale: Float = 0.005
                    if let axis = model.axis.vector {
                        d = axis * (axis.y != 0 ? -drag.y : drag.x) * scale
                    } else {
                        let flatRight = simd_normalize(SIMD3(right.x, 0, right.z) + SIMD3(0.0001, 0, 0))
                        let forward = SIMD3<Float>(-flatRight.z, 0, flatRight.x)
                        d = flatRight * drag.x * scale + forward * drag.y * scale
                    }
                    model.setBody(start.body + d, coalesce: "dragBody\(k)")
                case .bodyTurn:
                    let a = drag.x * 0.012
                    var r = start.rot
                    switch model.axis {
                    case .x: r.x += a
                    case .z: r.z += a
                    default: r.y += a
                    }
                    model.setRot(r, coalesce: "dragRot\(k)")
                }
                refresh()
            default:
                dragStart = nil
            }
        }

        private func cameraRight() -> SIMD3<Float> {
            guard let pov = view?.pointOfView else { return [1, 0, 0] }
            let m = pov.presentation.simdWorldTransform
            return SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z)
        }
    }
}
