import Foundation
import simd

/// 视频动作 → Moon Action 招式：补帧、平滑、换算关节、找命中帧、精简关键帧。
enum MotionToMove {
    struct Options {
        var mirror = false
        /// 提取身体位移（冲刺 / 跳起）。单摄像头的前后距离不太准，可以关掉。
        var extractBody = true
        var maxKeys = 10
        /// 关键帧精简的误差阈值（弧度 / 米）
        var tolerance: Float = 0.12
        var name = "视频招式"
    }

    struct Output {
        var move: MAMove
        /// 逐帧换算结果（未精简），用于对比预览
        var dense: [MoveEvaluator.Sample]
        var times: [Double]
        var impactFrame: Int
        var effector: BodyPoint
    }

    enum BuildError: LocalizedError {
        case tooFewFrames
        case noReference
        var errorDescription: String? {
            switch self {
            case .tooFewFrames: return "识别到的人体帧太少（至少需要 4 帧）。请换一段人物清晰、全身入镜的视频。"
            case .noReference: return "第一帧缺少髋部关节，无法确定人物朝向。请把开始时间往后调一点。"
            }
        }
    }

    // MARK: - 补帧与平滑

    /// 把识别失败的帧用前后帧插值补上，去掉开头 / 结尾识别失败的帧。
    static func fillGaps(_ frames: [BodyFrame?], times: [Double]) -> (frames: [BodyFrame], times: [Double]) {
        guard let first = frames.firstIndex(where: { $0 != nil }), let last = frames.lastIndex(where: { $0 != nil }) else { return ([], []) }
        var out: [BodyFrame] = []
        var outTimes: [Double] = []
        var prev = first
        for i in first...last {
            if let f = frames[i] {
                out.append(f)
                prev = i
            } else {
                let next = (i...last).first { frames[$0] != nil } ?? prev
                let a = frames[prev]!, b = frames[next]!
                let k = Float(i - prev) / Float(max(1, next - prev))
                var f: BodyFrame = [:]
                for p in BodyPoint.allCases {
                    if let pa = a[p], let pb = b[p] { f[p] = simd_mix(pa, pb, SIMD3(repeating: k)) } else { f[p] = a[p] ?? b[p] }
                }
                out.append(f)
            }
            outTimes.append(times[i])
        }
        return (out, outTimes)
    }

    /// One Euro 滤波（Casiez 2012），正向 + 反向各跑一遍取平均以消除延迟。
    /// 速度越快截止频率越高：静止时强力去抖，快速出拳时几乎不平滑。
    static func oneEuro(_ frames: [BodyFrame], times: [Double], minCutoff: Float = 1.5, beta: Float = 1.2, dCutoff: Float = 1.0) -> [BodyFrame] {
        guard frames.count > 2 else { return frames }
        func alpha(_ cutoff: Float, _ dt: Float) -> Float {
            let tau = 1 / (2 * Float.pi * cutoff)
            return 1 / (1 + tau / max(dt, 1e-4))
        }
        func pass(_ order: [Int]) -> [BodyFrame] {
            var out = frames
            for p in BodyPoint.allCases {
                var prevX: SIMD3<Float>?
                var prevDx = SIMD3<Float>(repeating: 0)
                var prevT = 0.0
                for i in order {
                    guard let x = frames[i][p] else { continue }
                    guard let px = prevX else { prevX = x; prevT = times[i]; continue }
                    let dt = Float(abs(times[i] - prevT))
                    let dx = (x - px) / max(dt, 1e-4)
                    let edx = simd_mix(prevDx, dx, SIMD3(repeating: alpha(dCutoff, dt)))
                    let cutoff = minCutoff + beta * simd_length(edx)
                    let filtered = simd_mix(px, x, SIMD3(repeating: alpha(cutoff, dt)))
                    out[i][p] = filtered
                    prevX = filtered
                    prevDx = edx
                    prevT = times[i]
                }
            }
            return out
        }
        let forward = pass(Array(frames.indices))
        let backward = pass(Array(frames.indices.reversed()))
        return frames.indices.map { i in
            var f: BodyFrame = [:]
            for p in BodyPoint.allCases {
                if let a = forward[i][p], let b = backward[i][p] { f[p] = (a + b) / 2 } else { f[p] = frames[i][p] }
            }
            return f
        }
    }

    /// 居中滑动平均（半径 r 帧）。
    static func smooth(_ frames: [BodyFrame], radius r: Int) -> [BodyFrame] {
        guard r > 0, frames.count > 2 else { return frames }
        return frames.indices.map { i in
            var f: BodyFrame = [:]
            for p in BodyPoint.allCases {
                var sum = SIMD3<Float>(repeating: 0), n: Float = 0
                for j in max(0, i - r)...min(frames.count - 1, i + r) {
                    if let v = frames[j][p] { sum += v; n += 1 }
                }
                if n > 0 { f[p] = sum / n }
            }
            return f
        }
    }

    // MARK: - 生成招式

