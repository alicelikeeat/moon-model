import Foundation
import ModelIO

/// 可导入的 3D 格式。
enum ModelFormat: String, CaseIterable, Codable, Identifiable {
    case glb, gltf, fbx, usdz, usd, usda, usdc, scn, obj, stl, ply, abc

    var id: String { rawValue }
    var displayName: String { rawValue.uppercased() }

    init?(url: URL) {
        self.init(rawValue: url.pathExtension.lowercased())
    }

    /// 这种格式能带骨骼、蒙皮和动画吗？
    var supportsSkeleton: Bool {
        switch self {
        case .glb, .gltf, .fbx, .usdz, .usd, .usda, .usdc, .scn: return true
        case .obj, .stl, .ply, .abc: return false
        }
    }

    var family: String {
        switch self {
        case .glb, .gltf: return "glTF 2.0"
        case .fbx: return "Autodesk FBX"
        case .usdz, .usd, .usda, .usdc: return "Pixar USD"
        case .scn: return "SceneKit"
        case .obj: return "Wavefront"
        case .stl: return "STL"
        case .ply: return "Stanford PLY"
        case .abc: return "Alembic"
        }
    }

    /// 无法原生解析的常见格式，附转换提示。
    static let unsupportedHints: [String: String] = [
        "dae": "iOS 运行时不能读取 Collada (.dae)。请转换为 GLB 或 USDZ。",
        "blend": "请在 Blender 中「文件 › 导出 › glTF 2.0 (.glb)」后再导入。",
        "3ds": "请先转换为 GLB / OBJ。",
        "max": "请先从 3ds Max 导出为 FBX 再转 GLB，或直接导出 glTF。",
        "ma": "请从 Maya 导出 USD 或 glTF。",
        "mb": "请从 Maya 导出 USD 或 glTF。",
        "c4d": "请从 Cinema 4D 导出 USD 或 glTF。",
    ]

    static var allExtensions: String {
        (allCases.map(\.displayName) + ["ZIP"]).joined(separator: " · ")
    }

    /// ZIP 解压后按这个顺序挑主模型文件。
    static let zipPriority: [ModelFormat] = [.glb, .gltf, .fbx, .usdz, .usdc, .usda, .usd, .scn, .obj, .abc, .stl, .ply]
}

/// 可导出的格式。
enum ExportFormat: String, CaseIterable, Identifiable {
    case glb, usdz, scn, usda, usdc, obj, ply, stl

    var id: String { rawValue }
    var displayName: String { rawValue.uppercased() }

    var keepsSkeleton: Bool {
        switch self {
        case .glb, .usdz, .scn: return true
        default: return false
        }
    }

    var detail: String {
        switch self {
        case .glb: return "glTF 二进制：网格、PBR 材质与贴图、骨骼蒙皮、动画，可用于 Tripo / Unity / Blender / Moon Action"
        case .usdz: return "暂不可用"
        case .scn: return "SceneKit 原生存档，完整保留所有编辑"
        case .usda: return "USD 文本，便于版本管理，不含骨骼"
        case .usdc: return "USD 二进制，不含骨骼"
        case .obj: return "通用静态网格，不含骨骼"
        case .ply: return "点云 / 网格，不含骨骼"
        case .stl: return "3D 打印，不含材质与骨骼"
        }
    }

    /// 走 ModelIO 导出的格式需要系统支持。
    /// USDZ：SceneKit 的 USD 写入在 iOS 26 上会在系统 USD/TBB 库内部崩溃（CI 已复现），
    /// ModelIO 在 iOS 上也不支持导出 USDZ，因此暂时关闭，编辑结果用 SCN 完整保存。
    var isAvailable: Bool {
        switch self {
        case .glb: return true
        case .usdz: return false
        case .ply: return false   // ModelIO 导出 PLY 会生成 0 字节文件（CI 已复现）
        case .scn: return true
        default: return MDLAsset.canExportFileExtension(rawValue)
        }
    }
}

/// 优化目标平台，决定预算。
enum TargetProfile: String, CaseIterable, Identifiable, Codable {
    case mobile, arQuickLook, desktop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mobile: return "手机游戏 / 实时"
        case .arQuickLook: return "AR Quick Look"
        case .desktop: return "桌面 / 高精度"
        }
    }

    var triangleBudget: Int {
        switch self {
        case .mobile: return 150_000
        case .arQuickLook: return 100_000
        case .desktop: return 1_000_000
        }
    }

    var textureMax: Int {
        switch self {
        case .mobile, .arQuickLook: return 2048
        case .desktop: return 4096
        }
    }

    var textureMemoryBudgetMB: Double {
        switch self {
        case .mobile: return 192
        case .arQuickLook: return 128
        case .desktop: return 1024
        }
    }

    var drawCallBudget: Int {
        switch self {
        case .mobile: return 60
        case .arQuickLook: return 50
        case .desktop: return 300
        }
    }

    var boneBudget: Int {
        switch self {
        case .mobile: return 120
        case .arQuickLook: return 150
        case .desktop: return 512
        }
    }

    var maxInfluences: Int {
        switch self {
        case .mobile, .arQuickLook: return 4
        case .desktop: return 8
        }
    }
}
