import Foundation

struct ModelIssue: Codable, Hashable, Identifiable {
    enum Severity: String, Codable { case info, warning, critical }
    var id: String { title }
    var severity: Severity
    var title: String
    var detail: String
}

/// 模型体检结果。也会作为 JSON 发给 Claude 做优化分析（只含统计数据，不含几何）。
struct ModelReport: Codable, Hashable {
    var profile: String = TargetProfile.mobile.rawValue
    var triangles = 0
    var vertices = 0
    var meshes = 0
    var staticMeshTriangles = 0
    var skinnedMeshes = 0
    var drawCalls = 0
    var nodes = 0
    var emptyNodes = 0
    var materials = 0
    var duplicateMaterials = 0
    var textures = 0
    var maxTextureSize = 0
    var oversizedTextures = 0
    var textureMemoryMB = 0.0
    var bones = 0
    var maxInfluences = 0
    var morphTargets = 0
    var animations = 0
    var animationNames: [String] = []
    var sizeMeters: [Float] = [0, 0, 0]
    var minY: Float = 0
    var score = 100
    var issues: [ModelIssue] = []

    var heightMeters: Float { sizeMeters.count > 1 ? sizeMeters[1] : 0 }
}
