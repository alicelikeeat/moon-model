import Foundation
import simd

// Moon Action 招式格式 v1（docs/moonmove-format.md）。与 Moon Action 的 CustomMoves.swift 保持一致。

/// Moon Action 的 10 个关节（顺序与 Moon Action 的 Joint.allCases 相同）。
enum MAJoint: String, CaseIterable, Codable, Identifiable {
    case spine, head, shoulderL, elbowL, shoulderR, elbowR, hipL, kneeL, hipR, kneeR

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spine: return "躯干"
        case .head: return "头"
        case .shoulderL: return "左肩"
        case .elbowL: return "左肘"
        case .shoulderR: return "右肩"
        case .elbowR: return "右肘"
        case .hipL: return "左髋"
        case .kneeL: return "左膝"
        case .hipR: return "右髋"
        case .kneeR: return "右膝"
        }
    }

    /// 左右镜像对应的关节。
    var mirrored: MAJoint {
        switch self {
        case .shoulderL: return .shoulderR
        case .shoulderR: return .shoulderL
        case .elbowL: return .elbowR
        case .elbowR: return .elbowL
        case .hipL: return .hipR
        case .hipR: return .hipL
        case .kneeL: return .kneeR
        case .kneeR: return .kneeL
        default: return self
        }
    }

    /// Moon Action 对肘 / 膝的限位（Animator.juice 同样会夹紧）。
    var xRange: ClosedRange<Float> {
        switch self {
        case .elbowL, .elbowR: return -2.6...0
        case .kneeL, .kneeR: return 0...2.6
        default: return -3.1...3.1
        }
    }
}

enum MAEase: String, CaseIterable, Codable, Identifiable {
    case linear, inOut, out, inQuad, snap
    var id: String { rawValue }

    var title: String {
        switch self {
        case .linear: return "匀速"
        case .inOut: return "缓入缓出"
        case .out: return "减速"
        case .inQuad: return "加速"
        case .snap: return "爆发（打击）"
        }
    }

    /// 与 Moon Action Ease.f 完全相同。
    func f(_ x: Float) -> Float {
        let t = max(0, min(1, x))
        switch self {
        case .linear: return t
        case .inOut: return t * t * (3 - 2 * t)
        case .out: return 1 - (1 - t) * (1 - t)
        case .inQuad: return t * t
        case .snap: return 1 - pow(1 - t, 4)
        }
    }
}

enum MAHitReact: String, CaseIterable, Codable, Identifiable {
    case head, gut, spin, trip, slam, launch, blast
    var id: String { rawValue }
    var title: String {
        switch self {
        case .head: return "头部后仰"
        case .gut: return "腹部弯腰"
        case .spin: return "旋转"
        case .trip: return "绊倒"
        case .slam: return "砸地"
        case .launch: return "击飞"
        case .blast: return "冲击波"
        }
    }
}

enum MACategory: String, CaseIterable, Codable, Identifiable {
    case strike, finisher, shot, idle, victory, other
    var id: String { rawValue }
    var title: String {
        switch self {
        case .strike: return "打击"
        case .finisher: return "终结技"
        case .shot: return "射击"
        case .idle: return "待机"
        case .victory: return "胜利"
        case .other: return "其他"
        }
    }
    var needsImpact: Bool { self == .strike || self == .finisher }
}

struct MoveKeyFile: Codable, Equatable {
    var t: Double
    var ease: String?
    var pose: [String: [Float]]?
    var body: [Float]?
    var rot: [Float]?
}

struct MoveFile: Codable, Equatable, Identifiable {
    var format: String = MoveFile.formatID
    var version: Int = 1
    var id: String
    var name: String
    var category: String
    var impact: Double?
    var blendOut: Double?
    var hold: Bool?
    var loop: Bool?
    var hitReact: String?
    var hitStop: Double?
    var shake: Float?
    var keys: [MoveKeyFile]

    static let formatID = "moonaction.move"
}

struct MoveAssignment: Codable, Equatable {
    var fighters: [String]
    var strikes: [String]?
    var finishers: [String]?
}

struct MovePack: Codable, Equatable {
    var format: String = MovePack.formatID
    var version: Int = 1
    var name: String?
    var source: String?
    var stances: [String: [String: [Float]]]?
    var moves: [MoveFile]
    var assign: [MoveAssignment]?

    static let formatID = "moonaction.moves"
}

// MARK: - 编辑用的强类型模型

struct MAKey: Equatable, Identifiable {
    var id = UUID()
    var t: Double
    var ease: MAEase = .out
    var pose: [MAJoint: SIMD3<Float>] = [:]
    var body: SIMD3<Float>?
    var rot: SIMD3<Float>?

    static func == (a: MAKey, b: MAKey) -> Bool {
        a.t == b.t && a.ease == b.ease && a.pose == b.pose && a.body == b.body && a.rot == b.rot
    }
}

