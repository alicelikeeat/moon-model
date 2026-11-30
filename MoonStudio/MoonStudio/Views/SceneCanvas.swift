import SwiftUI
import SceneKit
import UIKit

/// SceneKit 视口：轨道相机、点选节点、PBR 环境光。
struct SceneCanvas: UIViewRepresentable {
    let scene: SCNScene
    var showsStatistics = false
    var onSelect: (SCNNode?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSelect: onSelect) }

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

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.onSelect = onSelect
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

    final class Coordinator: NSObject {
        var onSelect: (SCNNode?) -> Void
        init(onSelect: @escaping (SCNNode?) -> Void) { self.onSelect = onSelect }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            let point = gesture.location(in: view)
            let hits = view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue, .ignoreHiddenNodes: true])
            let node = hits.first { !SceneQuery.isOverlay($0.node) }?.node
            onSelect(node)
        }
    }
}
