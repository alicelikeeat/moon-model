import Foundation
import SceneKit
import simd

/// 视频识别出的人体关键点（米）。
enum BodyPoint: String, CaseIterable {
    case root, neck, head
    case shoulderL, elbowL, wristL, shoulderR, elbowR, wristR
    case hipL, kneeL, ankleL, hipR, kneeR, ankleR
}

typealias BodyFrame = [BodyPoint: SIMD3<Float>]

/// 把人体关键点换算成 Moon Action 10 个关节的旋转（与 Mannequin / Moon Action 骨架约定一致）。
///
/// 坐标：先用第一帧的骨盆建立「角色空间」——上 = upHint，+X = 角色左侧（左髋 − 右髋），+Z = 前方。
/// - 身体：偏航来自髋线方向；位移来自骨盆位移（按腿长换算到 Moon Action 骨架尺寸）
/// - 躯干：由「骨盆→颈」和肩线得到完整旋转（前倾、侧弯、扭转）
/// - 头：颈→头方向（不含转头）
/// - 肩 / 髋：摆动到上臂 / 大腿方向，再绕骨骼轴扭转，使肘 / 膝的弯曲平面与实际一致
/// - 肘 / 膝：只沿 X 轴弯曲（与 Moon Action 相同的限位）
struct PoseRetargeter {
    struct Result {
        var pose: [MAJoint: SIMD3<Float>]
        var body: SIMD3<Float>
        var rot: SIMD3<Float>
    }

    /// Moon Action 骨架的腿长（髋→膝 0.44 + 膝→脚踝 0.44）。
    static let rigLegLength: Float = 0.88

    let basis: simd_float3x3          // 视频坐标 → 角色空间
    let origin: SIMD3<Float>          // 第一帧骨盆位置
    let scale: Float                  // 视频米 → 骨架米
    private var lastYaw: Float = 0
    private var lastTwist: [MAJoint: Float] = [:]

    /// - Parameters:
    ///   - reference: 第一帧（用来确定朝向、原点和比例）
    ///   - upHint: 视频坐标里的「上」方向
    ///   - mirror: 左右镜像（视频里的人用左手，想让角色用右手）
    init?(reference: BodyFrame, upHint: SIMD3<Float> = [0, 1, 0], legLength: Float? = nil) {
        guard let root = reference[.root], let hl = reference[.hipL], let hr = reference[.hipR] else { return nil }
        let up = simd_normalize(upHint)
        var left = hl - hr
        left -= simd_dot(left, up) * up
        guard simd_length(left) > 1e-4 else { return nil }
        left = simd_normalize(left)
        let forward = simd_cross(left, up)
        // 行向量为新坐标轴：p_char = basis * p_video
        basis = simd_float3x3(rows: [left, up, forward])
        origin = root
        let leg = legLength ?? PoseRetargeter.legLength(reference)
        scale = leg > 0.2 ? PoseRetargeter.rigLegLength / leg : 1
    }

    static func legLength(_ f: BodyFrame) -> Float {
        func len(_ a: BodyPoint, _ b: BodyPoint, _ c: BodyPoint) -> Float? {
            guard let p = f[a], let q = f[b], let r = f[c] else { return nil }
            return simd_length(q - p) + simd_length(r - q)
        }
        let legs = [len(.hipL, .kneeL, .ankleL), len(.hipR, .kneeR, .ankleR)].compactMap { $0 }
        return legs.isEmpty ? 0 : legs.reduce(0, +) / Float(legs.count)
    }

    /// 四元数 → SceneKit 欧拉角（与 SCNNode.simdEulerAngles 完全一致）。
    @MainActor static func euler(_ q: simd_quatf) -> SIMD3<Float> {
        let n = SCNNode()
        n.simdOrientation = q
        return n.simdEulerAngles
    }

    @MainActor static func quat(_ e: SIMD3<Float>) -> simd_quatf {
        let n = SCNNode()
        n.simdEulerAngles = e
        return n.simdOrientation
    }

    private static let identity = simd_quatf(angle: 0, axis: [0, 1, 0])

    /// 有符号角：v1 → v2 绕 axis。
    private static func signedAngle(_ v1: SIMD3<Float>, _ v2: SIMD3<Float>, axis: SIMD3<Float>) -> Float {
        atan2(simd_dot(simd_cross(v1, v2), axis), simd_dot(v1, v2))
    }

    private static func project(_ v: SIMD3<Float>, onPlaneOf n: SIMD3<Float>) -> SIMD3<Float> {
        v - simd_dot(v, n) * n
    }

    /// 由正交基（列：x, y, z）得到旋转。
    private static func quat(x: SIMD3<Float>, y: SIMD3<Float>) -> simd_quatf {
        let yy = simd_normalize(y)
        var xx = project(x, onPlaneOf: yy)
        xx = simd_length(xx) > 1e-5 ? simd_normalize(xx) : SIMD3(1, 0, 0)
        let zz = simd_cross(xx, yy)
        return simd_normalize(simd_quatf(simd_float3x3(columns: (xx, yy, zz))))
    }

