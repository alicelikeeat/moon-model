import SwiftUI
import simd

/// 打击动作编辑器：视口 + 工具 + 时间轴 + 属性面板。
struct MoveEditorView: View {
    @State private var model: MoveEditorModel
    @State private var showInspector = true
    @State private var exportURL: URL?
    @State private var error: String?
    @State private var showModelPicker = false
    var onSaved: () -> Void = {}

    /// - Parameters:
    ///   - preview: 打开时就在这个模型上预览（从模型详情页进入时）
    init(move: MAMove, preview: PreviewModelRef? = nil, previewMode: MoveEditorModel.PreviewMode = .overlay,
         onSaved: @escaping () -> Void = {}) {
        let m = MoveEditorModel(move: move)
        if let preview {
            m.previewModel = preview
            m.previewMode = previewMode
        }
        _model = State(initialValue: m)
        self.onSaved = onSaved
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                MoveCanvas(model: model)
                    .ignoresSafeArea(edges: .horizontal)
                toolColumn.padding(10)
                previewBar
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
                    .padding(10)
            }
            MoveTimeline(model: model)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            if showInspector {
                MoveInspector(model: model)
                    .frame(height: 260)
                    .transition(.move(edge: .bottom))
            }
        }
        .background(Color(red: 0.07, green: 0.08, blue: 0.11))
        .navigationTitle(model.move.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("撤销", systemImage: "arrow.uturn.backward") { model.undo() }.disabled(!model.canUndo)
                Button("重做", systemImage: "arrow.uturn.forward") { model.redo() }.disabled(!model.canRedo)
                Menu {
                    Button("保存", systemImage: "square.and.arrow.down") { save() }
                    Button("导出给 Moon Action", systemImage: "square.and.arrow.up") { export() }
                    Divider()
                    Button("左右镜像", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { model.mirror() }
                    Toggle("显示靶子", systemImage: "figure.stand", isOn: $model.showDummy)
                    Toggle("预览打击感（游戏同款）", systemImage: "bolt", isOn: $model.juice)
                } label: {
                    Label("更多", systemImage: "ellipsis.circle")
                }
            }
        }
        .sheet(item: Binding(get: { exportURL.map(ExportItem.init) }, set: { exportURL = $0?.url })) { item in
            VStack(spacing: 16) {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 44)).foregroundStyle(.green)
                Text("已生成 \(item.url.lastPathComponent)").font(.headline)
                Text("在分享菜单里选择「Moon Action」，或存到「文件」后在 Moon Action 的「模型鉴赏 › 自定义」里导入。")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                ShareLink(item: item.url) { Label("分享", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent)
            }
            .padding(24)
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $showModelPicker) {
            PreviewModelPicker(current: model.previewModel) { ref in
                model.previewModel = ref
                if ref != nil, model.previewMode == .mannequin { model.previewMode = .overlay }
                if ref == nil { model.previewMode = .mannequin }
                model.revision += 1
            }
            .presentationDetents([.medium, .large])
        }
        .alert("无法在模型上预览", isPresented: Binding(get: { model.previewError != nil }, set: { if !$0 { model.previewError = nil } })) {
            Button("好", role: .cancel) { model.previewError = nil }
        } message: { Text(model.previewError ?? "") }
        .alert("无法导出", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
        .overlay(alignment: .top) {
            if let message = model.statusMessage {
                Text(message)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .task {
                        try? await Task.sleep(for: .seconds(1.5))
                        model.statusMessage = nil
                    }
            }
        }
        .animation(.snappy, value: showInspector)
    }

    private struct ExportItem: Identifiable {
        let url: URL
        var id: String { url.path }
    }

    /// 右上角：预览模型 + 显示模式。
    private var previewBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                if model.previewLoading {
                    ProgressView().controlSize(.small).frame(width: 42, height: 42)
                        .glassEffect(.regular, in: .circle)
                } else if model.previewModel != nil {
                    Menu {
                        Picker("显示", selection: $model.previewMode) {
                            ForEach(MoveEditorModel.PreviewMode.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                        }
                        if model.previewMapped < MAJoint.allCases.count {
                            Text("模型匹配到 \(model.previewMapped)/\(MAJoint.allCases.count) 个关节")
                        }
                    } label: {
                        Image(systemName: model.previewMode.icon).font(.system(size: 16, weight: .semibold)).frame(width: 42, height: 42)
                    }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("显示方式")
                }
                Button {
                    showModelPicker = true
                } label: {
                    Label(model.previewModel?.name ?? "在模型上看", systemImage: "person.crop.square")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(height: 42)
                }
                .buttonStyle(.plain)
                .glassEffect(model.previewModel != nil ? .regular.tint(.accentColor.opacity(0.5)).interactive() : .regular.interactive(),
                             in: .capsule)
            }
        }
    }

    private var toolColumn: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                ForEach(MoveEditorModel.PoseTool.allCases) { tool in
                    Button {
                        model.tool = tool
                        model.revision += 1
                    } label: {
                        Image(systemName: tool.icon).font(.system(size: 16, weight: .semibold)).frame(width: 42, height: 42)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(model.tool == tool ? .regular.tint(.accentColor.opacity(0.6)).interactive() : .regular.interactive(), in: .circle)
                    .accessibilityLabel(tool.title)
                }
                Menu {
                    Picker("锁定轴", selection: $model.axis) {
                        ForEach(AxisLock.allCases) { Text($0.title).tag($0) }
                    }
                } label: {
                    Text(model.axis == .free ? "轴" : model.axis.title)
                        .font(.system(size: 14, weight: .bold, design: .rounded)).frame(width: 42, height: 42)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                Button {
                    showInspector.toggle()
                } label: {
                    Image(systemName: showInspector ? "rectangle.bottomthird.inset.filled" : "rectangle").frame(width: 42, height: 42)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
            }
        }
    }

    private func save() {
        do {
            try model.save()
            onSaved()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func export() {
        do {
            try model.save()
            onSaved()
            exportURL = try MoveLibrary.exportMove(model.move)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// 时间轴：关键帧（菱形，可拖动）、命中帧（红线）、播放头（可拖动）、收势区（灰色）。
struct MoveTimeline: View {
    @Bindable var model: MoveEditorModel
    @State private var draggingKey: Int?

    var body: some View {
        let total = model.totalDuration
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Button { model.isPlaying ? model.pause() : model.play() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").frame(width: 36, height: 36)
                }
                .buttonStyle(.glassProminent)
                Menu {
                    Picker("速度", selection: $model.speed) {
                        Text("1×").tag(1.0); Text("0.5×").tag(0.5); Text("0.25×").tag(0.25); Text("0.1×").tag(0.1)
                    }
                    Toggle("循环", isOn: $model.loopPlayback)
                } label: {
                    Text(model.speed == 1 ? "1×" : "\(model.speed, specifier: "%g")×").font(.footnote.monospacedDigit()).frame(minWidth: 36, minHeight: 36)
                }
                .glassEffect(.regular.interactive(), in: .capsule)
                Text(String(format: "%.2f s", model.playhead)).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button { model.addKey() } label: { Image(systemName: "plus.diamond") }
                    .buttonStyle(.glass).accessibilityLabel("添加关键帧")
                Button { model.duplicateKey() } label: { Image(systemName: "plus.square.on.square") }
                    .buttonStyle(.glass).disabled(model.selectedKey == nil).accessibilityLabel("复制关键帧")
                Button(role: .destructive) { model.deleteKey() } label: { Image(systemName: "trash") }
                    .buttonStyle(.glass).disabled(model.selectedKey == nil || model.move.keys.count < 2).accessibilityLabel("删除关键帧")
            }
            GeometryReader { geo in
                let w = geo.size.width
                let x = { (t: Double) -> CGFloat in CGFloat(t / total) * w }
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06))
                    // 收势区
                    let end = model.move.duration
                    Rectangle().fill(Color.white.opacity(0.05))
                        .frame(width: max(0, w - x(end)))
                        .offset(x: x(end))
                    // 命中帧
                    if model.move.impact > 0 {
                        Rectangle().fill(Color.red).frame(width: 2).offset(x: x(model.move.impact) - 1)
                        Image(systemName: "burst.fill").font(.system(size: 10)).foregroundStyle(.red)
                            .offset(x: x(model.move.impact) - 5, y: -16)
                    }
                    // 关键帧
                    ForEach(Array(model.move.keys.enumerated()), id: \.element.id) { i, key in
                        Image(systemName: "diamond.fill")
                            .font(.system(size: model.selectedKey == i ? 20 : 15))
                            .foregroundStyle(model.selectedKey == i ? Color.orange : (key.ease == .snap ? Color.yellow : Color.cyan))
                            .frame(width: 30, height: 40)
                            .contentShape(.rect)
                            .offset(x: x(key.t) - 15)
                            .gesture(DragGesture(minimumDistance: 4)
                                .onChanged { v in
                                    if draggingKey == nil { draggingKey = i; model.selectKey(i) }
                                    model.moveKey(i, to: Double(v.location.x / w) * total)
                                }
                                .onEnded { _ in draggingKey = nil })
                            .onTapGesture { model.selectKey(i) }
                    }
                    // 播放头
                    Rectangle().fill(Color.white).frame(width: 1.5).offset(x: x(model.playhead))
                }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    guard draggingKey == nil else { return }
                    model.isPlaying = false
                    model.selectedKey = nil
                    model.playhead = min(total, max(0, Double(v.location.x / w) * total))
                    model.revision += 1
                })
            }
            .frame(height: 40)
        }
    }
}

