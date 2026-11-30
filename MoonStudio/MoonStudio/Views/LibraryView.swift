import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct LibraryView: View {
    @Binding var incoming: [URL]
    @Environment(\.modelContext) private var context
    @Query(sort: \ModelRecord.updatedAt, order: .reverse) private var records: [ModelRecord]
    @AppStorage("targetProfile") private var profileRaw = TargetProfile.mobile.rawValue

    @State private var search = ""
    @State private var formatFilter: ModelFormat?
    @State private var favoritesOnly = false
    @State private var showImporter = false
    @State private var importing = false
    @State private var importStatus = "正在导入…"
    @State private var errorMessage: String?
    @State private var renaming: ModelRecord?
    @State private var newName = ""
    @State private var path: [ModelRecord] = []

    private let columns = [GridItem(.adaptive(minimum: 160), spacing: 14)]

    private var profile: TargetProfile { TargetProfile(rawValue: profileRaw) ?? .mobile }

    private var filtered: [ModelRecord] {
        records.filter { r in
            (formatFilter == nil || r.formatRaw == formatFilter?.rawValue)
                && (!favoritesOnly || r.isFavorite)
                && (search.isEmpty || r.name.localizedCaseInsensitiveContains(search)
                    || r.tags.contains { $0.localizedCaseInsensitiveContains(search) })
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                if records.isEmpty {
                    emptyState
                } else {
                    summary
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(filtered) { record in
                            NavigationLink(value: record) {
                                ModelCard(record: record)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { menu(for: record) }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("模型库")
            .searchable(text: $search, prompt: "名称或标签")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { filterMenu }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showImporter = true } label: {
                        Label("导入", systemImage: "plus")
                    }
                    .buttonStyle(.glassProminent)
                }
            }
            .navigationDestination(for: ModelRecord.self) { record in
                ModelDetailView(record: record)
            }
            .sheet(isPresented: $showImporter) {
                DocumentPicker(onPick: { urls in
                    showImporter = false
                    Task { await importModels(urls) }
                }, onCancel: {
                    showImporter = false
                })
                .ignoresSafeArea()
            }
            .onChange(of: incoming) {
                guard !incoming.isEmpty else { return }
                let urls = incoming
                incoming = []
                path = []
                Task { await importModels(urls) }
            }
            .overlay {
                if importing {
                    ProgressView(importStatus)
                        .padding(24)
                        .glassEffect(.regular, in: .rect(cornerRadius: 20))
                }
            }
            .alert("导入失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }),
                   presenting: errorMessage) { message in
                Button("复制原因") { UIPasteboard.general.string = message; errorMessage = nil }
                Button("好", role: .cancel) { errorMessage = nil }
            } message: { Text($0) }
            .alert("重命名", isPresented: .constant(renaming != nil)) {
                TextField("名称", text: $newName)
                Button("取消", role: .cancel) { renaming = nil }
                Button("保存") {
                    renaming?.name = newName
                    renaming = nil
                }
            }
        }
    }

    // MARK: - 子视图

    private var emptyState: some View {
        ContentUnavailableView {
            Label("还没有模型", systemImage: "cube.transparent")
        } description: {
            Text("从「文件」导入 \(ModelFormat.allExtensions)。\n多选可以带上 glTF 的 .bin 与贴图、OBJ 的 .mtl。\n也可以在「文件」App 里长按模型 › 共享 › Moon Studio。")
        } actions: {
            Button("导入模型") { showImporter = true }
                .buttonStyle(.glassProminent)
        }
        .padding(.top, 80)
    }

    private var summary: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    GlassStat(icon: "cube", value: "\(records.count)", label: "个模型")
                    GlassStat(icon: "triangle", value: records.reduce(0) { $0 + $1.triangleCount }.compact, label: "面")
                    GlassStat(icon: "figure.stand", value: "\(records.filter { $0.boneCount > 0 }.count)", label: "带骨骼")
                    GlassStat(icon: "play.circle", value: "\(records.filter { $0.animationCount > 0 }.count)", label: "带动画")
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 4)
        }
    }

    private var filterMenu: some View {
        Menu {
            Toggle("只看收藏", systemImage: "star", isOn: $favoritesOnly)
            Picker("格式", selection: $formatFilter) {
                Text("全部格式").tag(ModelFormat?.none)
                ForEach(ModelFormat.allCases) { f in
                    Text(f.displayName).tag(ModelFormat?.some(f))
                }
            }
        } label: {
            Label("筛选", systemImage: formatFilter == nil && !favoritesOnly
                  ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
    }

    @ViewBuilder
    private func menu(for record: ModelRecord) -> some View {
        Button(record.isFavorite ? "取消收藏" : "收藏", systemImage: record.isFavorite ? "star.slash" : "star") {
            record.isFavorite.toggle()
        }
        Button("重命名", systemImage: "pencil") {
            newName = record.name
            renaming = record
        }
        Button("复制", systemImage: "plus.square.on.square") { duplicate(record) }
        Divider()
        Button("删除", systemImage: "trash", role: .destructive) {
            ModelStorage.delete(record)
            context.delete(record)
        }
    }

    // MARK: - 操作

    @MainActor
    private func importModels(_ urls: [URL]) async {
        importing = true
        importStatus = "正在复制文件…"
        defer { importing = false }
        // 等文件选择器完全收起，避免错误提示被吞掉
        try? await Task.sleep(for: .milliseconds(400))
        var failures: [String] = []
        let bundles: [ModelStorage.ImportedBundle]
        do {
            bundles = try ModelStorage.importFiles(urls)
        } catch {
            errorMessage = describe(urls, error)
            return
        }
        for bundle in bundles {
            do {
                importStatus = "正在解析 \(bundle.mainURL.lastPathComponent)（\(bundle.size.fileSizeText)）…"
                let scene = try await SceneLoader.load(url: bundle.mainURL, timeout: 120)
                importStatus = "正在生成缩略图…"
                let record = ModelRecord(name: bundle.mainURL.deletingPathExtension().lastPathComponent,
                                         format: bundle.format,
                                         folderName: bundle.folderName,
                                         mainFileName: bundle.mainRelativePath,
                                         fileSize: bundle.size)
                record.apply(SceneAnalyzer.analyze(scene, profile: profile))
                record.thumbnail = Thumbnailer.snapshot(scene)
                context.insert(record)
            } catch {
                try? FileManager.default.removeItem(at: ModelStorage.root.appending(path: bundle.folderName))
                failures.append(describe([bundle.mainURL], error, format: bundle.format))
            }
        }
        try? context.save()
        if !failures.isEmpty { errorMessage = failures.joined(separator: "\n\n") }
    }

    /// 带上文件名、大小、实际格式的错误说明，方便定位原因。
    private func describe(_ urls: [URL], _ error: Error, format: ModelFormat? = nil) -> String {
        let files = urls.prefix(3).map { url -> String in
            let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
            let kind = FileSniffer.detect(url)
            return "\(url.lastPathComponent)（\(bytes.fileSizeText)，内容是 \(kind.label)\(format.map { "，按 \($0.displayName) 解析" } ?? "")）"
        }.joined(separator: "、")
        return "文件：\(files)\n原因：\(error.localizedDescription)"
    }

    private func duplicate(_ record: ModelRecord) {
        guard let folder = try? ModelStorage.duplicateFolder(of: record), let format = record.format else { return }
        let copy = ModelRecord(name: record.name + " 副本", format: format, folderName: folder,
                               mainFileName: record.mainFileName, fileSize: record.fileSize)
        copy.workingFileName = record.workingFileName
        copy.thumbnail = record.thumbnail
        copy.tags = record.tags
        copy.notes = record.notes
        copy.triangleCount = record.triangleCount
        copy.vertexCount = record.vertexCount
        copy.boneCount = record.boneCount
        copy.animationCount = record.animationCount
        copy.materialCount = record.materialCount
        copy.score = record.score
        context.insert(copy)
    }
}

struct ModelCard: View {
    let record: ModelRecord

    var body: some View {
        ZStack(alignment: .bottom) {
            thumbnail
                .frame(maxWidth: .infinity)
                .aspectRatio(1, contentMode: .fit)
                .clipped()

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(record.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    if record.isFavorite { Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption) }
                }
                HStack(spacing: 6) {
                    Text(record.formatRaw.uppercased())
                    Text("·")
                    Text("\(record.triangleCount.compact) 面")
                    if record.boneCount > 0 { Image(systemName: "figure.stand") }
                    if record.animationCount > 0 { Image(systemName: "play.fill") }
                    if record.isEdited { Image(systemName: "pencil") }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: 14))
            .padding(6)
        }
        .background(Color(red: 0.09, green: 0.10, blue: 0.14))
        .clipShape(.rect(cornerRadius: 20))
        .overlay(alignment: .topTrailing) {
            if record.score > 0 {
                ScoreRing(score: record.score, size: 30).padding(8)
            }
        }
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let data = record.thumbnail, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Image(systemName: "cube.transparent")
                .font(.system(size: 44))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
