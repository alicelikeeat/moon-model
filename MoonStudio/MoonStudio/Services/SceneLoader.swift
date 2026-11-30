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
    /// Draco 解码插件只需注册一次。
    static let dracoAvailable: Bool = MoonRegisterDracoDecompressor()

    /// 带超时的加载：解析器没有回调时也不会一直卡住。
    static func load(url: URL, timeout: TimeInterval) async throws -> SCNScene {
        try await withCheckedThrowingContinuation { continuation in
            let once = OnceFlag()
            Task {
                do {
                    let scene = try await load(url: url)
                    if once.fire() { continuation.resume(returning: scene) }
                } catch {
                    if once.fire() { continuation.resume(throwing: error) }
                }
            }
            Task {
                try? await Task.sleep(for: .seconds(timeout))
                if once.fire() {
                    continuation.resume(throwing: SceneLoaderError.failed("解析超过 \(Int(timeout)) 秒仍未完成，文件可能损坏或过大。"))
                }
            }
        }
    }

    static func load(url: URL) async throws -> SCNScene {
        let ext = url.pathExtension.lowercased()
        guard let format = ModelFormat(rawValue: ext) else { throw SceneLoaderError.unsupported(ext) }
        switch format {
        case .glb, .gltf:
            _ = dracoAvailable
            try GLTFInspector.checkSupported(url)
            return try await loadGLTF(url)
        case .fbx:
            return try await Task.detached(priority: .userInitiated) {
                try MoonFBXImporter.scene(with: url)
            }.value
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
                    let root = GLTFInspector.json(url)
                    let used = (root?["extensionsUsed"] as? [String])?.joined(separator: ", ") ?? "无"
                    let detail = maybeError?.localizedDescription ?? "未知错误"
                    continuation.resume(throwing: SceneLoaderError.failed("glTF 解析失败：\(detail)（使用的扩展：\(used)）"))
                }
            }
        }
    }
}

/// 加载前读取 glTF 的 JSON 头，提前发现 GLTFKit2 解不了的压缩扩展。
enum GLTFInspector {
    /// GLTFKit2 原生支持 EXT_meshopt_compression；Draco 由 MoonDracoDecompressor 插件解码。
    static var unsupported: [String: String] {
        var map = ["KHR_texture_basisu": "KTX2 / Basis 贴图"]
        if !SceneLoader.dracoAvailable { map["KHR_draco_mesh_compression"] = "Draco 网格压缩" }
        return map
    }

    static func json(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        if url.pathExtension.lowercased() == "gltf" {
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        // GLB：12 字节文件头 + 第一个块（JSON）
        guard data.count > 20, data.prefix(4) == Data("glTF".utf8) else { return nil }
        let length = data.subdata(in: 12..<16).withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).littleEndian) }
        guard 20 + length <= data.count else { return nil }
        return try? JSONSerialization.jsonObject(with: data.subdata(in: 20..<(20 + length))) as? [String: Any]
    }

    static func checkSupported(_ url: URL) throws {
        guard let root = json(url) else {
            throw SceneLoaderError.failed("不是有效的 glTF/GLB 文件（文件头损坏或下载不完整）。")
        }
        let required = root["extensionsRequired"] as? [String] ?? []
        let blocked = required.compactMap { unsupported[$0] }
        if !blocked.isEmpty {
            throw SceneLoaderError.failed("""
            这个模型使用了\(Set(blocked).sorted().joined(separator: "、"))，iOS 端暂时无法解码。
            请在导出时选择 PNG/JPG 贴图，或用 Blender 导入后重新导出 GLB。
            """)
        }
    }
}

/// 只允许触发一次的标记（线程安全）。
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func fire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