struct MAMove: Equatable {
    var id: String
    var name: String
    var category: MACategory
    var impact: Double = 0
    var blendOut: Double = 0.16
    var hold = false
    var loop = false
    var hitReact: MAHitReact? = .head
    var hitStop: Double?
    var shake: Float?
    var keys: [MAKey]

    var duration: Double { keys.last?.t ?? 0 }
}

enum MoveFileError: LocalizedError, Equatable {
    case invalid(String)
    var errorDescription: String? {
        if case .invalid(let reason) = self { return reason }
        return nil
    }
}

extension MAMove {
    init(file f: MoveFile) throws {
        guard f.format == MoveFile.formatID else { throw MoveFileError.invalid("不是招式文件（format = \(f.format)）") }
        guard f.version <= 1 else { throw MoveFileError.invalid("文件版本 \(f.version) 太新") }
        var keys: [MAKey] = []
        for k in f.keys {
            var pose: [MAJoint: SIMD3<Float>] = [:]
            for (name, v) in k.pose ?? [:] {
                guard let j = MAJoint(rawValue: name) else { throw MoveFileError.invalid("未知关节「\(name)」") }
                guard v.count == 3 else { throw MoveFileError.invalid("关节「\(name)」需要 3 个数值") }
                pose[j] = SIMD3(v[0], v[1], v[2])
            }
            func vec(_ a: [Float]?) throws -> SIMD3<Float>? {
                guard let a else { return nil }
                guard a.count == 3 else { throw MoveFileError.invalid("body / rot 需要 3 个数值") }
                return SIMD3(a[0], a[1], a[2])
            }
            guard let ease = MAEase(rawValue: k.ease ?? "out") else { throw MoveFileError.invalid("未知缓动「\(k.ease ?? "")」") }
            keys.append(MAKey(t: k.t, ease: ease, pose: pose, body: try vec(k.body), rot: try vec(k.rot)))
        }
        guard let category = MACategory(rawValue: f.category) else { throw MoveFileError.invalid("未知类别「\(f.category)」") }
        var react: MAHitReact? = nil
        if let r = f.hitReact {
            guard let v = MAHitReact(rawValue: r) else { throw MoveFileError.invalid("未知受击反应「\(r)」") }
            react = v
        }
        self.init(id: f.id, name: f.name, category: category, impact: f.impact ?? 0, blendOut: f.blendOut ?? 0.16,
                  hold: f.hold ?? false, loop: f.loop ?? false, hitReact: react, hitStop: f.hitStop, shake: f.shake, keys: keys)
        try validate()
    }

    /// 与 Moon Action 导入时的检查一致：通过这里的文件 Moon Action 一定能导入。
    func validate() throws {
        guard id.range(of: "^[A-Za-z0-9_-]{1,48}$", options: .regularExpression) != nil else {
            throw MoveFileError.invalid("招式 ID 只能用字母、数字、_ 和 -（1–48 个）")
        }
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw MoveFileError.invalid("请填写招式名称") }
        guard !keys.isEmpty, keys.count <= 64 else { throw MoveFileError.invalid("需要 1–64 个关键帧") }
        var last = 0.0
        for (i, k) in keys.enumerated() {
            guard k.t.isFinite, k.t > last, k.t <= 20 else { throw MoveFileError.invalid("第 \(i + 1) 帧的时间必须递增且在 0–20 秒内") }
            last = k.t
            for (j, v) in k.pose where !(v.x.isFinite && v.y.isFinite && v.z.isFinite) || simd_reduce_max(simd_abs(v)) > 7 {
                throw MoveFileError.invalid("第 \(i + 1) 帧「\(j.title)」的角度超出范围")
            }
            if let b = k.body, simd_reduce_max(simd_abs(b)) > 5 { throw MoveFileError.invalid("第 \(i + 1) 帧身体位移超出 ±5 m") }
            if let r = k.rot, simd_reduce_max(simd_abs(r)) > 26 { throw MoveFileError.invalid("第 \(i + 1) 帧身体旋转超出范围") }
        }
        if impact > 0, !keys.contains(where: { abs($0.t - impact) < 1e-6 }) {
            throw MoveFileError.invalid("命中帧必须落在某个关键帧上")
        }
        if category.needsImpact && impact <= 0 { throw MoveFileError.invalid("打击 / 终结技需要设置命中帧") }
        guard (0...2).contains(blendOut) else { throw MoveFileError.invalid("收招时间需在 0–2 秒") }
    }

    var file: MoveFile {
        func r(_ v: Float) -> Float { (v * 10_000).rounded() / 10_000 }
        func r(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }
        return MoveFile(
            id: id, name: name, category: category.rawValue,
            impact: impact > 0 ? r(impact) : nil, blendOut: r(blendOut),
            hold: hold ? true : nil, loop: loop ? true : nil,
            hitReact: category.needsImpact ? (hitReact ?? .head).rawValue : hitReact?.rawValue,
            hitStop: hitStop.map(r), shake: shake.map(r),
            keys: keys.map { k in
                var pose: [String: [Float]] = [:]
                for (j, v) in k.pose { pose[j.rawValue] = [r(v.x), r(v.y), r(v.z)] }
                return MoveKeyFile(t: r(k.t), ease: k.ease.rawValue, pose: pose.isEmpty ? nil : pose,
                                   body: k.body.map { [r($0.x), r($0.y), r($0.z)] }, rot: k.rot.map { [r($0.x), r($0.y), r($0.z)] })
            })
    }

    func jsonData() throws -> Data {
        try validate()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try enc.encode(file)
    }

    /// 左右镜像：左右肢体互换，偏航 / 翻滚取反，身体横向位移取反。
    func mirrored() -> MAMove {
        var m = self
        m.keys = keys.map { k in
            var out = k
            out.pose = [:]
            for (j, v) in k.pose { out.pose[j.mirrored] = SIMD3(v.x, -v.y, -v.z) }
            out.body = k.body.map { SIMD3(-$0.x, $0.y, $0.z) }
            out.rot = k.rot.map { SIMD3($0.x, -$0.y, -$0.z) }
            return out
        }
        return m
    }
}

