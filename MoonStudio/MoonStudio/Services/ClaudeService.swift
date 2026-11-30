import Foundation
import Security

/// API Key 存在钥匙串里，不进 UserDefaults。
enum KeychainStore {
    private static let service = "com.moonmodel.studio"

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String, for account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

struct AIPlan {
    var summary: String
    var score: Int
    var actions: [OptimizationAction]
    var modelUsed: String
}

enum ClaudeError: LocalizedError {
    case missingKey
    case http(Int, String)
    case refusal(String)
    case truncated
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .missingKey: return "请先在「设置」里填写 Anthropic API Key。"
        case .http(let code, let message): return "Claude API 错误 \(code)：\(message)"
        case .refusal(let detail): return "Claude 拒绝了这次请求。\(detail)"
        case .truncated: return "回复被截断，请重试。"
        case .badResponse(let detail): return "无法解析 Claude 的回复：\(detail)"
        }
    }
}

/// 把模型体检报告发给 Claude，拿回结构化的优化方案。
/// 只发送统计数据（面数、贴图尺寸、骨骼数等），不上传模型文件。
enum ClaudeService {
    static let keychainAccount = "anthropic-api-key"
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    static let models: [(id: String, title: String)] = [
        ("claude-opus-5-5", "Claude Opus 5.5（推荐）"),
        ("claude-sonnet-5-5", "Claude Sonnet 5.5（更快）"),
        ("claude-haiku-5-5", "Claude Haiku 5.5（最省）"),
    ]

    /// 支持服务端拒答回退的模型（Haiku 不支持）。
    private static let fallbackModels: Set<String> = ["claude-opus-5-5", "claude-sonnet-5-5"]

    private static let systemPrompt = """
    你是资深的实时 3D 技术美术，负责为 iOS 应用（SceneKit / RealityKit / AR Quick Look）优化 3D 模型。
    你会收到一份模型体检报告（JSON），以及用户的优化目标。请给出一份可以直接执行的优化方案。

    只能使用下面这些动作，value 的含义如下：
    - downscale_textures：value = 贴图最长边像素上限（如 1024、2048）
    - compress_textures：value = JPEG 质量 0.4–0.95，只作用于不透明贴图
    - merge_duplicate_materials：合并完全相同的材质，value 填 0
    - remove_empty_nodes：删除没有网格/灯光/相机/动画的空节点，骨骼不受影响，value 填 0
    - decimate_static_meshes：value = 静态网格保留的三角面比例 0.05–0.95；蒙皮网格不会被减面
    - normalize_scale：value = 目标高度（米），仅在尺寸明显不合理时使用
    - ground_and_center：把模型底部放到 y=0 并水平居中，value 填 0

    原则：
    - 只提出报告数据能支持的动作；预算内的指标不要动。
    - 骨骼、蒙皮和动画是资产的核心，任何动作都不能破坏它们。
    - 减面比例要保守：除非严重超预算，否则不低于 0.3。
    - reason 用简体中文写一句话，说明依据的数据。summary 用简体中文，2–4 句。
    - score 是你预计优化后的 0–100 分。
    """

