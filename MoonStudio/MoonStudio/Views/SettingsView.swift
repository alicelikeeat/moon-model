import SwiftUI

struct SettingsView: View {
    @AppStorage("targetProfile") private var profileRaw = TargetProfile.mobile.rawValue
    @AppStorage("claudeModel") private var claudeModel = ClaudeService.models[0].id
    @State private var apiKey = KeychainStore.get(ClaudeService.keychainAccount) ?? ""
    @State private var saved = false

    private var profile: TargetProfile { TargetProfile(rawValue: profileRaw) ?? .mobile }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("目标平台", selection: $profileRaw) {
                        ForEach(TargetProfile.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    LabeledContent("三角面预算", value: profile.triangleBudget.formatted())
                    LabeledContent("贴图上限", value: "\(profile.textureMax) px")
                    LabeledContent("Draw Call", value: "\(profile.drawCallBudget)")
                    LabeledContent("骨骼 / 影响数", value: "\(profile.boneBudget) / \(profile.maxInfluences)")
                } header: {
                    Text("优化预算")
                } footer: {
                    Text("体检评分和优化方案都按这里的预算计算。")
                }

                Section {
                    SecureField("sk-ant-…", text: $apiKey)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button(saved ? "已保存到钥匙串" : "保存 API Key") {
                        KeychainStore.set(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), for: ClaudeService.keychainAccount)
                        saved = true
                    }
                    .disabled(apiKey.isEmpty)
                    Picker("模型", selection: $claudeModel) {
                        ForEach(ClaudeService.models, id: \.id) { Text($0.title).tag($0.id) }
                    }
                } header: {
                    Text("Claude AI")
                } footer: {
                    Text("API Key 只保存在本机钥匙串。到 console.anthropic.com 创建。不填也能用离线的本地规则优化。")
                }

                Section("支持的格式") {
                    LabeledContent("导入", value: ModelFormat.allExtensions)
                    LabeledContent("骨骼 / 动画", value: "GLB · glTF · FBX · USDZ · USD · SCN")
                    LabeledContent("导出", value: ExportFormat.allCases.filter(\.isAvailable).map(\.displayName).joined(separator: " · "))
                    Text("支持 Tripo 等工具导出的 Draco / Meshopt / WebP 压缩 GLB，以及 FBX 和包含贴图的 ZIP。DAE、BLEND 请先导出为 GLB 或 FBX。USDZ 导出暂时关闭（系统库问题），编辑结果以 SCN 完整保存。")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section {
                    LabeledContent("版本", value: "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-")（build \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "-")）")
                }
            }
            .navigationTitle("设置")
            .onChange(of: apiKey) { saved = false }
        }
    }
}
