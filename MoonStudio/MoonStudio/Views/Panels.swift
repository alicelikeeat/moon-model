import SwiftUI
import SceneKit
import simd

// MARK: - 体检

struct InfoPanel: View {
    @Bindable var doc: SceneDocument

    var body: some View {
        List {
            if let r = doc.report {
                Section {
                    HStack(spacing: 16) {
                        ScoreRing(score: r.score, size: 72)
                        VStack(alignment: .leading, spacing: 4) {
                            Text((TargetProfile(rawValue: r.profile) ?? .mobile).title).font(.headline)
                            Text(String(format: "%.2f × %.2f × %.2f m", r.sizeMeters[0], r.sizeMeters[1], r.sizeMeters[2]))
                                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                            Text("\(doc.record.formatRaw.uppercased()) · \(doc.record.fileSize.fileSizeText)\(doc.record.isEdited ? " · 已编辑" : "")")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("问题") {
                    ForEach(r.issues) { IssueRow(issue: $0) }
                }
                Section("几何") {
                    LabeledContent("三角面", value: r.triangles.formatted())
                    LabeledContent("顶点", value: r.vertices.formatted())
                    LabeledContent("网格", value: "\(r.meshes)")
                    LabeledContent("Draw Call", value: "\(r.drawCalls)")
                    LabeledContent("节点 / 空节点", value: "\(r.nodes) / \(r.emptyNodes)")
                }
                Section("材质与贴图") {
                    LabeledContent("材质 / 重复", value: "\(r.materials) / \(r.duplicateMaterials)")
                    LabeledContent("贴图", value: "\(r.textures)")
                    LabeledContent("最大尺寸", value: "\(r.maxTextureSize) px")
                    LabeledContent("显存估算", value: "\(r.textureMemoryMB) MB")
                }
                Section("骨骼与动画") {
                    LabeledContent("骨骼", value: "\(r.bones)")
                    LabeledContent("蒙皮网格", value: "\(r.skinnedMeshes)")
                    LabeledContent("单顶点最大影响", value: "\(r.maxInfluences)")
                    LabeledContent("变形目标", value: "\(r.morphTargets)")
                    LabeledContent("动画", value: r.animationNames.isEmpty ? "无" : r.animationNames.joined(separator: "、"))
                }
                Section("备注") {
                    TextField("标签，用逗号分隔", text: Binding(
                        get: { doc.record.tags.joined(separator: ", ") },
                        set: { doc.record.tags = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
                    ))
                    TextField("备注", text: Binding(get: { doc.record.notes }, set: { doc.record.notes = $0 }), axis: .vertical)
                        .lineLimit(2...6)
                }
            }
        }
    }
}

// MARK: - 编辑

struct EditPanel: View {
    @Bindable var doc: SceneDocument
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("节点").tag(0)
                Text("变换").tag(1)
                Text("材质").tag(2)
            }
            .pickerStyle(.segmented)
            .padding()

            switch tab {
            case 0: NodeOutline(doc: doc) { tab = 1 }
            case 1: TransformEditor(doc: doc)
            default: MaterialEditor(doc: doc)
            }
        }
    }
}

struct NodeItem: Identifiable {
    let id: ObjectIdentifier
    let node: SCNNode
    var children: [NodeItem]?

    init(_ node: SCNNode) {
        self.id = ObjectIdentifier(node)
        self.node = node
        let kids = node.childNodes.filter { !SceneQuery.isOverlay($0) }.map(NodeItem.init)
        self.children = kids.isEmpty ? nil : kids
    }
}

struct NodeOutline: View {
    @Bindable var doc: SceneDocument
    var onEdit: () -> Void

