import Foundation
import ZIPFoundation

/// 模型文件存储：Documents/Models/<uuid>/ 下放原始文件（及 glTF/OBJ 的贴图、.bin、.mtl 等附属文件）。
enum ModelStorage {
    struct ImportedBundle {
        let folderName: String
        let mainURL: URL
        /// 主文件相对模型文件夹的路径（ZIP 里可能在子目录）。
        let mainRelativePath: String
        let format: ModelFormat
        let size: Int64
    }

    static let workingFileName = "edited.scn"

    static var root: URL {
        let url = URL.documentsDirectory.appending(path: "Models", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func folder(for record: ModelRecord) -> URL {
        root.appending(path: record.folderName, directoryHint: .isDirectory)
    }

    static func originalURL(for record: ModelRecord) -> URL {
        folder(for: record).appending(path: record.mainFileName)
    }

    static func workingURL(for record: ModelRecord) -> URL {
        folder(for: record).appending(path: workingFileName)
    }

    /// 有编辑副本时加载副本，否则加载原始文件。
    static func currentURL(for record: ModelRecord) -> URL {
        if record.workingFileName != nil {
            let url = workingURL(for: record)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return originalURL(for: record)
    }

    /// 把用户选中的文件分组：
    /// 只有一个模型文件时，其他文件都当作它的附属资源；多个模型文件则各自导入。
    static func importFiles(_ urls: [URL]) throws -> [ImportedBundle] {
        let zips = urls.filter { $0.pathExtension.lowercased() == "zip" }
        var bundles = try zips.map(importZip)
        let rest = urls.filter { $0.pathExtension.lowercased() != "zip" }
        if !rest.isEmpty || bundles.isEmpty {
            bundles += try importLooseFiles(rest)
        }
        return bundles
    }

    /// 解压 ZIP（如 Tripo 的 FBX 包），保留目录结构以便找到贴图，自动挑选主模型文件。
    static func importZip(_ zip: URL) throws -> ImportedBundle {
        let folderName = UUID().uuidString
        let folder = root.appending(path: folderName, directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let scoped = zip.startAccessingSecurityScopedResource()
            defer { if scoped { zip.stopAccessingSecurityScopedResource() } }
            try fm.unzipItem(at: zip, to: folder)
        } catch {
            try? fm.removeItem(at: folder)
            throw SceneLoaderError.failed("ZIP 解压失败：\(error.localizedDescription)")
        }
        var files: [URL] = []
        var total: Int64 = 0
        if let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in e where !url.path.contains("__MACOSX") {
                files.append(url)
                total += fileSize(url)
            }
        }
        for format in ModelFormat.zipPriority {
            if let main = files.filter({ ModelFormat(url: $0) == format }).sorted(by: { fileSize($0) > fileSize($1) }).first {
                let relative = String(main.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return ImportedBundle(folderName: folderName, mainURL: main, mainRelativePath: relative, format: format, size: total)
            }
        }
        try? fm.removeItem(at: folder)
        let found = Set(files.map { $0.pathExtension.lowercased() }).filter { !$0.isEmpty }.sorted().joined(separator: ", ")
        throw SceneLoaderError.failed("ZIP 里没有可识别的模型文件（找到：\(found.isEmpty ? "无" : found)）。")
    }

    private static func importLooseFiles(_ urls: [URL]) throws -> [ImportedBundle] {
        let models = urls.filter { ModelFormat(url: $0) != nil }
        guard !models.isEmpty else {
            let ext = urls.first?.pathExtension.lowercased() ?? ""
            throw SceneLoaderError.unsupported(ext)
        }
        if models.count == 1 {
            return [try copyBundle(main: models[0], extras: urls.filter { $0 != models[0] })]
        }
        return try models.map { try copyBundle(main: $0, extras: []) }
    }

    private static func copyBundle(main: URL, extras: [URL]) throws -> ImportedBundle {
        let folderName = UUID().uuidString
        let folder = root.appending(path: folderName, directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        var total: Int64 = 0
        for url in [main] + extras {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let dest = folder.appending(path: url.lastPathComponent)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.copyItem(at: url, to: dest)
            total += fileSize(dest)
        }
        return ImportedBundle(folderName: folderName,
                              mainURL: folder.appending(path: main.lastPathComponent),
                              mainRelativePath: main.lastPathComponent,
                              format: ModelFormat(url: main)!,
                              size: total)
    }

    static func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    static func delete(_ record: ModelRecord) {
        try? FileManager.default.removeItem(at: folder(for: record))
    }

    static func removeWorkingCopy(_ record: ModelRecord) {
        try? FileManager.default.removeItem(at: workingURL(for: record))
    }

    /// 复制整个模型文件夹，返回新的文件夹名。
    static func duplicateFolder(of record: ModelRecord) throws -> String {
        let name = UUID().uuidString
        try FileManager.default.copyItem(at: folder(for: record), to: root.appending(path: name, directoryHint: .isDirectory))
        return name
    }
}