/// 属性面板：关节 / 身体 / 招式。
struct MoveInspector: View {
    @Bindable var model: MoveEditorModel
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("关键帧").tag(0)
                Text("身体").tag(1)
                Text("招式").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.top, 8)
            Form {
                switch tab {
                case 0: keySection
                case 1: bodySection
                default: moveSection
                }
            }
            .scrollContentBackground(.hidden)
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
    }

    private func degrees(_ v: Float) -> Double { Double(v) * 180 / .pi }

    @ViewBuilder private var keySection: some View {
        if let k = model.selectedKey, k < model.move.keys.count {
            let _ = model.revision
            Section {
                LabeledContent("时间", value: String(format: "%.2f s", model.move.keys[k].t))
                Picker("缓动", selection: Binding(get: { model.move.keys[k].ease }, set: { model.setEase($0) })) {
                    ForEach(MAEase.allCases) { Text($0.title).tag($0) }
                }
                Button(abs(model.move.impact - model.move.keys[k].t) < 1e-6 ? "✓ 这是命中帧" : "设为命中帧（爆发）",
                       systemImage: "burst") { model.setImpactToSelected() }
                Button("这一帧恢复站姿", systemImage: "figure.stand") { model.resetKeyToStance() }
            }
            if let j = model.selectedJoint {
                Section {
                    let v = model.effective(j, key: k)
                    angleSlider("俯仰 X", v.x, j.xRange) { var n = v; n.x = $0; model.setJoint(j, n) }
                    angleSlider("偏航 Y", v.y, -3.1...3.1) { var n = v; n.y = $0; model.setJoint(j, n) }
                    angleSlider("翻滚 Z", v.z, -3.1...3.1) { var n = v; n.z = $0; model.setJoint(j, n) }
                    if model.move.keys[k].pose[j] != nil {
                        Button("沿用上一帧（清除这一帧的设置）", systemImage: "arrow.uturn.left") { model.clearJoint(j) }
                    }
                } header: {
                    Text(j.title)
                }
            } else {
                Text("点人偶上的关节球选中关节，单指拖动直接摆姿势。双指平移 / 缩放视角。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } else {
            Text("在时间轴上点一个关键帧（菱形）开始编辑，或在播放头位置添加关键帧。").font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var bodySection: some View {
        if let k = model.selectedKey, k < model.move.keys.count {
            let _ = model.revision
            let b = model.effectiveBody(key: k)
            let r = model.effectiveRot(key: k)
            Section("身体位移（米）") {
                meterSlider("左右", b.x) { var n = b; n.x = $0; model.setBody(n) }
                meterSlider("上下（跳起 / 下沉）", b.y) { var n = b; n.y = $0; model.setBody(n) }
                meterSlider("前后（冲刺）", b.z) { var n = b; n.z = $0; model.setBody(n) }
            }
            Section("身体旋转") {
                angleSlider("前倾 / 后仰", r.x, -6.3...6.3) { var n = r; n.x = $0; model.setRot(n) }
                angleSlider("转身", r.y, -12.6...12.6) { var n = r; n.y = $0; model.setRot(n) }
                angleSlider("侧翻", r.z, -6.3...6.3) { var n = r; n.z = $0; model.setRot(n) }
            }
        } else {
            Text("先在时间轴上选中一个关键帧。").font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var moveSection: some View {
        let _ = model.revision
        Section {
            TextField("名称", text: Binding(get: { model.move.name }, set: { v in model.edit("名称", key: "name") { $0.name = v } }))
            TextField("ID（英文）", text: Binding(get: { model.move.id }, set: { v in model.edit("ID", key: "id") { $0.id = v } }))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Picker("类别", selection: Binding(get: { model.move.category }, set: { v in model.edit("类别") { $0.category = v } })) {
                ForEach(MACategory.allCases) { Text($0.title).tag($0) }
            }
        }
        Section("打击感") {
            Picker("受击反应", selection: Binding(get: { model.move.hitReact ?? .head }, set: { v in model.edit("受击反应") { $0.hitReact = v } })) {
                ForEach(MAHitReact.allCases) { Text($0.title).tag($0) }
            }
            optionalSlider("顿帧（秒）", model.move.hitStop.map(Float.init), default: 0.06, range: 0...0.3) { v in
                model.edit("顿帧", key: "hitStop") { $0.hitStop = v.map(Double.init) }
            }
            optionalSlider("震屏", model.move.shake, default: 0.04, range: 0...0.3) { v in
                model.edit("震屏", key: "shake") { $0.shake = v }
            }
            LabeledSlider(title: "收势时间（秒）", value: Binding(get: { model.move.blendOut },
                                                           set: { v in model.edit("收势", key: "blendOut") { $0.blendOut = v } }),
                          range: 0...1, format: "%.2f")
        }
        Section {
            Toggle("停在最后一帧（hold）", isOn: Binding(get: { model.move.hold }, set: { v in model.edit("hold") { $0.hold = v } }))
            Toggle("循环（loop）", isOn: Binding(get: { model.move.loop }, set: { v in model.edit("loop") { $0.loop = v } }))
        }
        Section {
            if let problem = model.move.validateMessage {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else {
                Label("格式检查通过，可以导入 Moon Action", systemImage: "checkmark.seal").foregroundStyle(.green)
            }
        }
    }

    private func angleSlider(_ title: String, _ value: Float, _ range: ClosedRange<Float>, set: @escaping (Float) -> Void) -> some View {
        LabeledSlider(title: title,
                      value: Binding(get: { Double(value) * 180 / .pi }, set: { set(Float($0 * .pi / 180)) }),
                      range: Double(range.lowerBound) * 180 / .pi...Double(range.upperBound) * 180 / .pi, format: "%.0f°")
    }

    private func meterSlider(_ title: String, _ value: Float, set: @escaping (Float) -> Void) -> some View {
        LabeledSlider(title: title, value: Binding(get: { Double(value) }, set: { set(Float($0)) }), range: -1.5...1.5, format: "%.2f")
    }

    @ViewBuilder
    private func optionalSlider(_ title: String, _ value: Float?, default def: Float, range: ClosedRange<Float>,
                                set: @escaping (Float?) -> Void) -> some View {
        Toggle(title + "（自定义）", isOn: Binding(get: { value != nil }, set: { set($0 ? def : nil) }))
        if let value {
            LabeledSlider(title: title, value: Binding(get: { Double(value) }, set: { set(Float($0)) }),
                          range: Double(range.lowerBound)...Double(range.upperBound), format: "%.3f")
        }
    }
}

extension MAMove {
    var validateMessage: String? {
        do { try validate(); return nil } catch { return error.localizedDescription }
    }
}
