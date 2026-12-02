import SwiftUI
import SceneKit

enum DetailPanel: String, Identifiable, CaseIterable {
    case info, edit, skeleton, animation, moves, optimize, export

    var id: String { rawValue }

    var title: String {
        switch self {
        case .info: return "体检"
        case .edit: return "编辑"
        case .skeleton: return "骨骼"
        case .animation: return "动画"
        case .moves: return "招式"
        case .optimize: return "AI 优化"
        case .export: return "导出"
        }
    }

    var icon: String {
        switch self {
        case .info: return "waveform.path.ecg"
        case .edit: return "slider.horizontal.3"
        case .skeleton: return "figure.stand"
        case .animation: return "play.circle"
        case .moves: return "figure.martial.arts"
        case .optimize: return "sparkles"
        case .export: return "square.and.arrow.up"
        }
    }
}

struct ModelDetailView: View {
    @AppStorage("targetProfile") private var profileRaw = TargetProfile.mobile.rawValue
    @AppStorage("showStatistics") private var showStatistics = false
    @State private var doc: SceneDocument
    @State private var panel: DetailPanel?
    @State private var confirmRevert = false
    @State private var editorMove: MAMove?

    init(record: ModelRecord) {
        _doc = State(initialValue: SceneDocument(record: record))
    }

    private var profile: TargetProfile { TargetProfile(rawValue: profileRaw) ?? .mobile }

