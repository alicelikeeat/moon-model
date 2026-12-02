import SwiftUI

/// 模型详情页「招式」：在这个模型上播放任意招式；把模型自带的动画转成 Moon Action 招式。
struct ModelMovesPanel: View {
    let record: ModelRecord
    /// 打开招式编辑器（在这个模型上预览）
    let open: (MAMove) -> Void
    @State private var actor: ModelActor?
    @State private var loadError: String?
    @State private var loading = false
    @State private var converting: String?
    @State private var category: MACategory = .strike
    @State private var search = ""
    @State private var myMoves: [MAMove] = MoveLibrary.load()
    private let presets = MovePresets.moves

    var body: some View {
        List {
            Section {
                if loading {
                    HStack { ProgressView(); Text("正在识别骨骼…").foregroundStyle(.secondary) }
                } else if let loadError {
                    Label(loadError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
                } else if let actor {
                    Label("已绑定到 Moon Rig：\(actor.mappedJoints.count)/\(MAJoint.allCases.count) 个关节", systemImage: "checkmark.seal")
                        .foregroundStyle(.green)
                    if actor.mappedJoints.count < MAJoint.allCases.count {
                        let missing = MAJoint.allCases.filter { !actor.mappedJoints.contains($0) }.map(\.rawValue).joined(separator: ", ")
                        Text("未匹配：\(missing)（这些关节保持模型原姿势）").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("点任意招式，会打开招式编辑器并直接在这个模型上播放。可以切换「叠加 / 并排 / 只看模型」，边看模型边改关键帧。")
            }

            if let actor, !actor.clips.isEmpty {
                Section {
                    Picker("转成", selection: $category) {
                        ForEach([MACategory.strike, .finisher, .idle, .victory, .other]) { Text($0.title).tag($0) }
                    }
                    ForEach(actor.clips) { clip in
                        Button {
                            convert(clip, actor: actor)
                        } label: {
                            HStack {
                                Label(clip.name, systemImage: "film")
                                Spacer()
                                if converting == clip.id {
                                    ProgressView()
                                } else {
                                    Text(String(format: "%.2f s", clip.duration)).font(.caption).foregroundStyle(.secondary)
                                    Image(systemName: "arrow.right.circle")
                                }
                            }
                        }
                        .disabled(converting != nil)
                    }
                } header: {
                    Text("模型自带动画 → 招式")
                } footer: {
                    Text("逐帧读取骨骼，换算成 Moon Rig 的 10 个关节，自动找出命中帧并精简成关键帧（最长取前 3 秒）。转好后可以继续加力度、调节奏，再导出给 Moon Action。")
                }
            }

            if !myMoves.isEmpty {
                Section("我的招式") {
                    ForEach(filtered(myMoves), id: \.id) { m in moveRow(m, copy: false) }
                }
            }
            ForEach(MACategory.allCases) { cat in
                let items = filtered(presets.filter { $0.category == cat })
                if !items.isEmpty {
                    Section(cat.title + "（Moon Action 内置）") {
                        ForEach(items, id: \.id) { m in moveRow(m, copy: true) }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "搜索招式")
        .task { await load() }
    }

    private func filtered(_ moves: [MAMove]) -> [MAMove] {
        search.isEmpty ? moves : moves.filter { $0.name.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search) }
    }

    private func moveRow(_ m: MAMove, copy: Bool) -> some View {
        Button {
            var move = m
            if copy {
                move.id = m.id + "Custom"
                move.name = m.name + " 改"
            }
            open(move)
        } label: {
            HStack {
                Text(m.name).foregroundStyle(.primary)
                Spacer()
                if m.impact > 0 { Image(systemName: "burst.fill").foregroundStyle(.red).font(.caption) }
                Text(String(format: "%.2f s", m.duration)).font(.caption).foregroundStyle(.secondary)
                Image(systemName: "play.circle")
            }
        }
    }

    private func load() async {
        guard actor == nil, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            actor = try await ModelActor.load(url: ModelStorage.currentURL(for: record), name: record.name)
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func convert(_ clip: AnimationClip, actor: ModelActor) {
        converting = clip.id
        Task { @MainActor in
            defer { converting = nil }
            var o = ModelActor.ConversionOptions()
            o.category = category
            o.name = "\(record.name) · \(clip.name)"
            if let result = actor.makeMove(from: clip, options: o) {
                open(result.move)
            } else {
                loadError = "这段动画太短，或读不到骨骼的运动，无法转换。"
            }
        }
    }
}