    private static var schema: [String: Any] {
        [
            "type": "object",
            "properties": [
                "summary": ["type": "string"],
                "score": ["type": "integer"],
                "actions": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "type": ["type": "string", "enum": OptimizationKind.allCases.map(\.rawValue)] as [String: Any],
                            "value": ["type": "number"],
                            "reason": ["type": "string"],
                        ] as [String: Any],
                        "required": ["type", "value", "reason"],
                        "additionalProperties": false,
                    ] as [String: Any],
                ] as [String: Any],
            ] as [String: Any],
            "required": ["summary", "score", "actions"],
            "additionalProperties": false,
        ]
    }

    private struct PlanDTO: Decodable {
        struct Action: Decodable { let type: String; let value: Double; let reason: String }
        let summary: String
        let score: Int
        let actions: [Action]
    }

    static func plan(report: ModelReport, profile: TargetProfile, goal: String, model: String) async throws -> AIPlan {
        guard let apiKey = KeychainStore.get(keychainAccount), !apiKey.isEmpty else { throw ClaudeError.missingKey }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let reportJSON = String(data: try encoder.encode(report), encoding: .utf8) ?? "{}"
        let userText = """
        目标平台：\(profile.title)（三角面预算 \(profile.triangleBudget)，贴图上限 \(profile.textureMax)px，Draw Call 预算 \(profile.drawCallBudget)，骨骼预算 \(profile.boneBudget)）
        用户目标：\(goal.isEmpty ? "按目标平台做常规优化" : goal)

        <model_report>
        \(reportJSON)
        </model_report>
        """

        var body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": systemPrompt,
            "output_config": [
                "effort": "medium",
                "format": ["type": "json_schema", "schema": schema] as [String: Any],
            ] as [String: Any],
            "messages": [["role": "user", "content": userText]],
        ]

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        if fallbackModels.contains(model) {
            body["fallbacks"] = "default"
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]

        guard status == 200 else {
            let message = (json["error"] as? [String: Any])?["message"] as? String
                ?? String(data: data, encoding: .utf8) ?? ""
            throw ClaudeError.http(status, message)
        }

        switch json["stop_reason"] as? String {
        case "refusal":
            let explanation = (json["stop_details"] as? [String: Any])?["explanation"] as? String ?? ""
            throw ClaudeError.refusal(explanation)
        case "max_tokens":
            throw ClaudeError.truncated
        default:
            break
        }

        let blocks = json["content"] as? [[String: Any]] ?? []
        guard let text = blocks.last(where: { $0["type"] as? String == "text" })?["text"] as? String,
              let textData = text.data(using: .utf8) else {
            throw ClaudeError.badResponse("没有文本内容")
        }
        let dto: PlanDTO
        do {
            dto = try JSONDecoder().decode(PlanDTO.self, from: textData)
        } catch {
            throw ClaudeError.badResponse(error.localizedDescription)
        }

        let actions = dto.actions.compactMap { a -> OptimizationAction? in
            guard let kind = OptimizationKind(rawValue: a.type) else { return nil }
            var value = a.value
            if let range = kind.valueRange { value = min(max(value, range.lowerBound), range.upperBound) }
            return OptimizationAction(kind: kind, value: value, reason: a.reason)
        }
        return AIPlan(summary: dto.summary, score: dto.score, actions: actions,
                      modelUsed: json["model"] as? String ?? model)
    }
}

/// 离线规则引擎：没有 API Key 时也能给出方案。
enum LocalAdvisor {
    static func plan(report r: ModelReport, profile: TargetProfile) -> AIPlan {
        var actions: [OptimizationAction] = []
        if r.emptyNodes > 0 {
            actions.append(.init(kind: .removeEmptyNodes, value: 0, reason: "有 \(r.emptyNodes) 个空节点"))
        }
        if r.duplicateMaterials > 0 {
            actions.append(.init(kind: .mergeDuplicateMaterials, value: 0, reason: "\(r.duplicateMaterials) 个重复材质，可减少 Draw Call"))
        }
        if r.triangles > profile.triangleBudget && r.staticMeshTriangles > 0 {
            let skinned = r.triangles - r.staticMeshTriangles
            let room = max(Double(profile.triangleBudget - skinned), Double(r.staticMeshTriangles) * 0.3)
            let ratio = min(0.95, max(0.3, room / Double(r.staticMeshTriangles)))
            actions.append(.init(kind: .decimateStaticMeshes, value: (ratio * 100).rounded() / 100,
                                 reason: "总面数 \(r.triangles.formatted()) 超出预算 \(profile.triangleBudget.formatted())"))
        }
        if r.oversizedTextures > 0 || r.textureMemoryMB > profile.textureMemoryBudgetMB {
            let edge = r.textureMemoryMB > profile.textureMemoryBudgetMB * 2 ? profile.textureMax / 2 : profile.textureMax
            actions.append(.init(kind: .downscaleTextures, value: Double(edge),
                                 reason: "最大贴图 \(r.maxTextureSize)px，显存约 \(r.textureMemoryMB) MB"))
        }
        if r.textures > 0 && profile != .desktop {
            actions.append(.init(kind: .compressTextures, value: 0.85, reason: "减小导出文件体积", enabled: false))
        }
        let h = r.heightMeters
        if h > 0 && (h < 0.01 || h > 100) {
            actions.append(.init(kind: .normalizeScale, value: 1.7, reason: String(format: "当前高度 %.3f m，单位可能有误", h)))
        }
        if h > 0 && abs(r.minY) > max(0.05, h * 0.05) {
            actions.append(.init(kind: .groundAndCenter, value: 0, reason: String(format: "最低点 y = %.2f m", r.minY)))
        }
        let summary = actions.isEmpty
            ? "模型已满足\(profile.title)的预算，不需要优化。"
            : "本地规则找到 \(actions.count) 项可优化内容。接入 Claude 后可以按你的目标定制方案。"
        return AIPlan(summary: summary, score: min(100, r.score + actions.count * 6), actions: actions, modelUsed: "本地规则")
    }
}
