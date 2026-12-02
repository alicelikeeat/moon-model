import XCTest
import SceneKit
import simd
@testable import MoonStudio

/// 模型 × 招式：人形模型绑定到 Moon Rig、正向同步、反向读取、模型动画转招式、编辑器预览。
@MainActor
final class ModelActorTests: XCTestCase {
    private var cleanup: [URL] = []

    override func tearDown() async throws {
        for u in cleanup { try? FileManager.default.removeItem(at: u) }
        cleanup = []
    }

    private func fixture(_ name: String) throws -> URL {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        return try XCTUnwrap(Bundle(for: Self.self).url(forResource: base, withExtension: ext, subdirectory: "Fixtures"), name)
    }

    /// Mixamo 的 Samba（FBX zip，带骨骼和一段舞蹈动画）。
    private func sambaURL() throws -> URL {
        let bundle = try XCTUnwrap(ModelStorage.importFiles([fixture("samba-fbx.zip")]).first)
        cleanup.append(ModelStorage.root.appending(path: bundle.folderName))
        return bundle.mainURL
    }

    private func samba() async throws -> ModelActor {
        try await ModelActor.load(url: sambaURL(), name: "samba")
    }

    private static func angle(_ a: simd_quatf, _ b: simd_quatf) -> Float {
        2 * acos(min(1, abs(simd_dot(a.vector, b.vector))))
    }

    func testBindsMixamoAndStandsOnTheFloor() async throws {
        let actor = try await samba()
        XCTAssertEqual(actor.mappedJoints.count, MAJoint.allCases.count, "Mixamo 骨骼应全部匹配")
        XCTAssertEqual(actor.clips.count, 1, "应保留模型自带的动画")
        let m = Mannequin()
        let scene = SCNScene()
        scene.rootNode.addChildNode(m.root)
        scene.rootNode.addChildNode(actor.anchor)
        m.apply(pose: [:])
        actor.follow(m)
        let hips = try XCTUnwrap(actor.binding.bones["hips"])
        let y = hips.simdWorldPosition.y
        print("MODELACTOR scale \(actor.scale) hips y \(y)")
        XCTAssertEqual(y, Mannequin.hover + 0.95, accuracy: 0.12, "模型髋高应与人偶对齐")
        // 脚应接近地面
        let foot = try XCTUnwrap(actor.binding.bones["footL"])
        XCTAssertLessThan(foot.simdWorldPosition.y, 0.3)
        XCTAssertGreaterThan(foot.simdWorldPosition.y, -0.1)
    }

    func testModelFollowsMannequin() async throws {
        let actor = try await samba()
        let m = Mannequin()
        let scene = SCNScene()
        scene.rootNode.addChildNode(m.root)
        scene.rootNode.addChildNode(actor.anchor)
        let hand = try XCTUnwrap(actor.binding.bones["handR"])
        m.apply(pose: [:])
        actor.follow(m)
        let down = hand.simdWorldPosition
        // 右臂向前平举再往上（x 负 = 前抬）
        m.apply(pose: [.shoulderR: [-2.6, 0, 0]])
        actor.follow(m)
        let up = hand.simdWorldPosition
        print("MODELACTOR hand down \(down) up \(up)")
        XCTAssertGreaterThan(up.y - down.y, 0.6, "模型的右手应跟着人偶抬起")
        // 人偶的右手和模型的右手在同一侧
        XCTAssertLessThan(up.x, 0.05)
        // 身体转身：模型整体跟着转
        m.apply(pose: [:], rot: [0, .pi / 2, 0])
        actor.follow(m)
        let fwd = actor.anchor.simdWorldOrientation.act(SIMD3<Float>(0, 0, 1))
        XCTAssertEqual(fwd.x, 1, accuracy: 0.01)
    }

