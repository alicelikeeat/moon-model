import Foundation
import SceneKit
import SceneKit.ModelIO
import ModelIO
import Metal
import UIKit

enum SceneExporter {
    enum ExportError: LocalizedError {
        case writeFailed(String)
        var errorDescription: String? {
            if case .writeFailed(let f) = self { return "导出 \(f) 失败。" }
            return nil
        }
    }

    /// 写入 SceneKit 场景（.scn），去掉骨骼可视化等辅助节点。
    @MainActor
    static func write(_ scene: SCNScene, to url: URL) throws {
        SceneQuery.removeOverlays(scene)
        SceneOptimizer.normalizeTextureContents(scene)
        try? FileManager.default.removeItem(at: url)
        guard scene.write(to: url, options: nil, delegate: nil, progressHandler: nil) else {
            throw ExportError.writeFailed(url.pathExtension.uppercased())
        }
    }

    @MainActor
    static func export(_ scene: SCNScene, name: String, format: ExportFormat) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "Export", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeName = name.replacingOccurrences(of: "/", with: "-")
        let url = dir.appending(path: "\(safeName).\(format.rawValue)")
        guard format.isAvailable else { throw ExportError.writeFailed(format.displayName) }
        switch format {
        case .usdz, .scn:
            try write(scene, to: url)
        case .glb:
            try GLBExporter.export(scene, to: url)
        default:
            SceneQuery.removeOverlays(scene)
            try? FileManager.default.removeItem(at: url)
            let asset = MDLAsset(scnScene: scene)
            try asset.export(to: url)
            guard ModelStorage.fileSize(url) > 0 else { throw ExportError.writeFailed(format.displayName) }
        }
        return url
    }
}

/// 离屏渲染缩略图。
enum Thumbnailer {
    @MainActor
    static func snapshot(_ scene: SCNScene, size: CGSize = CGSize(width: 480, height: 480)) -> Data? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.autoenablesDefaultLighting = true

        let bounds = SceneQuery.worldBounds(scene) ?? .init(min: [-0.5, -0.5, -0.5], max: [0.5, 0.5, 0.5])
        let camera = SCNCamera()
        camera.fieldOfView = 35
        camera.zNear = Double(max(bounds.radius * 0.01, 0.001))
        camera.zFar = Double(bounds.radius * 20)
        let cameraNode = SCNNode()
        cameraNode.name = SceneQuery.overlayPrefix + "thumb_camera"
        cameraNode.camera = camera
        let distance = bounds.radius / tan(Float(17.5 * Double.pi / 180)) * 1.1
        let dir = simd_normalize(SIMD3<Float>(0.45, 0.25, 1))
        cameraNode.simdPosition = bounds.center + dir * distance
        cameraNode.simdLook(at: bounds.center)
        scene.rootNode.addChildNode(cameraNode)
        defer { cameraNode.removeFromParentNode() }
        renderer.pointOfView = cameraNode

        // 缩略图里不显示选中框、骨骼等辅助节点
        var hiddenOverlays: [SCNNode] = []
        scene.rootNode.enumerateHierarchy { n, _ in
            if let name = n.name, name.hasPrefix(SceneQuery.overlayPrefix), !n.isHidden, name != cameraNode.name {
                n.isHidden = true
                hiddenOverlays.append(n)
            }
        }
        defer { hiddenOverlays.forEach { $0.isHidden = false } }

        let oldBackground = scene.background.contents
        scene.background.contents = UIColor(red: 0.09, green: 0.10, blue: 0.14, alpha: 1)
        defer { scene.background.contents = oldBackground }

        let image = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
        return image.jpegData(compressionQuality: 0.82)
    }
}