    var body: some View {
        ZStack {
            StudioBackground()
            if let scene = doc.scene {
                SceneCanvas(scene: scene, doc: doc, showsStatistics: showStatistics)
                    .ignoresSafeArea()
            } else if doc.isLoading {
                ProgressView("正在加载 \(doc.record.formatRaw.uppercased())…")
                    .padding(24)
                    .glassEffect(.regular, in: .rect(cornerRadius: 20))
            } else if let error = doc.loadError {
                ContentUnavailableView("无法打开模型", systemImage: "exclamationmark.triangle", description: Text(error))
            }

            VStack {
                statsBar
                HStack(alignment: .top) {
                    if doc.scene != nil { toolPalette }
                    Spacer()
                }
                .padding(.horizontal)
                Spacer()
                selectionChip
                dock
            }
        }
        .navigationTitle(doc.record.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("撤销", systemImage: "arrow.uturn.backward") { doc.undo() }
                    .disabled(!doc.canUndo)
                Button("重做", systemImage: "arrow.uturn.forward") { doc.redo() }
                    .disabled(!doc.canRedo)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("保存", systemImage: "checkmark") { doc.save() }
                    .disabled(!doc.isDirty || doc.isSaving)
                    .buttonStyle(.glassProminent)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle("渲染统计", systemImage: "speedometer", isOn: $showStatistics)
                    Button("还原为原始文件", systemImage: "arrow.uturn.backward", role: .destructive) {
                        confirmRevert = true
                    }
                    .disabled(!doc.record.isEdited && !doc.isDirty)
                } label: {
                    Label("更多", systemImage: "ellipsis")
                }
            }
        }
        .sheet(item: $panel) { panel in
            NavigationStack {
                panelContent(panel)
                    .navigationTitle(panel.title)
                    .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium, .large])
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .presentationContentInteraction(.scrolls)
        }
        .fullScreenCover(item: $editorMove) { move in
            NavigationStack {
                MoveEditorView(move: move, preview: PreviewModelRef(record: doc.record), previewMode: .model)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("关闭", systemImage: "xmark") { editorMove = nil }
                        }
                    }
            }
        }
        .confirmationDialog("丢弃所有编辑，回到导入时的原始文件？", isPresented: $confirmRevert, titleVisibility: .visible) {
            Button("还原", role: .destructive) { Task { await doc.revertToOriginal() } }
        }
        .overlay(alignment: .top) {
            if let message = doc.statusMessage {
                Text(message)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task {
                        try? await Task.sleep(for: .seconds(2))
                        withAnimation { doc.statusMessage = nil }
                    }
            }
        }
        .animation(.spring, value: doc.statusMessage)
        .task { await doc.load(profile: profile) }
        .onChange(of: profileRaw) { doc.reanalyze(profile: profile) }
    }

    // MARK: - 视口上的玻璃控件

    @ViewBuilder
    private var statsBar: some View {
        if let r = doc.report {
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        GlassStat(icon: "triangle", value: r.triangles.compact)
                        GlassStat(icon: "circle.grid.3x3", value: r.vertices.compact)
                        GlassStat(icon: "paintpalette", value: "\(r.materials)")
                        if r.bones > 0 { GlassStat(icon: "figure.stand", value: "\(r.bones)") }
                        if r.animations > 0 { GlassStat(icon: "play.circle", value: "\(r.animations)") }
                        GlassStat(icon: "gauge.with.dots.needle.67percent", value: "\(r.score)")
                    }
                }
                .padding(.horizontal)
            }
            .padding(.top, 4)
        }
    }

    @ViewBuilder
    private var selectionChip: some View {
        if let node = doc.selectedNode {
            HStack(spacing: 12) {
                Image(systemName: doc.selection.count > 1 ? "square.stack.3d.up" : "cube")
                Text(doc.selection.count > 1 ? "已选 \(doc.selection.count) 个" : (node.name ?? node.geometry?.name ?? "未命名节点"))
                    .lineLimit(1)
                Button { panel = .edit } label: { Image(systemName: "slider.horizontal.3") }
                Button(role: .destructive) { doc.deleteSelection() } label: { Image(systemName: "trash") }
                Button { doc.setSelection([]) } label: { Image(systemName: "xmark") }
            }
            .font(.subheadline)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .glassEffect(.regular.interactive(), in: .capsule)
            .padding(.bottom, 6)
        }
    }

    /// 左侧竖排的手指工具：视角 / 移动 / 旋转 / 缩放，锁轴，多选。
    private var toolPalette: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                ForEach(EditTool.allCases) { tool in
                    Button {
                        doc.tool = tool
                        doc.refreshSelectionOverlay()
                    } label: {
                        Image(systemName: tool.icon)
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(doc.tool == tool ? .regular.tint(.accentColor.opacity(0.6)).interactive() : .regular.interactive(),
                                 in: .circle)
                    .accessibilityLabel(tool.title)
                }
                if doc.tool != .view {
                    Menu {
                        Picker("锁定轴", selection: Binding(get: { doc.axis }, set: { doc.axis = $0; doc.refreshSelectionOverlay() })) {
                            ForEach(AxisLock.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Text(doc.axis == .free ? "轴" : doc.axis.title)
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundStyle(axisColor)
                            .frame(width: 44, height: 44)
                    }
                    .glassEffect(.regular.interactive(), in: .circle)
                }
                Button {
                    doc.multiSelect.toggle()
                } label: {
                    Image(systemName: doc.multiSelect ? "checklist.checked" : "checklist")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .glassEffect(doc.multiSelect ? .regular.tint(.accentColor.opacity(0.6)).interactive() : .regular.interactive(),
                             in: .circle)
                .accessibilityLabel("多选")
            }
        }
        .padding(.top, 8)
    }

    private var axisColor: Color {
        switch doc.axis {
        case .free: return .primary
        case .x: return .red
        case .y: return .green
        case .z: return .blue
        }
    }

    private var dock: some View {
        ScrollView(.horizontal, showsIndicators: false) {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                ForEach(DetailPanel.allCases) { item in
                    Button { panel = item } label: {
                        VStack(spacing: 3) {
                            Image(systemName: item.icon).font(.title3)
                            Text(item.title).font(.caption2)
                        }
                        .frame(width: 50, height: 50)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(item == .optimize ? .regular.tint(.accentColor.opacity(0.35)).interactive() : .regular.interactive(),
                                 in: .rect(cornerRadius: 18))
                    .disabled(doc.scene == nil)
                }
            }
        }
        .padding(.horizontal)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func panelContent(_ panel: DetailPanel) -> some View {
        switch panel {
        case .info: InfoPanel(doc: doc)
        case .edit: EditPanel(doc: doc)
        case .skeleton: SkeletonPanel(doc: doc)
        case .animation: AnimationPanel(doc: doc)
        case .moves:
            ModelMovesPanel(record: doc.record) { move in
                self.panel = nil
                // 等面板收起后再全屏打开编辑器
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    editorMove = move
                }
            }
        case .optimize: OptimizePanel(doc: doc, profile: profile)
        case .export: ExportPanel(doc: doc)
        }
    }
}
