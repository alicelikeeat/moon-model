import XCTest
import SceneKit
import simd
@testable import MoonStudio

/// 视频模仿：用人偶正向运动学生成「已知答案」的关键点，验证换算与生成招式（不依赖 Vision，模拟器也能跑）。
@MainActor
final class VideoImitationTests: XCTestCase {
    /// 从人偶读出与 Vision 相同的关键点（髋中、肩中、头顶、肩肘腕、髋膝踝）。
    private func bodyFrame(_ m: Mannequin) -> BodyFrame {
        func w(_ n: SCNNode, _ offset: SIMD3<Float> = .zero) -> SIMD3<Float> { n.simdConvertPosition(offset, to: nil) }
        let j = m.joints
        let sl = w(j[.shoulderL]!), sr = w(j[.shoulderR]!)
        return [
            .root: w(m.hips), .neck: (sl + sr) / 2, .head: w(j[.head]!, [0, 0.25, 0]),
            .shoulderL: sl, .elbowL: w(j[.elbowL]!), .wristL: w(m.fistL),
            .shoulderR: sr, .elbowR: w(j[.elbowR]!), .wristR: w(m.fistR),
            .hipL: w(j[.hipL]!), .kneeL: w(j[.kneeL]!), .ankleL: w(j[.kneeL]!, [0, -0.44, 0]),
            .hipR: w(j[.hipR]!), .kneeR: w(j[.kneeR]!), .ankleR: w(j[.kneeR]!, [0, -0.44, 0]),
        ]
    }

    private func assertClose(_ a: BodyFrame, _ b: BodyFrame, _ points: [BodyPoint], tol: Float, _ msg: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        for p in points {
            guard let x = a[p], let y = b[p] else { XCTFail("missing \(p)", file: file, line: line); continue }
            XCTAssertLessThan(simd_distance(x, y), tol, "\(msg): \(p) 偏差 \(simd_distance(x, y)) m", file: file, line: line)
        }
    }

    func testRetargetRoundTripReproducesLimbPositions() throws {
        let m = Mannequin(showHandles: false)
        m.apply(pose: MoveEvaluator.defaultStance)
        let reference = bodyFrame(m)
        var retargeter = try XCTUnwrap(PoseRetargeter(reference: reference))
        XCTAssertEqual(retargeter.scale, 1, accuracy: 0.01, "人偶腿长 = 骨架腿长")

        let cases: [(String, [MAJoint: SIMD3<Float>], SIMD3<Float>, Float)] = [
            ("站姿", MoveEvaluator.defaultStance, .zero, 0),
            ("刺拳命中", MoveEvaluator(MovePresets.moves.first { $0.id == "jab" }!).sample(at: 0.1).pose, [0, -0.03, 0.2], 0),
            ("回旋踢 + 转身", MoveEvaluator(MovePresets.moves.first { $0.id == "roundhouse" }!).sample(at: 0.15).pose, [0, 0.04, 0.12], -0.7),
            ("上勾拳蹲起", MoveEvaluator(MovePresets.moves.first { $0.id == "uppercut" }!).sample(at: 0.08).pose, [0, -0.2, 0], 0.4),
        ]
        let points: [BodyPoint] = [.shoulderL, .shoulderR, .elbowL, .elbowR, .wristL, .wristR, .kneeL, .kneeR, .ankleL, .ankleR, .neck]
        for (name, pose, body, yaw) in cases {
            m.apply(pose: pose, body: body, rot: [0, yaw, 0])
            let target = bodyFrame(m)
            let r = try XCTUnwrap(retargeter.retarget(target), name)
            XCTAssertEqual(r.rot.y, yaw, accuracy: 0.02, "\(name) 转身")
            XCTAssertLessThan(simd_distance(r.body, body), 0.02, "\(name) 身体位移")
            let check = Mannequin(showHandles: false)
            check.apply(pose: r.pose, body: r.body, rot: r.rot)
            assertClose(bodyFrame(check), target, points, tol: 0.03, name)
        }
    }

