import Foundation
import SwiftUI
import simd

/// 打击动作编辑器的状态。招式是值类型，撤销 / 重做直接保存快照。
@MainActor
@Observable
final class MoveEditorModel {
    enum PoseTool: String, CaseIterable, Identifiable {
        case joint, bodyMove, bodyTurn
        var id: String { rawValue }
        var title: String {
            switch self {
            case .joint: return "关节"
            case .bodyMove: return "身体位移"
            case .bodyTurn: return "身体旋转"
            }
        }
        var icon: String {
            switch self {
            case .joint: return "figure.martial.arts"
            case .bodyMove: return "arrow.up.and.down.and.arrow.left.and.right"
            case .bodyTurn: return "arrow.triangle.2.circlepath"
            }
        }
    }

    /// 预览：在导入的人形模型上同步显示招式。
    enum PreviewMode: String, CaseIterable, Identifiable {
        case mannequin, overlay, side, model
        var id: String { rawValue }
        var title: String {
            switch self {
            case .mannequin: return "只看人偶"
            case .overlay: return "叠加"
            case .side: return "并排"
            case .model: return "只看模型"
            }
        }
        var icon: String {
            switch self {
            case .mannequin: return "figure.stand"
            case .overlay: return "square.on.square"
            case .side: return "rectangle.split.2x1"
            case .model: return "person.fill"
            }
        }
    }

    var move: MAMove
    var previewModel: PreviewModelRef?
    var previewMode: PreviewMode = .mannequin
    var previewLoading = false
    var previewError: String?
    /// 模型上匹配到的关节数（最多 10）
    var previewMapped = 0
    var selectedKey: Int? = 0
    var selectedJoint: MAJoint?
    var playhead: Double = 0
    var isPlaying = false
    var speed: Double = 1
    var loopPlayback = true
    /// 预览时加上 Moon Action 的自动打击感（游戏里总是开启）
    var juice = true
    var showDummy = true
    var tool: PoseTool = .joint
    var axis: AxisLock = .free
    var isDirty = false
    var statusMessage: String?
    var revision = 0
    let stance: [MAJoint: SIMD3<Float>]
    private var undoStack: [(String, MAMove, Int?)] = []
    private var redoStack: [(String, MAMove, Int?)] = []
    private var lastKey: String?
    private var lastTime = Date.distantPast

    init(move: MAMove, stance: [MAJoint: SIMD3<Float>] = MovePresets.stance()) {
        self.move = move
        self.stance = stance
        selectedKey = move.keys.isEmpty ? nil : min(1, move.keys.count - 1)
        playhead = selectedKey.map { move.keys[$0].t } ?? 0
    }

    // MARK: 撤销

    var canUndo: Bool { _ = revision; return !undoStack.isEmpty }
    var canRedo: Bool { _ = revision; return !redoStack.isEmpty }

    /// 修改招式；同一个 key 在 0.8 秒内的连续修改合并成一步（拖动滑杆 / 拖动关节）。
    func edit(_ name: String, key: String? = nil, _ change: (inout MAMove) -> Void) {
        let before = move
        var after = move
        change(&after)
        guard after != before else { return }
        let now = Date()
        if !(key != nil && key == lastKey && now.timeIntervalSince(lastTime) < 0.8) {
            undoStack.append((name, before, selectedKey))
            if undoStack.count > 200 { undoStack.removeFirst() }
        }
        lastKey = key
        lastTime = now
        redoStack.removeAll()
        move = after
        isDirty = true
        revision += 1
    }

    func undo() {
        guard let (name, previous, key) = undoStack.popLast() else { return }
        redoStack.append((name, move, selectedKey))
        move = previous
        selectedKey = key.flatMap { $0 < move.keys.count ? $0 : nil }
        lastKey = nil
        statusMessage = "撤销：\(name)"
        isDirty = true
        revision += 1
    }

    func redo() {
        guard let (name, next, key) = redoStack.popLast() else { return }
        undoStack.append((name, move, selectedKey))
        move = next
        selectedKey = key.flatMap { $0 < move.keys.count ? $0 : nil }
        lastKey = nil
        statusMessage = "重做：\(name)"
        isDirty = true
        revision += 1
    }

    // MARK: 采样

    /// 播放用（与游戏一致，可含打击感加工与收势）。
    var evaluator: MoveEvaluator { _ = revision; return MoveEvaluator(move, stance: stance, juice: juice) }

    var totalDuration: Double { max(0.3, evaluator.totalDuration) }

