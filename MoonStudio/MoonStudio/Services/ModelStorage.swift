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
        var zips: [URL] = []
        var rest: [URL] = []
        for url in urls {
            let kind = FileSniffer.detect(url)
            try FileSniffer.validate(url, kind: kind)
            if kind == .zip && url.pathExtension.lowercased() != "usdz" {
                zips.append(url)
            } else {
                rest.append(url)
            }
        }
        var bundles = try zips.map(importZip)
        if !rest.isEmpty || bundles.isEmpty {
            bundles += try importLooseFiles(rest)
        }
        return bundles
    }

    /// 按文件内容判断的真实格式（Tripo 等下载的文件扩展名可能与内容不符）。
    static func effectiveFormat(_ url: URL) -> ModelFormat? {
        FileSniffer.detect(url).format ?? ModelFormat(url: url)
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
        let detected = files.map { ($0, effectiveFormat($0)) }
        for format in ModelFormat.zipPriority {
            if var main = detected.filter({ $0.1 == format }).map(\.0).sorted(by: { fileSize($0) > fileSize($1) }).first {
                if ModelFormat(url: main) != format {
                    let renamed = main.deletingPathExtension().appendingPathExtension(format.rawValue)
                    try? fm.moveItem(at: main, to: renamed)
                    main = renamed
                }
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
        let models = urls.filter { effectiveFormat($0) != nil }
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

        let format = effectiveFormat(main)!
        // 内容与扩展名不符时，用真实格式的扩展名保存主文件
        let mainName = ModelFormat(url: main) == format
            ? main.lastPathComponent
            : main.deletingPathExtension().lastPathComponent + "." + format.rawValue
        var total: Int64 = 0
        for url in [main] + extras {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let dest = folder.appending(path: url == main ? mainName : url.lastPathComponent)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.copyItem(at: url, to: dest)
            total += fileSize(dest)
        }
        return ImportedBundle(folderName: folderName,
                              mainURL: folder.appending(path: mainName),
                              mainRelativePath: mainName,
                              format: format,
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

/// 读文件头判断真实类型。
enum FileSniffer {
    enum Kind: Equatable {
        case zip, glb, gltf, fbx, usdc, ply, obj, html, empty, unknown

        var format: ModelFormat? {
            switch self {
            case .glb: return .glb
            case .gltf: return .gltf
            case .fbx: return .fbx
            case .usdc: return .usdc
            case .ply: return .ply
            case .obj: return .obj
            default: return nil
            }
        }

        var label: String {
            switch self {
            case .zip: return "ZIP 压缩包"
            case .glb: return "GLB"
            case .gltf: return "glTF (JSON)"
            case .fbx: return "FBX"
            case .usdc: return "USD"
            case .ply: return "PLY"
            case .obj: return "OBJ"
            case .html: return "网页 (HTML)"
            case .empty: return "空文件"
            case .unknown: return "未知"
            }
        }
    }

    static func header(_ url: URL, count: Int = 4096) -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        // 读到文件末尾时 read(upToCount:) 返回 nil，空文件要当作空数据
        return (try? handle.read(upToCount: count)) ?? Data()
    }

    static func detect(_ url: URL) -> Kind {
        guard let data = header(url) else { return .unknown }
        if data.isEmpty { return .empty }
        let bytes = [UInt8](data.prefix(32))
        func starts(_ s: String) -> Bool { data.starts(with: Data(s.utf8)) }
        if bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return .zip }
        if starts("glTF") { return .glb }
        if starts("Kaydara FBX Binary") { return .fbx }
        if starts("PXR-USDC") { return .usdc }
        if starts("ply") { return .ply }
        let text = String(decoding: data, as: UTF8.self)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("; FBX") || text.contains("FBXHeaderExtension") { return .fbx }
        let lower = trimmed.prefix(200).lowercased()
        if lower.hasPrefix("<!doctype html") || lower.hasPrefix("<html") || lower.hasPrefix("<?xml") && lower.contains("<error") { return .html }
        if trimmed.hasPrefix("{") && text.contains("\"asset\"") { return .gltf }
        if trimmed.hasPrefix("{") && (text.contains("\"error\"") || text.contains("\"code\"")) { return .html }
        return .unknown
    }

    static func validate(_ url: URL, kind: Kind) throws {
        let name = url.lastPathComponent
        switch kind {
        case .empty:
            throw SceneLoaderError.failed("「\(name)」是空文件（0 字节）。可能还没从 iCloud 下载完，或下载失败。请在「文件」App 里先打开一次让它下载完成，再导入。")
        case .html:
            throw SceneLoaderError.failed("「\(name)」其实是网页或接口返回的错误信息，不是模型（下载链接过期或下载失败）。请重新从 Tripo 下载。")
        default:
            break
        }
    }
}