    @MainActor
    static func build(frames raw: [BodyFrame?], times rawTimes: [Double], fps: Double, options: Options = Options()) throws -> Output {
        let (filled, times) = fillGaps(raw, times: rawTimes)
        guard filled.count >= 4 else { throw BuildError.tooFewFrames }
        // 自适应平滑：慢动作时去抖，出拳 / 出腿的高速段几乎不平滑，保留打击的峰值
        let frames = oneEuro(filled, times: times)

        // 「上」：所有帧的站立线（脚踝中点 → 颈）取平均，再吸附到最近的相机坐标轴。
        // 手机拍摄时基本是竖直或水平握持，相机轴就是重力方向；格斗架势前后脚分开，站立线本身会倾斜好几度。
        let f0 = frames[0]
        var sum = SIMD3<Float>(repeating: 0)
        for f in frames {
            if let neck = f[.neck], let al = f[.ankleL], let ar = f[.ankleR] { sum += simd_normalize(neck - (al + ar) / 2) }
            else if let neck = f[.neck], let root = f[.root] { sum += simd_normalize(neck - root) }
        }
        let up = snapToAxis(simd_length(sum) > 1e-4 ? simd_normalize(sum) : SIMD3(0, 1, 0))
        guard var retargeter = PoseRetargeter(reference: f0, upHint: up) else { throw BuildError.noReference }

        // 逐帧换算
        var dense: [MoveEvaluator.Sample] = []
        var last = MoveEvaluator.Sample(pose: MoveEvaluator.defaultStance, body: .zero, rot: .zero)
        for f in frames {
            guard let r = retargeter.retarget(f, mirror: options.mirror) else { dense.append(last); continue }
            var s = last
            for (j, v) in r.pose { s.pose[j] = v }
            s.body = options.extractBody ? r.body : .zero
            s.rot = r.rot
            dense.append(s)
            last = s
        }
        dense = unwrapAndSmooth(dense, radius: 0)

        // 命中帧：手 / 脚相对身体速度最快之后、伸展最远的那一帧
        let (impact, effector) = findImpact(frames: frames, times: times, retargeter: retargeter, mirror: options.mirror)

        // 关键帧精简
        let keyIdx = reduce(dense, times: times, must: [0, impact, dense.count - 1], maxKeys: options.maxKeys, tolerance: options.tolerance)
        let t0 = times[keyIdx[0]]
        var keys: [MAKey] = []
        for (n, i) in keyIdx.enumerated() {
            let s = dense[i]
            var pose: [MAJoint: SIMD3<Float>] = [:]
            for (j, v) in s.pose {
                var c = simd_clamp(v, SIMD3(repeating: -6.5), SIMD3(repeating: 6.5))
                c.x = min(j.xRange.upperBound, max(j.xRange.lowerBound, c.x))
                pose[j] = c
            }
            let t = max(0.04, (times[i] - t0) + 0.06)
            keys.append(MAKey(t: (t * 1000).rounded() / 1000, ease: i == impact ? .snap : (n == 0 ? .inOut : .out), pose: pose,
                              body: simd_clamp(s.body, SIMD3(repeating: -4.5), SIMD3(repeating: 4.5)),
                              rot: simd_clamp(s.rot, SIMD3(repeating: -24), SIMD3(repeating: 24))))
        }
        // 保证时间严格递增
        for i in 1..<keys.count where keys[i].t <= keys[i - 1].t { keys[i].t = keys[i - 1].t + 0.01 }
        let impactKey = keyIdx.firstIndex(of: impact) ?? 0

        let react = guessReact(frames: frames, impact: impact, effector: effector)
        let move = MAMove(id: "video\(Int(Date().timeIntervalSince1970) % 1_000_000)", name: options.name, category: .strike,
                          impact: keys[impactKey].t, blendOut: 0.2, hitReact: react, keys: keys)
        return Output(move: move, dense: dense, times: times.map { $0 - times[0] }, impactFrame: impact, effector: effector)
    }

    /// 吸附到最近的坐标轴（±X / ±Y / ±Z）。
    static func snapToAxis(_ v: SIMD3<Float>) -> SIMD3<Float> {
        let axes: [SIMD3<Float>] = [[1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1]]
        return axes.max { simd_dot($0, v) < simd_dot($1, v) }!
    }