    /// 当前画面应显示的姿态：播放中按时间采样；暂停且选中关键帧时显示该帧的完整姿态（未加工，便于编辑）。
    func currentSample() -> MoveEvaluator.Sample {
        if !isPlaying, let k = selectedKey, k < move.keys.count {
            let key = MoveEvaluator.authoredPose(move, stance: stance, at: move.keys[k].t)
            return .init(pose: key.pose, body: key.body ?? .zero, rot: key.rot ?? .zero)
        }
        return evaluator.sample(at: playhead)
    }

    /// 选中帧里某关节的有效值（没设置时沿用前面的帧）。
    func effective(_ joint: MAJoint, key index: Int) -> SIMD3<Float> {
        guard index < move.keys.count else { return stance[joint] ?? .zero }
        return MoveEvaluator.authoredPose(move, stance: stance, at: move.keys[index].t).pose[joint] ?? (stance[joint] ?? .zero)
    }

    func effectiveBody(key index: Int) -> SIMD3<Float> {
        guard index < move.keys.count else { return .zero }
        return MoveEvaluator.authoredPose(move, stance: stance, at: move.keys[index].t).body ?? .zero
    }

    func effectiveRot(key index: Int) -> SIMD3<Float> {
        guard index < move.keys.count else { return .zero }
        return MoveEvaluator.authoredPose(move, stance: stance, at: move.keys[index].t).rot ?? .zero
    }

    // MARK: 关键帧操作

    func selectKey(_ index: Int?) {
        isPlaying = false
        selectedKey = index
        if let index, index < move.keys.count { playhead = move.keys[index].t }
        revision += 1
    }

    /// 在播放头位置插入一帧（复制该时刻的完整姿态）。
    func addKey(at time: Double? = nil) {
        isPlaying = false
        var t = (time ?? playhead)
        t = max(0.02, (t * 100).rounded() / 100)
        if move.keys.contains(where: { abs($0.t - t) < 0.005 }) {
            t = (move.keys.last?.t ?? 0) + 0.08
        }
        let key = MoveEvaluator.authoredPose(move, stance: stance, at: t)
        let insertAt = move.keys.firstIndex { $0.t > t } ?? move.keys.count
        edit("添加关键帧") { m in m.keys.insert(MAKey(t: t, ease: .out, pose: key.pose, body: key.body, rot: key.rot), at: insertAt) }
        selectKey(insertAt)
    }

    func deleteKey() {
        guard let k = selectedKey, move.keys.count > 1 else { return }
        let t = move.keys[k].t
        edit("删除关键帧") { m in
            m.keys.remove(at: k)
            if abs(m.impact - t) < 1e-6 { m.impact = 0 }
        }
        selectKey(min(k, move.keys.count - 1))
    }

    func duplicateKey() {
        guard let k = selectedKey else { return }
        var copy = move.keys[k]
        copy.id = UUID()
        let next = k + 1 < move.keys.count ? move.keys[k + 1].t : move.keys[k].t + 0.16
        copy.t = ((move.keys[k].t + next) / 2 * 100).rounded() / 100
        guard copy.t > move.keys[k].t else { return }
        edit("复制关键帧") { m in m.keys.insert(copy, at: k + 1) }
        selectKey(k + 1)
    }

    /// 拖动关键帧改变时间（夹在前后两帧之间）；命中帧跟着走。
    func moveKey(_ index: Int, to time: Double) {
        guard index < move.keys.count else { return }
        let lo = index > 0 ? move.keys[index - 1].t + 0.01 : 0.01
        let hi = index + 1 < move.keys.count ? move.keys[index + 1].t - 0.01 : 20
        guard lo <= hi else { return }
        let t = min(hi, max(lo, (time * 100).rounded() / 100))
        let old = move.keys[index].t
        edit("移动关键帧", key: "moveKey\(index)") { m in
            m.keys[index].t = t
            if abs(m.impact - old) < 1e-6 { m.impact = t }
        }
        playhead = t
    }

    func setEase(_ ease: MAEase) {
        guard let k = selectedKey else { return }
        edit("缓动") { $0.keys[k].ease = ease }
    }

    func setImpactToSelected() {
        guard let k = selectedKey else { return }
        let t = move.keys[k].t
        edit("设为命中帧") { m in
            m.impact = t
            m.keys[k].ease = .snap
        }
    }

    func setJoint(_ joint: MAJoint, _ value: SIMD3<Float>, coalesce: String? = nil) {
        guard let k = selectedKey else { return }
        var v = value
        v.x = min(joint.xRange.upperBound, max(joint.xRange.lowerBound, v.x))
        v = simd_clamp(v, SIMD3(repeating: -6.9), SIMD3(repeating: 6.9))
        edit("调整\(joint.title)", key: coalesce ?? "joint\(k)\(joint.rawValue)") { $0.keys[k].pose[joint] = v }
    }

