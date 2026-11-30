import Foundation
import SceneKit
import SceneKit.ModelIO
import ModelIO
import GLTFKit2

enum SceneLoaderError: LocalizedError {
    case unsupported(String)
    case emptyScene
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let ext):
            return ModelFormat.unsupportedHints[ext] ?? "不支持 .\(ext) 格式。支持：\(ModelFormat.allExtensions)"
        case .emptyScene: return "文件里没有可显示的场景。"
        case .failed(let message): return message
        }
    }
}

/// 把各种格式统一加载成 SCNScene（骨骼 → SCNSkinner，动画 → SCNAnimationPlayer）。
enum SceneLoader {
    static func load(url: URL) async throws -> SCNScene {
        let ext = url.pathExtension.lowercased()
        guard let format = ModelFormat(rawValue: ext) else { throw SceneLoaderError.unsupported(ext) }
        switch format {
        case .glb, .gltf:
            return try await loadGLTF(url)
        case .scn, .usdz, .usd, .usda, .usdc:
            // SceneKit 原生读取 USD，保留 UsdSkel 骨骼与动画
            do {
                return try SCNScene(url: url, options: [.checkConsistency: false, .convertToYUp: true])
            } catch {
                return try loadViaModelIO(url)
            }
        case .obj, .stl, .ply, .abc:
            return try loadViaModelIO(url)
        }
    }

    private static func loadViaModelIO(_ url: URL) throws -> SCNScene {
        let asset = MDLAsset(url: url)
        asset.loadTextures()
        guard asset.count > 0 else { throw SceneLoaderError.emptyScene }
        return SCNScene(mdlAsset: asset)
    }

    private static func loadGLTF(_ url: URL) async throws -> SCNScene {
        try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            GLTFAsset.load(with: url, options: [:]) { _, status, maybeAsset, maybeError, _ in
                guard !resumed else { return }
                if status == .complete, let asset = maybeAsset {
                    resumed = true
                    let source = GLTFSCNSceneSource(asset: asset)
                    guard let scene = source.defaultScene ?? source.scenes.first else {
                        continuation.resume(throwing: SceneLoaderError.emptyScene)
                        return
                    }
                    // glTF 动画挂到根节点，默认停止，由动画面板控制播放
                    for (i, animation) in source.animations.enumerated() {
                        let player = animation.animationPlayer
                        player.animation.usesSceneTimeBase = false
                        player.animation.repeatCount = .greatestFiniteMagnitude
                        let name = animation.name.isEmpty ? "动画 \(i + 1)" : animation.name
                        scene.rootNode.addAnimationPlayer(player, forKey: name)
                        player.stop()
                    }
                    continuation.resume(returning: scene)
                } else if status == .error {
                    resumed = true
                    continuation.resume(throwing: SceneLoaderError.failed(maybeError?.localizedDescription ?? "glTF 解析失败"))
                }
            }
        }
    }
}