    /// 肢体：返回（根关节局部旋转, 中间关节弯曲角）。
    /// - rest: 根关节局部空间里骨骼的静止方向（手臂 / 腿都朝 −Y）
    /// - bendSign: 中间关节弯曲时远端在局部空间里的方向（肘 → +Z，膝 → −Z）
    private mutating func limb(_ joint: MAJoint, parent: simd_quatf, a: SIMD3<Float>?, b: SIMD3<Float>?, c: SIMD3<Float>?,
                               bendForward: Bool) -> (simd_quatf, Float)? {
        guard let a, let b, let c else { return nil }
        let upper = b - a, lower = c - b
        guard simd_length(upper) > 1e-4, simd_length(lower) > 1e-4 else { return nil }
        let u = simd_normalize(parent.inverse.act(simd_normalize(upper)))
        let l = simd_normalize(parent.inverse.act(simd_normalize(lower)))
        let rest = SIMD3<Float>(0, -1, 0)
        let swing = simd_quatf(from: rest, to: u)
        let bend = acos(max(-1, min(1, simd_dot(u, l))))
        // 弯曲后远端在根关节局部（摆动前）空间里的预测方向
        let predictedRest = SIMD3<Float>(0, -cos(bend), bendForward ? sin(bend) : -sin(bend))
        let predicted = swing.act(predictedRest)
        var twist = lastTwist[joint] ?? 0
        if bend > 0.17 {   // 弯曲太小时扭转无法确定，沿用上一帧
            let p1 = PoseRetargeter.project(predicted, onPlaneOf: u)
            let p2 = PoseRetargeter.project(l, onPlaneOf: u)
            if simd_length(p1) > 1e-4, simd_length(p2) > 1e-4 {
                twist = PoseRetargeter.signedAngle(simd_normalize(p1), simd_normalize(p2), axis: u)
            }
        }
        lastTwist[joint] = twist
        return (simd_quatf(angle: twist, axis: u) * swing, bend)
    }

    /// 换算一帧。缺失的关节不写入（沿用前后帧）。
    @MainActor mutating func retarget(_ frame: BodyFrame, mirror: Bool = false) -> Result? {
        var f: BodyFrame = [:]
        for (k, p) in frame {
            var v = basis * (p - origin)
            if mirror { v.x = -v.x }
            f[k] = v
        }
        if mirror {
            let pairs: [(BodyPoint, BodyPoint)] = [(.shoulderL, .shoulderR), (.elbowL, .elbowR), (.wristL, .wristR),
                                                   (.hipL, .hipR), (.kneeL, .kneeR), (.ankleL, .ankleR)]
            for (l, r) in pairs { (f[l], f[r]) = (f[r], f[l]) }
        }
        guard let root = f[.root] else { return nil }

        // 身体：偏航 + 位移
        var yaw = lastYaw
        if let hl = f[.hipL], let hr = f[.hipR] {
            let left = hl - hr
            if simd_length(SIMD2(left.x, left.z)) > 1e-4 {
                yaw = atan2(-left.z, left.x)
                while yaw - lastYaw > .pi { yaw -= 2 * .pi }     // 连续（支持转身一整圈）
                while yaw - lastYaw < -.pi { yaw += 2 * .pi }
            }
        }
        lastYaw = yaw
        let bodyQ = simd_quatf(angle: yaw, axis: [0, 1, 0])
        var pose: [MAJoint: SIMD3<Float>] = [:]

        // 躯干
        var spineWorld = bodyQ
        if let neck = f[.neck], let sl = f[.shoulderL], let sr = f[.shoulderR] {
            // 髋→躯干关节有 0.07 m 固定偏移（不随躯干旋转），先换算到骨架尺寸再扣掉
            let upL = bodyQ.inverse.act(neck - root) * scale - SIMD3<Float>(0, 0.07, 0)
            let leftL = bodyQ.inverse.act(sl - sr)
            if simd_length(upL) > 1e-4 {
                let q = PoseRetargeter.quat(x: leftL, y: upL)
                pose[.spine] = PoseRetargeter.euler(q)
                spineWorld = bodyQ * q
            }
        }
        // 头
        if let neck = f[.neck], let head = f[.head], simd_length(head - neck) > 1e-4 {
            let d = simd_normalize(spineWorld.inverse.act(head - neck))
            pose[.head] = PoseRetargeter.euler(simd_quatf(from: [0, 1, 0], to: d))
        }
        // 手臂（父节点为躯干）、腿（父节点为身体 / 髋）
        let limbs: [(MAJoint, MAJoint, BodyPoint, BodyPoint, BodyPoint, simd_quatf, Bool)] = [
            (.shoulderL, .elbowL, .shoulderL, .elbowL, .wristL, spineWorld, true),
            (.shoulderR, .elbowR, .shoulderR, .elbowR, .wristR, spineWorld, true),
            (.hipL, .kneeL, .hipL, .kneeL, .ankleL, bodyQ, false),
            (.hipR, .kneeR, .hipR, .kneeR, .ankleR, bodyQ, false),
        ]
        for (rootJ, midJ, a, b, c, parent, forward) in limbs {
            guard let (q, bend) = limb(rootJ, parent: parent, a: f[a], b: f[b], c: f[c], bendForward: forward) else { continue }
            var e = PoseRetargeter.euler(q)
            e.x = min(rootJ.xRange.upperBound, max(rootJ.xRange.lowerBound, e.x))
            pose[rootJ] = e
            // 肘：x < 0 弯曲；膝：x > 0 弯曲
            let x: Float = forward ? -bend : bend
            pose[midJ] = SIMD3(min(midJ.xRange.upperBound, max(midJ.xRange.lowerBound, x)), 0, 0)
        }
        return Result(pose: pose, body: root * scale, rot: SIMD3(0, yaw, 0))
    }
}
