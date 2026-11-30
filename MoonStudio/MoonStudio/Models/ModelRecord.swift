import Foundation
import SwiftData

/// 资料库中的一个模型。文件保存在 Documents/Models/<folderName>/。
@Model
final class ModelRecord {
    @Attribute(.unique) var id: UUID
    var name: String
    var formatRaw: String
    var folderName: String
    var mainFileName: String
    /// 编辑后保存的 SceneKit 工作副本（edited.scn）；原始文件永不覆盖。
    var workingFileName: String?
    var createdAt: Date
    var updatedAt: Date
    var tags: [String]
    var notes: String
    var isFavorite: Bool
    @Attribute(.externalStorage) var thumbnail: Data?
    var fileSize: Int64

    var triangleCount: Int
    var vertexCount: Int
    var boneCount: Int
    var animationCount: Int
    var materialCount: Int
    var score: Int

    init(name: String, format: ModelFormat, folderName: String, mainFileName: String, fileSize: Int64) {
        self.id = UUID()
        self.name = name
        self.formatRaw = format.rawValue
        self.folderName = folderName
        self.mainFileName = mainFileName
        self.workingFileName = nil
        self.createdAt = .now
        self.updatedAt = .now
        self.tags = []
        self.notes = ""
        self.isFavorite = false
        self.thumbnail = nil
        self.fileSize = fileSize
        self.triangleCount = 0
        self.vertexCount = 0
        self.boneCount = 0
        self.animationCount = 0
        self.materialCount = 0
        self.score = 0
    }

    var format: ModelFormat? { ModelFormat(rawValue: formatRaw) }
    var isEdited: Bool { workingFileName != nil }

    func apply(_ report: ModelReport) {
        triangleCount = report.triangles
        vertexCount = report.vertices
        boneCount = report.bones
        animationCount = report.animations
        materialCount = report.materials
        score = report.score
    }
}
