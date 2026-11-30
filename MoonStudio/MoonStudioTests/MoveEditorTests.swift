import XCTest
import simd
@testable import MoonStudio

/// 打击动作编辑器：模板、Moon Action 动画器移植、文件格式、编辑操作、人偶。
@MainActor
final class MoveEditorTests: XCTestCase {
    private func preset(_ id: String) throws -> MAMove {
        try XCTUnwrap(MovePresets.moves.first { $0.id == id }, id)
    }

    func testPresetsMatchMoonActionSource() throws {
        let pack = try XCTUnwrap(MovePresets.pack, "MoonActionPresets.moonmoves 没有打包进 App")
        XCTAssertEqual(pack.moves.count, 83)
        XCTAssertEqual(MovePresets.moves.count, pack.moves.count, "每个内置招式都必须通过校验")
        let jab = try preset("jab")
        XCTAssertEqual(jab.impact, 0.1)
        XCTAssertEqual(jab.keys[0].t, 0.05)
        XCTAssertEqual(jab.keys[0].pose[.spine], SIMD3(0.12, 0.18, 0))
        XCTAssertEqual(jab.keys[1].ease, .snap)
        XCTAssertEqual(jab.hitReact, .head)
        XCTAssertEqual(try preset("roundhouse").hitReact, .spin)
        XCTAssertEqual(MovePresets.stance()[.elbowR], SIMD3(-1.95, 0, 0))
    }

    /// 与 Moon Action 的 AnimationTests.testStrikeReachesImpactPoseOnImpactFrame / testStrikeSettlesBackToGuard 相同的断言。
    func testEvaluatorMatchesMoonActionAnimator() throws {
        let jab = try preset("jab")
        let ev = MoveEvaluator(jab)
        let atImpact = ev.sample(at: jab.impact)
        let arm = try XCTUnwrap(atImpact.pose[.shoulderL]).x
        XCTAssertLessThanOrEqual(arm, -1.6, "arm fully extended (or further) at impact")
        XCTAssertGreaterThan(arm, -1.85, "overshoot stays controlled")
        XCTAssertEqual(try XCTUnwrap(atImpact.pose[.elbowL]).x, 0, accuracy: 0.12)
        XCTAssertLessThanOrEqual(try XCTUnwrap(atImpact.pose[.elbowL]).x, 0.001)
        XCTAssertEqual(try XCTUnwrap(ev.sample(at: jab.impact + 0.07).pose[.shoulderL]).x, -1.6, accuracy: 0.1, "settles back")

        let cross = try preset("cross")
        let end = MoveEvaluator(cross).sample(at: cross.duration + cross.blendOut + 0.4)
        for j in [MAJoint.shoulderR, .elbowR, .shoulderL] {
            XCTAssertEqual(try XCTUnwrap(end.pose[j]).x, try XCTUnwrap(MoveEvaluator.defaultStance[j]).x, accuracy: 0.12, "\(j) back in guard")
        }

        let spin = try preset("spinKick")
        let after = MoveEvaluator(spin).sample(at: spin.duration + spin.blendOut + 0.3)
        XCTAssertLessThan(abs(remainder(after.rot.y, 2 * .pi)), 0.05, "spin ends on a whole turn")
    }

