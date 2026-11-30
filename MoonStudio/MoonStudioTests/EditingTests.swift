import XCTest
import SceneKit
import simd
@testable import MoonStudio

@MainActor
final class EditingTests: XCTestCase {
    private func fixture(_ name: String) throws -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        return try XCTUnwrap(Bundle(for: Self.self).url(forResource: base, withExtension: ext, subdirectory: "Fixtures"), name)
    }

    // MARK: - 撤销栈

    func testHistoryUndoRedoAndCoalescing() {
        let history = EditHistory(coalesceInterval: 0.8)
        var value = 0
        let t0 = Date()
        // 连续拖动同一个滑杆 → 合并为一步
        for (i, v) in [1, 2, 3].enumerated() {
            let old = value
            value = v
            history.record("滑杆", key: "slider", now: t0.addingTimeInterval(Double(i) * 0.1),
                           undo: { value = old }, redo: { value = v })
        }
        XCTAssertEqual(history.undoStack.count, 1)
        // 另一个控件 → 新的一步
        let old = value
        value = 10
        history.record("开关", key: "toggle", now: t0.addingTimeInterval(0.5), undo: { value = old }, redo: { value = 10 })
        XCTAssertEqual(history.undoStack.count, 2)

        history.undo(); XCTAssertEqual(value, 3)
        history.undo(); XCTAssertEqual(value, 0)
        XCTAssertFalse(history.canUndo)
        history.redo(); XCTAssertEqual(value, 3)
        history.redo(); XCTAssertEqual(value, 10)
        history.undo(); XCTAssertEqual(value, 3)
        // 新修改清空重做栈
        history.record("新", undo: {}, redo: {})
        XCTAssertFalse(history.canRedo)
    }

    // MARK: - 手指变换数学

    func testManipulatorMath() {
        // X 轴在屏幕上朝右 100pt / 单位，手指右移 50pt → 沿 X 移动半个单位
        let move = Manipulator.axisMove(drag: [50, 30], axisScreen: [100, 0], axis: [1, 0, 0], unit: 2)
        XCTAssertEqual(move.x, 1, accuracy: 1e-5)
        XCTAssertEqual(move.y, 0)
        // 轴正对屏幕：不移动
        XCTAssertEqual(Manipulator.axisMove(drag: [50, 0], axisScreen: [0, 0], axis: [0, 0, 1], unit: 1), .zero)
        // 上拖 150pt 放大一倍，下拖缩小一半
        XCTAssertEqual(Manipulator.scaleFactor(drag: [0, -150]), 2, accuracy: 1e-4)
        XCTAssertEqual(Manipulator.scaleFactor(drag: [0, 150]), 0.5, accuracy: 1e-4)
        XCTAssertEqual(Manipulator.applyScale([1, 2, 3], factor: 2, axisIndex: 1), [1, 4, 3])
        // 锁 Y 轴横拖 → 绕 Y 旋转
        let q = Manipulator.rotation(drag: [157.08, 40], axis: [0, 1, 0], cameraRight: [1, 0, 0])
        XCTAssertEqual(q.angle, .pi / 2, accuracy: 1e-3)
        XCTAssertEqual(simd_dot(q.axis, [0, 1, 0]), 1, accuracy: 1e-4)
    }

    // MARK: - 文档级撤销

    func testDocumentUndoTransformDeleteAndOptimize() async throws {
        let bundle = try XCTUnwrap(ModelStorage.importFiles([fixture("fox.glb")]).first)
        defer { try? FileManager.default.removeItem(at: ModelStorage.root.appending(path: bundle.folderName)) }
        let record = ModelRecord(name: "Fox", format: .glb, folderName: bundle.folderName,
                                 mainFileName: bundle.mainRelativePath, fileSize: bundle.size)
        let doc = SceneDocument(record: record)
        await doc.load(profile: .mobile)
        let scene = try XCTUnwrap(doc.scene)
        let node = try XCTUnwrap(doc.rootNodes.first)

        // 变换 → 撤销 → 重做
        doc.select(node)
        let start = [node.simdTransform]
        node.simdPosition += [1, 2, 3]
        doc.commitTransforms([node], from: start, name: "移动")
        let moved = node.simdTransform
        XCTAssertTrue(doc.canUndo)
        doc.undo()
        XCTAssertEqual(node.simdTransform, start[0])
        doc.redo()
        XCTAssertEqual(node.simdTransform, moved)

        // 选中框会加入辅助节点，但不能计入统计
        doc.tool = .move
        doc.refreshSelectionOverlay()
        XCTAssertEqual(SceneAnalyzer.analyze(scene, profile: .mobile).nodes, SceneQuery.allNodes(scene).count)

        // 删除 → 撤销
        let parent = try XCTUnwrap(node.parent)
        doc.delete(node)
        XCTAssertNil(node.parent)
        doc.undo()
        XCTAssertTrue(node.parent === parent)

        // 优化（快照撤销）
        let before = try XCTUnwrap(doc.report).triangles
        _ = doc.apply([OptimizationAction(kind: .downscaleTextures, value: 256, reason: "")])
        XCTAssertLessThanOrEqual(try XCTUnwrap(doc.report).maxTextureSize, 256)
        doc.undo()
        XCTAssertGreaterThan(try XCTUnwrap(doc.report).maxTextureSize, 256)
        XCTAssertEqual(try XCTUnwrap(doc.report).triangles, before)
        XCTAssertEqual(try XCTUnwrap(doc.report).bones, 24)
    }

    // MARK: - GLB 导出

    private func exportDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "glb-export", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func roundTrip(_ scene: SCNScene, name: String) async throws -> (ModelReport, ModelReport, [String: Any]) {
        let before = SceneAnalyzer.analyze(scene, profile: .mobile)
        let url = try exportDir().appending(path: "\(name).glb")
        let summary = try GLBExporter.export(scene, to: url)
        print("GLBEXPORT \(name) size \(ModelStorage.fileSize(url)) \(summary)")
        let json = try XCTUnwrap(GLTFInspector.json(url))
        // 动画时间戳必须严格递增（glTF Validator: ACCESSOR_ANIMATION_INPUT_NON_INCREASING）
        if let anims = json["animations"] as? [[String: Any]], let accessors = json["accessors"] as? [[String: Any]] {
            for a in anims {
                for sampler in (a["samplers"] as? [[String: Any]]) ?? [] {
                    let input = try XCTUnwrap(sampler["input"] as? Int)
                    let mn = try XCTUnwrap((accessors[input]["min"] as? [Double])?.first)
                    let mx = try XCTUnwrap((accessors[input]["max"] as? [Double])?.first)
                    XCTAssertEqual(mn, 0, accuracy: 1e-6)
                    XCTAssertGreaterThan(mx, mn)
                }
            }
        }
        try GLTFInspector.checkSupported(url)
        let back = try await SceneLoader.load(url: url)
        let after = SceneAnalyzer.analyze(back, profile: .mobile)
        print("GLBEXPORT \(name) before tris \(before.triangles) bones \(before.bones) anims \(before.animations) tex \(before.textures) h \(before.heightMeters)")
        print("GLBEXPORT \(name) after  tris \(after.triangles) bones \(after.bones) anims \(after.animations) tex \(after.textures) h \(after.heightMeters)")
        XCTAssertEqual(after.triangles, before.triangles, name)
        XCTAssertEqual(after.bones, before.bones, name)
        XCTAssertEqual(after.animations, before.animations, name)
        XCTAssertEqual(after.textures > 0, before.textures > 0, name)
        XCTAssertEqual(after.heightMeters, before.heightMeters, accuracy: max(0.01, before.heightMeters * 0.02), name)
        // 导出不能改变原场景的姿态
        XCTAssertEqual(SceneAnalyzer.analyze(scene, profile: .mobile).heightMeters, before.heightMeters, accuracy: 1e-4, name)
        return (before, after, json)
    }

    func testGLBExportFoxRoundTrip() async throws {
        let scene = try await SceneLoader.load(url: fixture("tripo-style-draco-webp.glb"))
        let (_, _, json) = try await roundTrip(scene, name: "fox")
        let animations = try XCTUnwrap(json["animations"] as? [[String: Any]])
        XCTAssertEqual(animations.count, 3)
        for a in animations {
            XCTAssertGreaterThan((a["channels"] as? [Any])?.count ?? 0, 5, "动画 \(a["name"] ?? "") 没有采样到关键帧")
        }
        XCTAssertEqual((json["skins"] as? [Any])?.count, 1)
    }

    func testGLBExportFBXRoundTrip() async throws {
        let bundle = try XCTUnwrap(ModelStorage.importFiles([fixture("samba-fbx.zip")]).first)
        defer { try? FileManager.default.removeItem(at: ModelStorage.root.appending(path: bundle.folderName)) }
        let scene = try await SceneLoader.load(url: bundle.mainURL)
        let (_, after, json) = try await roundTrip(scene, name: "samba")
        XCTAssertEqual(after.heightMeters, 1.8, accuracy: 0.05)
        let animations = try XCTUnwrap(json["animations"] as? [[String: Any]])
        XCTAssertEqual(animations.count, 1)
        XCTAssertGreaterThan((animations[0]["channels"] as? [Any])?.count ?? 0, 40)
    }

    func testGLBExportSeraphRoundTrip() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Moon-Seraph", withExtension: "glb"))
        let scene = try await SceneLoader.load(url: url)
        _ = try await roundTrip(scene, name: "seraph")
    }
}