    func testRetargetHandlesMirrorAndMissingJoints() throws {
        let m = Mannequin(showHandles: false)
        m.apply(pose: MoveEvaluator.defaultStance)
        var retargeter = try XCTUnwrap(PoseRetargeter(reference: bodyFrame(m)))
        let jab = MoveEvaluator(MovePresets.moves.first { $0.id == "jab" }!).sample(at: 0.1).pose
        m.apply(pose: jab)
        let original = m.fistL.simdWorldPosition
        let r = try XCTUnwrap(retargeter.retarget(bodyFrame(m), mirror: true))
        // 镜像后用右手出拳：右拳位置 = 原左拳位置的左右镜像
        let check = Mannequin(showHandles: false)
        check.apply(pose: r.pose, body: r.body, rot: r.rot)
        let fist = check.fistR.simdWorldPosition
        XCTAssertGreaterThan(fist.z, 0.45)
        XCTAssertLessThan(simd_distance(fist, SIMD3(-original.x, original.y, original.z)), 0.03)

        var partial = bodyFrame(m)
        partial[.wristL] = nil
        partial[.ankleR] = nil
        let p = try XCTUnwrap(retargeter.retarget(partial))
        XCTAssertNil(p.pose[.elbowL], "缺手腕时不猜肘部")
        XCTAssertNotNil(p.pose[.shoulderR])
    }

    /// 把 Moon Action 的直拳按 60 fps「拍成视频」（人偶关键点 + 随机丢帧），再生成招式。
    func testBuildMoveFromSyntheticClip() throws {
        let cross = try XCTUnwrap(MovePresets.moves.first { $0.id == "cross" })
        let ev = MoveEvaluator(cross)
        let m = Mannequin(showHandles: false)
        var frames: [BodyFrame?] = []
        var times: [Double] = []
        let fps = 60.0
        let total = ev.totalDuration
        var i = 0
        while Double(i) / fps <= total {
            let t = Double(i) / fps
            m.apply(ev.sample(at: t))
            frames.append(i % 9 == 5 ? nil : bodyFrame(m))   // 模拟识别失败
            times.append(t)
            i += 1
        }
        let out = try MotionToMove.build(frames: frames, times: times, fps: fps, options: .init(name: "视频直拳"))
        XCTAssertNoThrow(try out.move.validate())
        XCTAssertEqual(out.move.category, .strike)
        XCTAssertLessThanOrEqual(out.move.keys.count, 10)
        XCTAssertGreaterThanOrEqual(out.move.keys.count, 3)
        XCTAssertEqual(out.effector, .wristR, "直拳用右手")
        // 命中帧接近原招式的命中时间（原招式从 t=0 开始，生成的招式第一帧在 0.06）
        XCTAssertEqual(out.move.impact - 0.06, cross.impact, accuracy: 0.06)
        XCTAssertEqual(out.move.hitReact, .head)

        // 生成的招式（不加工）在命中帧的右拳位置与原视频一致
        m.apply(ev.sample(at: times[out.impactFrame]))
        let expected = m.fistR.simdWorldPosition
        let gen = Mannequin(showHandles: false)
        gen.apply(MoveEvaluator(out.move, juice: false).sample(at: out.move.impact))
        XCTAssertLessThan(simd_distance(gen.fistR.simdWorldPosition, expected), 0.06)
    }

    func testUpDirectionSnapsToCameraAxis() {
        XCTAssertEqual(MotionToMove.snapToAxis(simd_normalize(SIMD3(0.1, 0.98, -0.15))), SIMD3(0, 1, 0))
        XCTAssertEqual(MotionToMove.snapToAxis(simd_normalize(SIMD3(-0.9, 0.2, 0.1))), SIMD3(-1, 0, 0), "横握手机")
    }

    func testKeyframeReductionKeepsImpactAndEnds() {
        // 一条平滑曲线中间有个尖峰：必须保留首尾和尖峰
        var samples: [MoveEvaluator.Sample] = []
        var times: [Double] = []
        for i in 0..<40 {
            var pose = MoveEvaluator.defaultStance
            pose[.shoulderR] = [i == 20 ? -1.6 : -0.75, 0, -0.35]
            samples.append(.init(pose: pose, body: .zero, rot: .zero))
            times.append(Double(i) / 30)
        }
        let keys = MotionToMove.reduce(samples, times: times, must: [0, 20, 39], maxKeys: 10, tolerance: 0.1)
        XCTAssertTrue(keys.contains(0) && keys.contains(20) && keys.contains(39))
        XCTAssertLessThanOrEqual(keys.count, 10)
    }
}
