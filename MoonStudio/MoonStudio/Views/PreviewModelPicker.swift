import SwiftUI
import SwiftData

/// 选一个资料库里的人形模型，在招式编辑器里同步预览。
struct PreviewModelPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \ModelRecord.updatedAt, order: .reverse) private var records: [ModelRecord]
    let current: PreviewModelRef?
    let onPick: (PreviewModelRef?) -> Void

    private var rigged: [ModelRecord] { records.filter { $0.boneCount > 0 } }
    private var others: [ModelRecord] { records.filter { $0.boneCount == 0 } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onPick(nil)
                        dismiss()
                    } label: {
                        Label("只用人偶", systemImage: "figure.stand")
                    }
                    .foregroundStyle(current == nil ? Color.accentColor : .primary)
                } footer: {
                    Text("招式会实时套到模型的骨骼上（支持 Mixamo、Tripo 自动绑骨、AccuRIG、VRM、Blender 命名）。看到的效果和 Moon Action 里给角色换上这个模型时一致。")
                }
                if !rigged.isEmpty {
                    Section("带骨骼的模型") {
                        ForEach(rigged) { r in row(r, enabled: true) }
                    }
                }
                if !others.isEmpty {
                    Section {
                        ForEach(others) { r in row(r, enabled: false) }
                    } header: {
                        Text("没有骨骼")
                    } footer: {
                        Text("先用 Tripo 的自动绑骨，或 Mixamo / AccuRIG 绑定骨骼后再导入。")
                    }
                }
                if records.isEmpty {
                    ContentUnavailableView("资料库是空的", systemImage: "cube.transparent",
                                           description: Text("先在「资料库」导入一个人形模型（GLB / FBX / zip）。"))
                }
            }
            .navigationTitle("在模型上预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }

    private func row(_ r: ModelRecord, enabled: Bool) -> some View {
        Button {
            onPick(PreviewModelRef(record: r))
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Group {
                    if let data = r.thumbnail, let img = UIImage(data: data) {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else {
                        Image(systemName: "cube").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(.rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.name).foregroundStyle(.primary).lineLimit(1)
                    Text(enabled ? "\(r.boneCount) 根骨骼 · \(r.animationCount) 段动画" : (r.format?.rawValue.uppercased() ?? r.formatRaw))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if current?.id == r.id { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
        }
        .disabled(!enabled)
    }
}