    func clearJoint(_ joint: MAJoint) {
        guard let k = selectedKey else { return }
        edit("沿用上一帧") { $0.keys[k].pose[joint] = nil }
    }

    func setBody(_ value: SIMD3<Float>, coalesce: String? = nil) {
        guard let k = selectedKey else { return }
        let v = simd_clamp(value, SIMD3(repeating: -4.9), SIMD3(repeating: 4.9))
        edit("身体位移", key: coalesce ?? "body\(k)") { $0.keys[k].body = v }
    }

    func setRot(_ value: SIMD3<Float>, coalesce: String? = nil) {
        guard let k = selectedKey else { return }
        let v = simd_clamp(value, SIMD3(repeating: -25), SIMD3(repeating: 25))
        edit("身体旋转", key: coalesce ?? "rot\(k)") { $0.keys[k].rot = v }
    }

    func mirror() {
        edit("左右镜像") { m in m = m.mirrored() }
        if let j = selectedJoint { selectedJoint = j.mirrored }
    }

    /// 把选中帧整体设为架势（快速归位）。
    func resetKeyToStance() {
        guard let k = selectedKey else { return }
        let stance = self.stance
        edit("恢复站姿") { m in
            m.keys[k].pose = stance
            m.keys[k].body = .zero
            m.keys[k].rot = .zero
        }
    }

    // MARK: 播放

    private var hitStopRemaining = 0.0
    private var reacted = false
    private(set) var shakeAmount: Float = 0
    /// 命中帧触发（预览用：靶子受击、震屏）。
    var onImpact: ((MAHitReact, Bool) -> Void)?

    func play() {
        if playhead >= totalDuration - 1e-3 { playhead = 0 }
        if playhead < 1e-3 { reacted = false }
        isPlaying = true
        revision += 1
    }

    func pause() {
        isPlaying = false
        revision += 1
    }

    /// 每帧调用。模拟 Moon Action 命中时的顿帧与震屏。
    func tick(_ dt: Double) {
        shakeAmount = max(0, shakeAmount - Float(dt) * 0.6)
        guard isPlaying else { return }
        if hitStopRemaining > 0 {
            hitStopRemaining -= dt
            return
        }
        let before = playhead
        playhead += dt * speed
        let impact = move.impact
        if impact > 0, !reacted, before < impact, playhead >= impact {
            reacted = true
            playhead = impact
            let heavy = move.category == .finisher
            hitStopRemaining = move.hitStop ?? (heavy ? 0.1 : 0.06)
            shakeAmount = move.shake ?? (heavy ? 0.09 : 0.025)
            onImpact?(move.hitReact ?? .head, heavy)
        }
        if playhead >= totalDuration + 0.35 {
            if loopPlayback {
                playhead = 0
                reacted = false
            } else {
                playhead = totalDuration
                isPlaying = false
            }
        }
    }

    // MARK: 保存 / 导出

    func save() throws {
        try MoveLibrary.save(move)
        isDirty = false
        statusMessage = "已保存"
    }

    static func blank(stance: [MAJoint: SIMD3<Float>] = MovePresets.stance()) -> MAMove {
        // 三拍结构：蓄力 → 命中（爆发）→ 收势停顿
        var wind = stance
        wind[.spine] = [0.1, 0.35, 0]
        wind[.shoulderR] = [-0.6, 0, -0.4]
        wind[.elbowR] = [-2.0, 0, 0]
        var hit = stance
        hit[.spine] = [0.25, -0.5, 0]
        hit[.shoulderR] = [-1.6, 0, -0.05]
        hit[.elbowR] = [-0.05, 0, 0]
        hit[.hipR] = [0.4, 0, -0.06]
        return MAMove(id: "move\(Int(Date().timeIntervalSince1970) % 1_000_000)", name: "新招式", category: .strike, impact: 0.12,
                      blendOut: 0.16, hitReact: .head, keys: [
                        MAKey(t: 0.06, ease: .out, pose: wind, body: [0, -0.03, -0.05]),
                        MAKey(t: 0.12, ease: .snap, pose: hit, body: [0, -0.04, 0.18]),
                        MAKey(t: 0.2, ease: .out, pose: [.spine: [0.25, -0.5, 0]], body: [0, -0.04, 0.18]),
                      ])
    }
}