    /// 正向同步后再反向读取，应得到人偶原来的关节旋转（换算是互逆的）。
    func testReadPoseInvertsSync() async throws {
        let actor = try await samba()
        let m = Mannequin()
        let scene = SCNScene()
        scene.rootNode.addChildNode(m.root)
        scene.rootNode.addChildNode(actor.anchor)
        let poses: [[MAJoint: SIMD3<Float>]] = [
            MoveEvaluator.defaultStance,
            try XCTUnwrap(MovePresets.moves.first { $0.id == "roundhouse" }).keys[1].pose.merging(MoveEvaluator.defaultStance) { a, _ in a },
            [.spine: [0.3, -0.4, 0.2], .head: [-0.2, 0.5, 0], .shoulderL: [-1.2, 0.4, 0.9], .elbowL: [-1.4, 0, 0],
             .shoulderR: [0.6, -0.3, -1.1], .elbowR: [-0.7, 0, 0], .hipL: [-1.3, 0.2, 0.3], .kneeL: [1.5, 0, 0],
             .hipR: [0.4, -0.2, -0.2], .kneeR: [0.2, 0, 0]],
        ]
        for (i, pose) in poses.enumerated() {
            m.apply(pose: pose, body: [0.1, -0.05, 0.2], rot: [0, 0.6, 0])
            actor.follow(m)
            let read = actor.binding.readPose(presentation: false)
            for j in MAJoint.allCases {
                let want = try XCTUnwrap(m.joints[j]).simdOrientation
                let got = try XCTUnwrap(read[j], "\(j) 没读到")
                let err = Self.angle(want, got)
                XCTAssertLessThan(err, 0.02, "姿势 \(i) 的 \(j) 反向误差 \(err) rad")
            }
        }
    }

    func testModelAnimationBecomesMove() async throws {
        let actor = try await samba()
        let m = Mannequin()
        let scene = SCNScene()
        scene.rootNode.addChildNode(m.root)
        scene.rootNode.addChildNode(actor.anchor)
        let clip = try XCTUnwrap(actor.clips.first)
        var o = ModelActor.ConversionOptions()
        o.category = .idle
        o.name = "Samba"
        let result = try XCTUnwrap(actor.makeMove(from: clip, options: o))
        let move = result.move
        print("MODELACTOR clip \(clip.duration)s → \(move.keys.count) keys, \(move.duration)s, impact frame \(result.impactFrame)")
        XCTAssertNoThrow(try move.validate())
        XCTAssertGreaterThanOrEqual(move.keys.count, 3)
        XCTAssertLessThanOrEqual(move.keys.count, o.maxKeys)
        XCTAssertLessThanOrEqual(move.duration, o.maxDuration + 0.2)
        XCTAssertTrue(move.loop, "待机类应循环")
        // 舞蹈：手臂 / 腿在整段里明显在动
        var range: Float = 0
        for j in [MAJoint.shoulderL, .shoulderR, .hipL, .hipR, .kneeL, .kneeR] {
            let qs = result.dense.compactMap { $0.pose[j] }.map(PoseRetargeter.quat)
            for q in qs { range = max(range, Self.angle(q, qs[0])) }
        }
        XCTAssertGreaterThan(range, 0.35, "转出来的动作几乎不动")
        // 采样结束后模型放回原位，骨骼仍能被人偶驱动
        XCTAssertTrue(actor.holder.parent === actor.anchor)
        // 关键帧可写成 .moonmove 并读回
        let back = try MAMove(file: JSONDecoder().decode(MoveFile.self, from: move.jsonData()))
        XCTAssertEqual(back.keys.count, move.keys.count)

        // 保真度：把采样帧的姿势套回人偶 → 同步到模型，骨骼方向应与动画原帧一致
        // （readPose 是 sync 的逆，见上一个测试；这里检查整个采样 → 欧拉 → 四元数链路）
        let mid = result.dense[result.dense.count / 2]
        m.apply(MoveEvaluator.Sample(pose: mid.pose, body: .zero, rot: .zero))
        actor.follow(m)
        let read = actor.binding.readPose(presentation: false)
        for (j, v) in mid.pose {
            XCTAssertLessThan(Self.angle(PoseRetargeter.quat(v), try XCTUnwrap(read[j])), 0.02, "\(j)")
        }
    }