    /// 角度去缠绕 + 平滑。
    static func unwrapAndSmooth(_ s: [MoveEvaluator.Sample], radius r: Int) -> [MoveEvaluator.Sample] {
        guard s.count > 1 else { return s }
        var out = s
        func unwrap(_ get: (MoveEvaluator.Sample) -> SIMD3<Float>?, _ set: (inout MoveEvaluator.Sample, SIMD3<Float>) -> Void) {
            for i in 1..<out.count {
                guard var v = get(out[i]), let p = get(out[i - 1]) else { continue }
                for c in 0..<3 {
                    while v[c] - p[c] > .pi { v[c] -= 2 * .pi }
                    while v[c] - p[c] < -.pi { v[c] += 2 * .pi }
                }
                set(&out[i], v)
            }
        }
        for j in MAJoint.allCases { unwrap({ $0.pose[j] }, { $0.pose[j] = $1 }) }
        unwrap({ $0.rot }, { $0.rot = $1 })
        guard r > 0 else { return out }
        let src = out
        for i in out.indices {
            let lo = max(0, i - r), hi = min(src.count - 1, i + r)
            let n = Float(hi - lo + 1)
            for j in MAJoint.allCases {
                var sum = SIMD3<Float>(repeating: 0)
                for k in lo...hi { sum += src[k].pose[j] ?? .zero }
                out[i].pose[j] = sum / n
            }
            out[i].body = (lo...hi).reduce(SIMD3<Float>(repeating: 0)) { $0 + src[$1].body } / n
            out[i].rot = (lo...hi).reduce(SIMD3<Float>(repeating: 0)) { $0 + src[$1].rot } / n
        }
        return out
    }

    @MainActor
    static func findImpact(frames: [BodyFrame], times: [Double], retargeter: PoseRetargeter, mirror: Bool) -> (Int, BodyPoint) {
        let effectors: [(BodyPoint, BodyPoint)] = [(.wristL, .shoulderL), (.wristR, .shoulderR), (.ankleL, .hipL), (.ankleR, .hipR)]
        var best = (speed: Float(0), frame: frames.count / 2, effector: BodyPoint.wristR)
        for (e, _) in effectors {
            for i in 1..<frames.count {
                guard let a = frames[i - 1][e], let b = frames[i][e], let ra = frames[i - 1][.root], let rb = frames[i][.root] else { continue }
                let dt = Float(max(1e-3, times[i] - times[i - 1]))
                let speed = simd_length((b - rb) - (a - ra)) / dt
                if speed > best.speed { best = (speed, i, e) }
            }
        }
        // 速度峰值后 0.15 s 内伸展最远的一帧
        let anchor = effectors.first { $0.0 == best.effector }!.1
        var impact = best.frame
        var reach: Float = -1
        for i in best.frame..<frames.count where times[i] - times[best.frame] <= 0.15 {
            guard let e = frames[i][best.effector], let a = frames[i][anchor] else { continue }
            let d = simd_length(e - a)
            if d > reach { reach = d; impact = i }
        }
        impact = min(max(impact, 1), frames.count - 1)
        var effector = best.effector
        if mirror {
            let swap: [BodyPoint: BodyPoint] = [.wristL: .wristR, .wristR: .wristL, .ankleL: .ankleR, .ankleR: .ankleL]
            effector = swap[effector] ?? effector
        }
        return (impact, effector)
    }

    static func guessReact(frames: [BodyFrame], impact: Int, effector: BodyPoint) -> MAHitReact {
        let f = frames[impact]
        let prev = frames[max(0, impact - 2)]
        guard let e = f[effector], let pe = prev[effector], let root = f[.root], let neck = f[.neck] else { return .head }
        let up = simd_normalize(neck - root)
        let rising = simd_dot(e - pe, up)
        let height = simd_dot(e - root, up)
        let torso = simd_length(neck - root)
        switch effector {
        case .ankleL, .ankleR:
            if height < -0.6 * torso { return .trip }        // 低扫
            return height > 0.3 * torso ? .spin : .gut       // 高踢 → 旋转；中段 → 腹部
        default:
            if rising > 0.08 && height > 0.6 * torso { return .launch }   // 上勾拳
            return height < 0.3 * torso ? .gut : .head
        }
    }

    /// 贪心关键帧精简：不断加入误差最大的一帧，直到误差低于阈值或达到上限。
    static func reduce(_ s: [MoveEvaluator.Sample], times: [Double], must: [Int], maxKeys: Int, tolerance: Float) -> [Int] {
        var keys = Array(Set(must.filter { $0 >= 0 && $0 < s.count })).sorted()
        func value(_ i: Int) -> [Float] {
            var v: [Float] = []
            for j in MAJoint.allCases { let p = s[i].pose[j] ?? .zero; v += [p.x, p.y, p.z] }
            v += [s[i].body.x * 2, s[i].body.y * 2, s[i].body.z * 2, s[i].rot.x, s[i].rot.y, s[i].rot.z]
            return v
        }
        let values = s.indices.map(value)
        while keys.count < maxKeys {
            var worst = (err: Float(0), index: -1)
            for seg in 0..<(keys.count - 1) {
                let a = keys[seg], b = keys[seg + 1]
                guard b - a > 1 else { continue }
                for i in (a + 1)..<b {
                    let k = Float((times[i] - times[a]) / max(1e-6, times[b] - times[a]))
                    var err: Float = 0
                    for c in values[i].indices {
                        let lerp = values[a][c] + (values[b][c] - values[a][c]) * k
                        err = max(err, abs(values[i][c] - lerp))
                    }
                    if err > worst.err { worst = (err, i) }
                }
            }
            guard worst.index >= 0, worst.err > tolerance else { break }
            keys.append(worst.index)
            keys.sort()
        }
        return keys
    }
}