    var body: some View {
        let _ = doc.revision
        List(doc.rootNodes.map(NodeItem.init), children: \.children) { item in
            let node = item.node
            HStack {
                Image(systemName: icon(node)).foregroundStyle(.secondary).frame(width: 20)
                Text(node.name ?? "未命名").lineLimit(1)
                Spacer()
                if let g = node.geometry {
                    Text("\(SceneAnalyzer.triangleCount(g).compact) 面").font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    node.isHidden.toggle()
                    doc.markEdited()
                } label: {
                    Image(systemName: node.isHidden ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
            }
            .contentShape(.rect)
            .listRowBackground(doc.selectedNode === node ? Color.accentColor.opacity(0.18) : nil)
            .onTapGesture {
                doc.selectedNode = node
                onEdit()
            }
            .swipeActions {
                Button("删除", systemImage: "trash", role: .destructive) { doc.delete(node) }
            }
        }
        .listStyle(.plain)
    }

    private func icon(_ node: SCNNode) -> String {
        if node.skinner != nil { return "figure.stand" }
        if node.geometry != nil { return "cube" }
        if node.light != nil { return "lightbulb" }
        if node.camera != nil { return "camera" }
        if doc.bones.contains(where: { $0 === node }) { return "point.3.connected.trianglepath.dotted" }
        return "circle.dashed"
    }
}

struct TransformEditor: View {
    @Bindable var doc: SceneDocument

    var body: some View {
        if let node = doc.selectedNode {
            Form {
                Section("名称") {
                    TextField("名称", text: doc.binding(get: { node.name ?? "" }, set: { node.name = $0 }))
                    Toggle("显示", isOn: doc.binding(get: { !node.isHidden }, set: { node.isHidden = !$0 }))
                }
                Section("位置 (m)") {
                    axisSliders(range: -5...5, get: { node.simdPosition }, set: { node.simdPosition = $0 })
                }
                Section("旋转 (°)") {
                    axisSliders(range: -180...180, format: "%.0f",
                                get: { node.simdEulerAngles * (180 / .pi) },
                                set: { node.simdEulerAngles = $0 * (.pi / 180) })
                }
                Section("缩放") {
                    LabeledSlider(title: "统一缩放",
                                  value: doc.binding(get: { Double(node.simdScale.x) },
                                                     set: { node.simdScale = SIMD3<Float>(repeating: Float($0)) }),
                                  range: 0.01...10)
                    Button("重置变换", systemImage: "arrow.counterclockwise") {
                        node.simdTransform = matrix_identity_float4x4
                        doc.markEdited()
                    }
                }
            }
        } else {
            ContentUnavailableView("未选中节点", systemImage: "hand.tap", description: Text("在视口里点一下模型，或在「节点」里选择。"))
        }
    }

    @ViewBuilder
    private func axisSliders(range: ClosedRange<Double>, format: String = "%.3f",
                             get: @escaping () -> SIMD3<Float>, set: @escaping (SIMD3<Float>) -> Void) -> some View {
        ForEach(0..<3, id: \.self) { axis in
            LabeledSlider(title: ["X", "Y", "Z"][axis],
                          value: doc.binding(get: { Double(get()[axis]) },
                                             set: { v in var p = get(); p[axis] = Float(v); set(p) }),
                          range: range, format: format)
        }
    }
}

struct MaterialEditor: View {
    @Bindable var doc: SceneDocument
    @State private var selected: ObjectIdentifier?

    private var materials: [SCNMaterial] {
        _ = doc.revision
        guard let scene = doc.scene else { return [] }
        if let node = doc.selectedNode, let g = node.geometry { return g.materials }
        return SceneQuery.uniqueMaterials(scene)
    }

    var body: some View {
        Form {
            if doc.selectedNode?.geometry != nil {
                Text("显示所选网格的材质").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(Array(materials.enumerated()), id: \.offset) { index, m in
                Section(m.name ?? "材质 \(index + 1)") {
                    Picker("光照模型", selection: doc.binding(get: { m.lightingModel.rawValue },
                                                          set: { m.lightingModel = SCNMaterial.LightingModel(rawValue: $0) })) {
                        Text("PBR").tag(SCNMaterial.LightingModel.physicallyBased.rawValue)
                        Text("Blinn").tag(SCNMaterial.LightingModel.blinn.rawValue)
                        Text("Lambert").tag(SCNMaterial.LightingModel.lambert.rawValue)
                        Text("无光照").tag(SCNMaterial.LightingModel.constant.rawValue)
                    }
                    if SceneQuery.isImageContents(m.diffuse.contents) {
                        LabeledContent("基础色", value: "贴图")
                        ColorPicker("贴图染色", selection: doc.binding(get: { Color(uiColor: (m.multiply.contents as? UIColor) ?? .white) },
                                                                    set: { m.multiply.contents = UIColor($0) }))
                    } else {
                        ColorPicker("基础色", selection: doc.binding(get: { Color(uiColor: (m.diffuse.contents as? UIColor) ?? .white) },
                                                                  set: { m.diffuse.contents = UIColor($0) }))
                    }
                    if !SceneQuery.isImageContents(m.metalness.contents) {
                        LabeledSlider(title: "金属度", value: doc.binding(get: { scalar(m.metalness.contents, fallback: 0) },
                                                                        set: { m.metalness.contents = NSNumber(value: $0) }), range: 0...1)
                    } else {
                        LabeledSlider(title: "金属度强度", value: doc.binding(get: { Double(m.metalness.intensity) },
                                                                          set: { m.metalness.intensity = CGFloat($0) }), range: 0...1)
                    }
                    if !SceneQuery.isImageContents(m.roughness.contents) {
                        LabeledSlider(title: "粗糙度", value: doc.binding(get: { scalar(m.roughness.contents, fallback: 0.5) },
                                                                        set: { m.roughness.contents = NSNumber(value: $0) }), range: 0...1)
                    } else {
                        LabeledSlider(title: "粗糙度强度", value: doc.binding(get: { Double(m.roughness.intensity) },
                                                                          set: { m.roughness.intensity = CGFloat($0) }), range: 0...1)
                    }
                    ColorPicker("自发光", selection: doc.binding(get: { Color(uiColor: (m.emission.contents as? UIColor) ?? .black) },
                                                              set: { m.emission.contents = UIColor($0) }))
                    LabeledSlider(title: "不透明度", value: doc.binding(get: { Double(m.transparency) },
                                                                      set: { m.transparency = CGFloat($0) }), range: 0...1)
                    Toggle("双面", isOn: doc.binding(get: { m.isDoubleSided }, set: { m.isDoubleSided = $0 }))
                }
            }
        }
    }

    private func scalar(_ contents: Any?, fallback: Double) -> Double {
        if let n = contents as? NSNumber { return n.doubleValue }
        if let c = contents as? UIColor {
            var w: CGFloat = 0, a: CGFloat = 0
            c.getWhite(&w, alpha: &a)
            return Double(w)
        }
        return fallback
    }
}

// MARK: - 骨骼

struct SkeletonPanel: View {
    @Bindable var doc: SceneDocument

    var body: some View {
        if doc.bones.isEmpty {
            ContentUnavailableView("没有骨骼", systemImage: "figure.stand",
                                   description: Text("这个模型没有蒙皮骨骼。GLB / glTF / USDZ / SCN 可以携带骨骼。"))
        } else {
            List {
                Section {
                    Toggle("显示骨骼", systemImage: "point.3.connected.trianglepath.dotted", isOn: $doc.showBones)
                    if let bone = doc.selectedBone {
                        poseEditor(bone)
                    }
                    Button("重置为绑定姿态", systemImage: "arrow.counterclockwise") { doc.resetPose() }
                } footer: {
                    Text("\(doc.bones.count) 根骨骼。选中骨骼后可以拖动滑杆摆姿势；播放动画时会被动画覆盖。")
                }
                Section("层级") {
                    OutlineGroup(doc.boneTree, children: \.children) { item in
                        HStack {
                            Image(systemName: doc.selectedBone === item.node ? "circle.inset.filled" : "circle")
                                .foregroundStyle(doc.selectedBone === item.node ? Color.orange : Color.secondary)
                            Text(item.name).lineLimit(1)
                        }
                        .contentShape(.rect)
                        .onTapGesture {
                            doc.selectedBone = item.node
                            if !doc.showBones { doc.showBones = true }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func poseEditor(_ bone: SCNNode) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(bone.name ?? "骨骼").font(.headline)
            ForEach(0..<3, id: \.self) { axis in
                LabeledSlider(title: ["俯仰 X", "偏航 Y", "翻滚 Z"][axis],
                              value: doc.binding(get: { Double(doc.poseOffset(bone)[axis]) },
                                                 set: { v in
                                                     var d = doc.poseOffset(bone)
                                                     d[axis] = Float(v)
                                                     doc.setPoseOffset(bone, d)
                                                 }),
                              range: -180...180, format: "%.0f°")
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 动画

struct AnimationPanel: View {
    @Bindable var doc: SceneDocument
    @State private var playing: String?
    @State private var paused = false
    @State private var speed = 1.0
    @State private var loop = true

    var body: some View {
        if doc.clips.isEmpty {
            ContentUnavailableView("没有动画", systemImage: "play.slash",
                                   description: Text("这个模型没有动画片段。"))
        } else {
            List {
                Section {
                    LabeledSlider(title: "速度", value: $speed, range: 0.1...3, format: "%.1f×")
                        .onChange(of: speed) { clip(playing)?.setSpeed(speed) }
                    Toggle("循环", isOn: $loop)
                }
                Section("片段") {
                    ForEach(doc.clips) { clip in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(clip.name)
                                Text(String(format: "%.2f 秒 · %d 条轨道", clip.duration, clip.players.count))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if playing == clip.id {
                                Button { paused.toggle(); clip.setPaused(paused) } label: {
                                    Image(systemName: paused ? "play.fill" : "pause.fill")
                                }
                                .buttonStyle(.glass)
                                Button { clip.stop(); playing = nil } label: {
                                    Image(systemName: "stop.fill")
                                }
                                .buttonStyle(.glass)
                            } else {
                                Button {
                                    doc.clips.forEach { $0.stop() }
                                    clip.play(speed: speed, loop: loop)
                                    playing = clip.id
                                    paused = false
                                } label: {
                                    Image(systemName: "play.fill")
                                }
                                .buttonStyle(.glassProminent)
                            }
                        }
                    }
                }
            }
        }
    }

    private func clip(_ id: String?) -> AnimationClip? {
        doc.clips.first { $0.id == id }
    }
}

// MARK: - AI 优化

struct OptimizePanel: View {
    @Bindable var doc: SceneDocument
    let profile: TargetProfile
    @AppStorage("claudeModel") private var claudeModel = ClaudeService.models[0].id
    @State private var goal = ""
    @State private var plan: AIPlan?
    @State private var actions: [OptimizationAction] = []
    @State private var thinking = false
    @State private var error: String?
    @State private var log: [String] = []
    @State private var beforeScore: Int?

    var body: some View {
        List {
            if let r = doc.report {
                Section {
                    HStack(spacing: 16) {
                        ScoreRing(score: r.score, size: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("当前评分 · \(profile.title)").font(.headline)
                            if let before = beforeScore {
                                Text("优化前 \(before) → 现在 \(r.score)").font(.subheadline).foregroundStyle(.secondary)
                            } else {
                                Text("\(r.issues.filter { $0.severity != .info }.count) 个需要关注的问题")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Section {
                TextField("优化目标（可选），例如：手游角色，三角面 3 万以内，保留全部动画", text: $goal, axis: .vertical)
                    .lineLimit(1...4)
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button { Task { await askClaude() } } label: {
                            Label(thinking ? "分析中…" : "Claude 分析", systemImage: "sparkles")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(thinking || doc.report == nil)

                        Button { useLocal() } label: {
                            Label("本地规则", systemImage: "wand.and.stars")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                        .disabled(thinking || doc.report == nil)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } footer: {
                Text("Claude 只会收到面数、贴图尺寸、骨骼数等统计数据，不上传模型文件。")
            }

            if let error {
                Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            }

            if let plan {
                Section {
                    Text(plan.summary)
                    LabeledContent("预计评分", value: "\(plan.score)")
                    LabeledContent("来源", value: plan.modelUsed)
                } header: { Text("方案") }

                Section("动作（可调整后执行）") {
                    if actions.isEmpty { Text("不需要优化。").foregroundStyle(.secondary) }
                    ForEach($actions) { $action in
                        ActionRow(action: $action)
                    }
                    if !actions.isEmpty {
                        Button {
                            beforeScore = beforeScore ?? doc.report?.score
                            log = doc.apply(actions)
                            self.plan = nil
                        } label: {
                            Label("执行已勾选的 \(actions.filter(\.enabled).count) 项", systemImage: "bolt.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(!actions.contains(where: \.enabled))
                    }
                }
            }

            if !log.isEmpty {
                Section("执行结果") {
                    ForEach(log, id: \.self) { Label($0, systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    Text("确认效果后点右上角「保存」。不满意可以在「更多」里还原。").font(.footnote).foregroundStyle(.secondary)
                }
            }

            Section("手动优化") {
                ForEach(OptimizationKind.allCases) { kind in
                    Button {
                        actions = [OptimizationAction(kind: kind, value: kind.defaultValue, reason: "手动添加")]
                        plan = AIPlan(summary: "手动执行「\(kind.title)」，可调整参数后执行。", score: doc.report?.score ?? 0,
                                      actions: actions, modelUsed: "手动")
                    } label: {
                        Label(kind.title, systemImage: kind.icon)
                    }
                }
            }
        }
    }

    private func useLocal() {
        guard let report = doc.report else { return }
        error = nil
        let p = LocalAdvisor.plan(report: report, profile: profile)
        plan = p
        actions = p.actions
    }

    private func askClaude() async {
        guard let report = doc.report else { return }
        thinking = true
        error = nil
        defer { thinking = false }
        do {
            let p = try await ClaudeService.plan(report: report, profile: profile, goal: goal, model: claudeModel)
            plan = p
            actions = p.actions
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct ActionRow: View {
    @Binding var action: OptimizationAction

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $action.enabled) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.kind.title).font(.subheadline.weight(.semibold))
                        Text(action.reason).font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: action.kind.icon)
                }
            }
            if let range = action.kind.valueRange, action.enabled {
                HStack {
                    Slider(value: $action.value, in: range)
                    Text(action.kind.describe(action.value))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 110, alignment: .trailing)
                }
            }
        }
    }
}

// MARK: - 导出

struct ExportPanel: View {
    @Bindable var doc: SceneDocument
    @State private var format: ExportFormat = .usdz
    @State private var exported: URL?
    @State private var error: String?
    @State private var working = false

    var body: some View {
        Form {
            Section {
                Picker("格式", selection: $format) {
                    ForEach(ExportFormat.allCases.filter(\.isAvailable)) { f in
                        Text(f.displayName).tag(f)
                    }
                }
                .onChange(of: format) { exported = nil }
                Text(format.detail).font(.footnote).foregroundStyle(.secondary)
                if !format.keepsSkeleton && !doc.bones.isEmpty {
                    Label("这个格式不保留骨骼和动画，只导出当前姿态的网格。", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            Section {
                Button {
                    export()
                } label: {
                    Label(working ? "导出中…" : "生成 \(format.displayName)", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .disabled(working)
                .listRowBackground(Color.clear)

                if let exported {
                    ShareLink(item: exported) {
                        Label("分享 \(exported.lastPathComponent)（\(ModelStorage.fileSize(exported).fileSizeText)）",
                              systemImage: "square.and.arrow.up")
                    }
                }
                ShareLink(item: ModelStorage.originalURL(for: doc.record)) {
                    Label("分享原始文件", systemImage: "doc")
                }
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
    }

    private func export() {
        guard let scene = doc.scene else { return }
        working = true
        defer { working = false }
        do {
            exported = try SceneExporter.export(scene, name: doc.record.name, format: format)
            error = nil
            doc.refreshBoneOverlay()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