    func testMirrorAndFileRoundTrip() throws {
        let jab = try preset("jab")
        let m = jab.mirrored()
        XCTAssertEqual(m.keys[1].pose[.shoulderR], SIMD3(-1.62, 0, -0.05))
        XCTAssertEqual(m.keys[1].pose[.shoulderL], SIMD3(-0.9, 0, 0.3), "右肩的值镜像到左肩")
        XCTAssertEqual(m.mirrored(), jab, "镜像两次回到原样")

        var custom = jab
        custom.id = "jabCustom"
        custom.name = "改良刺拳"
        custom.hitStop = 0.08
        custom.shake = 0.05
        let back = try XCTUnwrap(MoveLibrary.parse(custom.jsonData()).first)
        XCTAssertEqual(back.file, custom.file)
        XCTAssertEqual(back.hitStop, 0.08)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: custom.jsonData()) as? [String: Any])
        XCTAssertEqual(json["format"] as? String, "moonaction.move")
        XCTAssertEqual(json["version"] as? Int, 1)
    }

    func testValidationMatchesMoonActionRules() throws {
        var m = try preset("jab")
        m.impact = 0.11
        XCTAssertThrowsError(try m.validate(), "命中帧不在关键帧上")
        m.impact = 0
        XCTAssertThrowsError(try m.validate(), "打击招式需要命中帧")
        m = try preset("jab")
        m.id = "bad id"
        XCTAssertThrowsError(try m.validate())
        m = try preset("jab")
        m.keys[1].t = 0.01
        XCTAssertThrowsError(try m.validate(), "时间必须递增")
        XCTAssertNoThrow(try MoveEditorModel.blank().validate())
    }

    func testEditorOperationsAndUndo() throws {
        let model = MoveEditorModel(move: MoveEditorModel.blank())
        XCTAssertEqual(model.move.keys.count, 3)

        model.playhead = 0.09
        model.addKey()
        XCTAssertEqual(model.move.keys.map(\.t), [0.06, 0.09, 0.12, 0.2])
        XCTAssertEqual(model.selectedKey, 1)

        // 拖动关键帧不能越过相邻帧；命中帧跟着关键帧走
        model.moveKey(2, to: 0.5)
        XCTAssertEqual(model.move.keys[2].t, 0.19, accuracy: 1e-9)
        XCTAssertEqual(model.move.impact, 0.19, accuracy: 1e-9)

        // 连续调整同一关节合并为一步
        model.selectKey(1)
        model.selectedJoint = .shoulderL
        let before = model.move
        for i in 1...5 { model.setJoint(.shoulderL, SIMD3(-0.2 * Float(i), 0, 0.3)) }
        model.undo()
        XCTAssertEqual(model.move, before)
        model.redo()
        XCTAssertEqual(model.move.keys[1].pose[.shoulderL], SIMD3(-1.0, 0, 0.3))

        // 肘 / 膝限位
        model.setJoint(.elbowL, SIMD3(1.0, 0, 0))
        XCTAssertEqual(model.move.keys[1].pose[.elbowL]?.x, 0)

        model.selectKey(0)
        model.setImpactToSelected()
        XCTAssertEqual(model.move.impact, 0.06)
        XCTAssertEqual(model.move.keys[0].ease, .snap)
        XCTAssertNoThrow(try model.move.validate())

        model.deleteKey()
        XCTAssertEqual(model.move.impact, 0, "删除命中帧后需要重新设置")
        XCTAssertThrowsError(try model.move.validate())
    }

    func testPlaybackFiresImpactWithHitStop() throws {
        let model = MoveEditorModel(move: try preset("hook"))
        var reactions: [MAHitReact] = []
        model.onImpact = { r, _ in reactions.append(r) }
        model.loopPlayback = false
        model.selectKey(nil)
        model.playhead = 0
        model.play()
        var frames = 0
        while model.isPlaying && frames < 2000 { model.tick(1.0 / 120); frames += 1 }
        XCTAssertEqual(reactions, [.spin])
        XCTAssertGreaterThan(Double(frames) / 120, model.totalDuration, "顿帧让总时长变长")
    }

    func testMannequinMatchesMoonActionSkeleton() throws {
        let m = Mannequin()
        m.apply(pose: MoveEvaluator.defaultStance)
        // 站姿：头顶高度约 2.1 m，左拳在 +X 侧
        let head = try XCTUnwrap(m.joints[.head]).simdWorldPosition
        XCTAssertEqual(head.y, 0.28 + 0.95 + 0.07 + 0.74, accuracy: 0.15)
        let jab = try preset("jab")
        m.apply(MoveEvaluator(jab).sample(at: jab.impact))
        let fist = m.fistL.simdWorldPosition
        XCTAssertGreaterThan(fist.z, 0.45, "刺拳命中时左拳在身前")
        XCTAssertEqual(fist.y, 1.65, accuracy: 0.35, "拳头约在肩高")
    }

    func testPackExportAssignsFighters() throws {
        var strike = MoveEditorModel.blank()
        strike.id = "packStrike"
        var finisher = try preset("uppercut")
        finisher.id = "packFinisher"
        let url = try MoveLibrary.exportPack([strike, finisher], name: "测试包", fighters: ["kai"])
        let pack = try JSONDecoder().decode(MovePack.self, from: Data(contentsOf: url))
        XCTAssertEqual(pack.format, "moonaction.moves")
        XCTAssertEqual(pack.assign, [MoveAssignment(fighters: ["kai"], strikes: ["packStrike"], finishers: ["packFinisher"])])
        XCTAssertEqual(try MoveLibrary.parse(Data(contentsOf: url)).count, 2)
    }
}
E
echo ok