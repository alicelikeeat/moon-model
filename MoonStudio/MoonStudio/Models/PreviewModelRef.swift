import Foundation

/// 招式编辑器里用来预览的资料库模型。
struct PreviewModelRef: Equatable, Hashable {
    var id: UUID
    var name: String
    var url: URL

    @MainActor init(record: ModelRecord) {
        id = record.id
        name = record.name
        url = ModelStorage.currentURL(for: record)
    }

    init(id: UUID = UUID(), name: String, url: URL) {
        self.id = id
        self.name = name
        self.url = url
    }
}