    func testStrikeConversionFindsImpact() async throws {
        let actor = try await samba()
        let clip = try XCTUnwrap(actor.clips.first)
        var o = ModelActor.ConversionOptions()
        o.maxDuration = 1.2
        let move = try XCTUnwrap(actor.makeMove(from: clip, options: o)).move
        XCTAssertEqual(move.category, .strike)
        XCTAssertGreaterThan(move.impact, 0)
        XCTAssertTrue(move.keys.contains { abs($0.t - move.impact) < 1e-6 && $0.ease == .snap }, "命中帧应是关键帧")
        XCTAssertNoThrow(try move.validate())
    }

    func testNonHumanoidIsRejectedWithAdvice() async throws {
        do {
            _ = try await ModelActor.load(url: fixture("tripo-style-draco-webp.glb"), name: "tripo")
            XCTFail("没有人形骨骼的模型应被拒绝")
        } catch let e as ModelActor.LoadError {
            XCTAssertTrue(e.localizedDescription.contains("自动绑骨"), e.localizedDescription)
        }
    }

    /// 招式编辑器视口：选模型 → 加载 → 切换显示模式 → 播放时模型跟随。
    func testEditorCanvasPreview() async throws {
        let url = try sambaURL()
        let model = MoveEditorModel(move: try XCTUnwrap(MovePresets.moves.first { $0.id == "jab" }))
        let canvas = MoveCanvas.Coordinator(model: model)
        model.previewModel = PreviewModelRef(name: "samba", url: url)
        model.previewMode = .overlay
        canvas.updatePreview()
        XCTAssertTrue(model.previewLoading)
        for _ in 0..<200 where canvas.actor == nil && model.previewError == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(model.previewError)
        let actor = try XCTUnwrap(canvas.actor)
        XCTAssertFalse(model.previewLoading)
        XCTAssertEqual(model.previewMapped, 10)
        XCTAssertTrue(actor.anchor.parent === canvas.scene.rootNode)

        // 拖到命中帧：模型的拳头跟着出拳（刺拳是前手）
        let hands = [try XCTUnwrap(actor.binding.bones["handL"]), try XCTUnwrap(actor.binding.bones["handR"])]
        // 编辑时视口显示选中的关键帧：先选第一帧（蓄力），再选命中帧
        model.selectKey(0)
        canvas.refresh()
        let before = hands.map(\.simdWorldPosition)
        let impactKey = model.move.keys.firstIndex { abs($0.t - model.move.impact) < 1e-6 } ?? 1
        model.selectKey(impactKey)
        canvas.refresh()
        let after = hands.map(\.simdWorldPosition)
        let reach = max(after[0].z - before[0].z, after[1].z - before[1].z)
        print("MODELACTOR jab hand reach \(reach)")
        XCTAssertGreaterThan(reach, 0.15, "出拳时模型的手应向前")

        // 只看模型：人偶身体隐藏、关节球仍在
        model.previewMode = .model
        canvas.updatePreview()
        var visibleBody = 0, handles = 0
        canvas.mannequin.root.enumerateHierarchy { n, _ in
            guard n.geometry != nil else { return }
            if n.name?.hasPrefix(Mannequin.jointPrefix) == true { handles += 1 } else if !n.isHidden { visibleBody += 1 }
        }
        XCTAssertEqual(visibleBody, 0)
        XCTAssertEqual(handles, 10)
        // 并排：模型移到旁边
        model.previewMode = .side
        canvas.updatePreview()
        canvas.refresh()
        XCTAssertLessThan(actor.anchor.simdWorldPosition.x, -1)
        // 取消预览
        model.previewModel = nil
        canvas.updatePreview()
        XCTAssertNil(canvas.actor)
        XCTAssertNil(actor.anchor.parent)
    }
}
