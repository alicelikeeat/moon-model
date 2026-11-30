import SwiftUI

/// 「招式」页：我的打击动作、从 Moon Action 内置招式新建、导出招式包。
struct MovesView: View {
    @Binding var incoming: [MAMove]
    @State private var moves: [MAMove] = MoveLibrary.load()
    @State private var path: [String] = []
    @State private var showTemplates = false
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var showPack = false
    @State private var editing: MAMove?
    @State private var showVideo = false

    var body: some View {
        NavigationStack {
            List {
                if moves.isEmpty {
                    ContentUnavailableView {
                        Label("还没有招式", systemImage: "figure.boxing")
                    } description: {
                        Text("从 Moon Action 的内置招式（刺拳、回旋踢、上勾拳…）复制一个开始改，或新建空白的「蓄力 → 命中 → 收势」三拍。做好后导出给 Moon Action。")
                    } actions: {
                        Button("新建招式") { showTemplates = true }.buttonStyle(.glassProminent)
                        Button("看视频模仿动作") { showVideo = true }.buttonStyle(.glass)
                    }
                }
                ForEach(moves, id: \.id) { move in
                    HStack {
                        if selecting {
                            Image(systemName: selected.contains(move.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected.contains(move.id) ? Color.accentColor : .secondary)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(move.name).font(.headline)
                            Text("\(move.category.title) · \(move.keys.count) 帧 · \(String(format: "%.2f", move.duration)) s · \(move.id)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if move.impact > 0 { Image(systemName: "burst.fill").foregroundStyle(.red) }
                    }
                    .contentShape(.rect)
                    .onTapGesture {
                        if selecting {
                            if selected.contains(move.id) { selected.remove(move.id) } else { selected.insert(move.id) }
                        } else {
                            editing = move
                        }
                    }
                    .swipeActions {
                        Button("删除", systemImage: "trash", role: .destructive) {
                            MoveLibrary.delete(move.id)
                            reload()
                        }
                    }
                }
            }
            .navigationTitle("招式")
            .navigationDestination(item: $editing) { move in
                MoveEditorView(move: move) { reload() }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !moves.isEmpty {
                        Button(selecting ? "完成" : "选择") {
                            selecting.toggle()
                            selected = []
                        }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if selecting {
                        Button("导出招式包", systemImage: "shippingbox") { showPack = true }
                            .disabled(selected.isEmpty)
                    } else {
                        Button("看视频模仿", systemImage: "video.badge.waveform") { showVideo = true }
                        Button("新建", systemImage: "plus") { showTemplates = true }
                            .buttonStyle(.glassProminent)
                    }
                }
            }
            .sheet(isPresented: $showTemplates) {
                TemplatePicker { move in
                    showTemplates = false
                    editing = move
                }
            }
            .fullScreenCover(isPresented: $showVideo) {
                VideoImitationView { move in
                    showVideo = false
                    editing = move
                }
            }
            .sheet(isPresented: $showPack) {
                PackExportSheet(moves: moves.filter { selected.contains($0.id) })
            }
            .onAppear(perform: reload)
            .onChange(of: incoming) {
                guard !incoming.isEmpty else { return }
                for m in incoming { try? MoveLibrary.save(m) }
                incoming = []
                reload()
            }
        }
    }

    private func reload() { moves = MoveLibrary.load() }
}

extension MAMove: Identifiable, Hashable {
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// 模板：Moon Action 的全部内置招式，按类别分组。
struct TemplatePicker: View {
    var onPick: (MAMove) -> Void
    @State private var search = ""
    private let presets = MovePresets.moves

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onPick(MoveEditorModel.blank())
                    } label: {
                        Label("空白三拍（蓄力 → 命中 → 收势）", systemImage: "plus.square.dashed")
                    }
                }
                ForEach(MACategory.allCases) { cat in
                    let items = presets.filter { $0.category == cat && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) }
                    if !items.isEmpty {
                        Section(cat.title + "（Moon Action 内置）") {
                            ForEach(items, id: \.id) { p in
                                Button {
                                    var copy = p
                                    copy.id = p.id + "Custom"
                                    copy.name = p.name + " 改"
                                    onPick(copy)
                                } label: {
                                    HStack {
                                        Text(p.name)
                                        Spacer()
                                        Text("\(p.keys.count) 帧 · \(String(format: "%.2f", p.duration)) s")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "招式名（英文 id）")
            .navigationTitle("从模板新建")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// 招式包导出：选择哪些 Moon Action 角色在战斗中使用这些招式。
struct PackExportSheet: View {
    let moves: [MAMove]
    @State private var name = "我的招式包"
    @State private var fighters: Set<String> = ["*"]
    @State private var url: URL?
    @State private var error: String?

    /// Moon Action 角色 id（MoonAction/Models/README.md）
    static let roster = ["kai", "luna", "rook", "ivy", "nyx", "blaze", "mira", "taro", "zephyr", "sable", "orion", "kira",
                         "drake", "aria", "bram", "vex", "rin", "juno", "kael", "nova"]

    var body: some View {
        NavigationStack {
            Form {
                Section("招式包") {
                    TextField("名称", text: $name)
                    ForEach(moves, id: \.id) { m in
                        LabeledContent(m.name, value: m.category.title)
                    }
                }
                Section {
                    Toggle("所有角色", isOn: Binding(get: { fighters.contains("*") }, set: { fighters = $0 ? ["*"] : [] }))
                    if !fighters.contains("*") {
                        ForEach(Self.roster, id: \.self) { id in
                            Toggle(id, isOn: Binding(get: { fighters.contains(id) },
                                                     set: { on in if on { fighters.insert(id) } else { fighters.remove(id) } }))
                        }
                    }
                } header: {
                    Text("战斗中使用的角色")
                } footer: {
                    Text("打击招式会排在这些角色打击卡的最前面，终结技从这里的终结招式里选。不选角色则只在 Moon Action「模型鉴赏 › 自定义」里预览。")
                }
                Section {
                    Button("生成 .moonmoves", systemImage: "shippingbox") {
                        do {
                            url = try MoveLibrary.exportPack(moves, name: name, fighters: Array(fighters).sorted())
                            error = nil
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                    if let url {
                        ShareLink(item: url) { Label("分享 \(url.lastPathComponent)", systemImage: "square.and.arrow.up") }
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("导出招式包")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.large])
    }
}