/// 内置模板：Moon Action 的全部招式（tools/extract_moonaction_moves.py 从游戏源码生成）。
enum MovePresets {
    static let pack: MovePack? = {
        guard let url = Bundle.main.url(forResource: "MoonActionPresets", withExtension: "moonmoves"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(MovePack.self, from: data)
    }()

    static var moves: [MAMove] { (pack?.moves ?? []).compactMap { try? MAMove(file: $0) } }

    static func stance(_ name: String = "default") -> [MAJoint: SIMD3<Float>] {
        var out: [MAJoint: SIMD3<Float>] = [:]
        for (k, v) in pack?.stances?[name] ?? [:] where v.count == 3 {
            if let j = MAJoint(rawValue: k) { out[j] = SIMD3(v[0], v[1], v[2]) }
        }
        return out.isEmpty ? MoveEvaluator.defaultStance : out
    }
}

/// 从 Moon Studio 导出 / 读取 .moonmove 与 .moonmoves。
enum MoveLibrary {
    static var directory: URL {
        let d = URL.documentsDirectory.appending(path: "Moves", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func url(for id: String) -> URL { directory.appending(path: "\(id).moonmove") }

    static func save(_ move: MAMove) throws {
        try move.jsonData().write(to: url(for: move.id), options: .atomic)
    }

    static func load() -> [MAMove] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "moonmove" }
            .compactMap { try? Data(contentsOf: $0) }
            .compactMap { try? JSONDecoder().decode(MoveFile.self, from: $0) }
            .compactMap { try? MAMove(file: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func delete(_ id: String) { try? FileManager.default.removeItem(at: url(for: id)) }

    /// 读取用户导入的 .moonmove / .moonmoves。
    static func parse(_ data: Data) throws -> [MAMove] {
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        switch obj?["format"] as? String {
        case MoveFile.formatID:
            return [try MAMove(file: JSONDecoder().decode(MoveFile.self, from: data))]
        case MovePack.formatID:
            return try JSONDecoder().decode(MovePack.self, from: data).moves.map { try MAMove(file: $0) }
        default:
            throw MoveFileError.invalid("不是 Moon Action 招式文件")
        }
    }

    /// 导出单个招式（分享给 Moon Action）。
    static func exportMove(_ move: MAMove) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "MoveExport", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "\(move.id).moonmove")
        try move.jsonData().write(to: url, options: .atomic)
        return url
    }

    /// 导出招式包，并指定哪些角色在战斗中使用。
    static func exportPack(_ moves: [MAMove], name: String, fighters: [String]) throws -> URL {
        for m in moves { try m.validate() }
        let strikes = moves.filter { $0.category == .strike }.map(\.id)
        let finishers = moves.filter { $0.category == .finisher }.map(\.id)
        let assign = fighters.isEmpty || (strikes.isEmpty && finishers.isEmpty) ? nil
            : [MoveAssignment(fighters: fighters, strikes: strikes.isEmpty ? nil : strikes, finishers: finishers.isEmpty ? nil : finishers)]
        let pack = MovePack(name: name, moves: moves.map(\.file), assign: assign)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let dir = FileManager.default.temporaryDirectory.appending(path: "MoveExport", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = name.replacingOccurrences(of: "/", with: "-")
        let url = dir.appending(path: "\(safe.isEmpty ? "moves" : safe).moonmoves")
        try enc.encode(pack).write(to: url, options: .atomic)
        return url
    }
}
