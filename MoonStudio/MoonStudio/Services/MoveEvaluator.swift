import Foundation
import simd

/// Moon Action 动画器（MoonAction/Render/Animation.swift 的 Animator）的忠实移植：
/// 同样的轨道构建、缓动、打击感加工（juice）和自动收势，保证编辑器预览与游戏里一致。
/// 纯函数：给定时间返回 10 个关节角度、身体位移和身体旋转。
struct MoveEvaluator {
    struct Sample: Equatable {
        var pose: [MAJoint: SIMD3<Float>]
        var body: SIMD3<Float>
        var rot: SIMD3<Float>
    }

    /// Moon Action FighterModel.stancePose
    static let defaultStance: [MAJoint: SIMD3<Float>] = [
        .spine: [0.1, 0.25, 0], .head: [0, -0.2, 0],
        .shoulderL: [-1.0, 0, 0.3], .elbowL: [-1.75, 0, 0],
        .shoulderR: [-0.75, 0, -0.35], .elbowR: [-1.95, 0, 0],
        .hipL: [-0.5, 0, 0.06], .kneeL: [0.85, 0, 0],
        .hipR: [0.2, 0, -0.06], .kneeR: [0.7, 0, 0],
    ]

    private struct Track {
        var times: [Double]
        var values: [SIMD3<Float>]
        var eases: [MAEase]
    }

    let move: MAMove            // 实际播放的版本（加工后、带收势帧）
    let stance: [MAJoint: SIMD3<Float>]
    private var tracks: [MAJoint: Track] = [:]
    private var bodyTrack: Track
    private var rotTrack: Track

    /// 播放总时长（含收势）。
    var totalDuration: Double { move.keys.last?.t ?? 0 }

    /// - Parameters:
    ///   - juice: 是否加上 Moon Action 自动的蓄力 / 过冲 / 收势（游戏里总是开启）
    init(_ authored: MAMove, stance: [MAJoint: SIMD3<Float>] = MoveEvaluator.defaultStance, juice: Bool = true) {
        self.stance = stance
        var c = juice ? MoveEvaluator.juice(authored, stance: stance) : authored
        // 自动回到架势（hold / loop 除外），旋转归整到最近的整圈
        if !c.hold && !c.loop {
            let lastRot = c.keys.last(where: { $0.rot != nil })?.rot ?? .zero
            let turn = 2 * Float.pi
            let rest = SIMD3<Float>((lastRot.x / turn).rounded() * turn, (lastRot.y / turn).rounded() * turn, (lastRot.z / turn).rounded() * turn)
            c.keys.append(MAKey(t: c.duration + c.blendOut, ease: .inOut, pose: stance, body: .zero, rot: rest))
        }
        move = c

        // 起始状态 = 架势（编辑器里每次都从站姿开始播放）
        var tracks: [MAJoint: Track] = [:]
        for j in MAJoint.allCases {
            let start = stance[j] ?? .zero
            var times: [Double] = [0], values = [start], eases: [MAEase] = [.linear]
            var last = stance[j] ?? start
            for (i, k) in c.keys.enumerated() {
                let v = k.pose[j] ?? (i == 0 ? last : values.last!)
                last = v
                times.append(max(k.t, 1e-3))
                values.append(MoveEvaluator.unwrapNear(v, values.last!))
                eases.append(k.ease)
            }
            tracks[j] = Track(times: times, values: values, eases: eases)
        }
        self.tracks = tracks
        func channel(_ pick: (MAKey) -> SIMD3<Float>?) -> Track {
            var times: [Double] = [0], values: [SIMD3<Float>] = [.zero], eases: [MAEase] = [.linear]
            for (i, k) in c.keys.enumerated() {
                let v = pick(k) ?? (i == 0 ? SIMD3<Float>(repeating: 0) : values.last!)
                times.append(max(k.t, 1e-3))
                values.append(v)
                eases.append(k.ease)
            }
            return Track(times: times, values: values, eases: eases)
        }
        bodyTrack = channel { $0.body }
        rotTrack = channel { $0.rot }
    }

    func sample(at time: Double) -> Sample {
        var pose: [MAJoint: SIMD3<Float>] = [:]
        for (j, tr) in tracks { pose[j] = MoveEvaluator.sample(tr, time) }
        return Sample(pose: pose, body: MoveEvaluator.sample(bodyTrack, time), rot: MoveEvaluator.sample(rotTrack, time))
    }

    private static func sample(_ tr: Track, _ time: Double) -> SIMD3<Float> {
        guard let lastT = tr.times.last else { return .zero }
        if time >= lastT { return tr.values.last! }
        var i = 1
        while i < tr.times.count && tr.times[i] < time { i += 1 }
        let t0 = tr.times[i - 1], t1 = tr.times[i]
        let x = Float((time - t0) / max(1e-4, t1 - t0))
        return simd_mix(tr.values[i - 1], tr.values[i], SIMD3(repeating: tr.eases[i].f(x)))
    }

    private static func unwrapNear(_ v: SIMD3<Float>, _ ref: SIMD3<Float>) -> SIMD3<Float> {
        var o = v
        for i in 0..<3 {
            while o[i] - ref[i] > .pi { o[i] -= 2 * .pi }
            while o[i] - ref[i] < -.pi { o[i] += 2 * .pi }
        }
        return o
    }

    /// Moon Action Animator.juice：命中前蓄力 ×1.3 并后撤下沉，命中帧过冲 ×1.18 并前冲，收势 +0.04 s。
    static func juice(_ input: MAMove, stance base: [MAJoint: SIMD3<Float>]) -> MAMove {
        var c = input
        func amp(_ pose: [MAJoint: SIMD3<Float>], _ k: Float) -> [MAJoint: SIMD3<Float>] {
            var o: [MAJoint: SIMD3<Float>] = [:]
            for (j, v) in pose {
                let b = base[j] ?? .zero
                var a = b + (v - b) * k
                switch j {
                case .elbowL, .elbowR: a.x = min(0, max(-2.6, a.x))
                case .kneeL, .kneeR: a.x = max(0, min(2.6, a.x))
                default: a = simd_clamp(a, SIMD3(repeating: -3.1), SIMD3(repeating: 3.1))
                }
                o[j] = a
            }
            return o
        }
        if c.impact > 0, !c.loop, !c.hold, let iImpact = c.keys.firstIndex(where: { abs($0.t - c.impact) < 1e-6 }) {
            for i in 0..<iImpact {
                c.keys[i].pose = amp(c.keys[i].pose, 1.3)
                c.keys[i].body = (c.keys[i].body ?? .zero) + SIMD3(0, -0.035, -0.04)
            }
            let k = c.keys[iImpact]
            var over = k
            over.pose = amp(k.pose, 1.18)
            over.body = (k.body ?? .zero) + SIMD3(0, -0.02, 0.07)
            c.keys[iImpact] = over
            if iImpact + 1 == c.keys.count {
                var settle = k
                settle.id = UUID()
                settle.t = k.t + 0.07
                settle.ease = .out
                c.keys.append(settle)
            }
            c.blendOut += 0.04
        }
        return c
    }

    /// 在某个时间点「烘焙」出完整姿态（未加工），用于插入新关键帧。
    static func authoredPose(_ move: MAMove, stance: [MAJoint: SIMD3<Float>], at time: Double) -> MAKey {
        var held = move
        held.hold = true
        let s = MoveEvaluator(held, stance: stance, juice: false).sample(at: time)
        return MAKey(t: time, ease: .out, pose: s.pose, body: s.body, rot: s.rot)
    }
}
