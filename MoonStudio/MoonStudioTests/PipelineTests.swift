import XCTest
import SceneKit
@testable import MoonStudio

/// 用仓库里的 Moon Seraph（带 30 根骨骼和翅膀动画的 GLB）跑通完整流程。
@MainActor
final class PipelineTests: XCTestCase {
    private func seraphURL() throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Moon-Seraph", withExtension: "glb"))
    }

    func testLoadAnalyzeSkeletonAndAnimation() async throws {
        let scene = try await SceneLoader.load(url: seraphURL())
        let report = SceneAnalyzer.analyze(scene, profile: .mobile)
        XCTAssertGreaterThan(report.triangles, 0)
        XCTAssertGreaterThan(report.materials, 0)
        XCTAssertGreaterThan(report.textures, 0)
        XCTAssertEqual(report.bones, 30)
        XCTAssertGreaterThan(report.skinnedMeshes, 0)
        XCTAssertTrue(report.animationNames.contains("Wings_Fold_Spread"), "\(report.animationNames)")
        print("Seraph report:", report.triangles, "tris,", report.bones, "bones, score", report.score)

        let tree = SkeletonInspector.tree(SceneQuery.bones(scene))
        XCTAssertFalse(tree.isEmpty)

        BoneOverlay.show(bones: SceneQuery.bones(scene), in: scene, selected: nil)
        XCTAssertEqual(SceneAnalyzer.analyze(scene, profile: .mobile).nodes, report.nodes, "骨骼可视化不应计入统计")
        BoneOverlay.hide(in: scene)
    }

    func testOptimizeKeepsSkeleton() async throws {
        let scene = try await SceneLoader.load(url: seraphURL())
        let before = SceneAnalyzer.analyze(scene, profile: .arQuickLook)
        let log = SceneOptimizer.apply([
            OptimizationAction(kind: .removeEmptyNodes, value: 0, reason: ""),
            OptimizationAction(kind: .mergeDuplicateMaterials, value: 0, reason: ""),
            OptimizationAction(kind: .downscaleTextures, value: 512, reason: ""),
            OptimizationAction(kind: .decimateStaticMeshes, value: 0.5, reason: ""),
            OptimizationAction(kind: .groundAndCenter, value: 0, reason: ""),
        ], to: scene)
        XCTAssertEqual(log.count, 5)
        let after = SceneAnalyzer.analyze(scene, profile: .arQuickLook)
        XCTAssertEqual(after.bones, before.bones)
        XCTAssertEqual(after.animations, before.animations)
        XCTAssertLessThanOrEqual(after.maxTextureSize, 512)
        XCTAssertLessThanOrEqual(after.triangles, before.triangles)
        XCTAssertEqual(after.minY, 0, accuracy: 0.01)
    }

    func testDecimatorReducesTriangles() {
        let sphere = SCNSphere(radius: 1)
        sphere.segmentCount = 96
        let flat = SCNGeometry(sources: sphere.sources, elements: sphere.elements)
        let tris = SceneAnalyzer.triangleCount(flat)
        let simplified = try? XCTUnwrap(MeshDecimator.decimate(flat, ratio: 0.25))
        let after = simplified.map(SceneAnalyzer.triangleCount) ?? tris
        XCTAssertLessThanOrEqual(after, tris / 4 + 1, "\(tris) → \(after)")
        XCTAssertGreaterThan(after, 0)
    }

    func testSaveSCNRoundTrip() async throws {
        let scene = try await SceneLoader.load(url: seraphURL())
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let scn = dir.appending(path: "edited.scn")
        print("STEP write scn")
        try SceneExporter.write(scene, to: scn)
        print("STEP reload scn", ModelStorage.fileSize(scn))
        let reloaded = try await SceneLoader.load(url: scn)
        XCTAssertEqual(SceneQuery.bones(reloaded).count, 30)
        XCTAssertFalse(AnimationLibrary.collect(reloaded).isEmpty)
    }

    func testExportMeshFormats() async throws {
        let scene = try await SceneLoader.load(url: seraphURL())
        XCTAssertFalse(ExportFormat.usdz.isAvailable, "USDZ 写入会在系统 USD 库内崩溃，必须保持关闭")
        for format in ExportFormat.allCases where format.isAvailable && format != .scn {
            print("STEP export", format.rawValue)
            let url = try SceneExporter.export(scene, name: "Seraph", format: format)
            XCTAssertGreaterThan(ModelStorage.fileSize(url), 0, format.rawValue)
        }
    }

    func testThumbnail() async throws {
        let scene = try await SceneLoader.load(url: seraphURL())
        print("STEP thumbnail")
        XCTAssertNotNil(Thumbnailer.snapshot(scene))
    }

    func testLocalAdvisorRespectsBudget() {
        var r = ModelReport()
        r.triangles = 400_000
        r.staticMeshTriangles = 300_000
        r.maxTextureSize = 8192
        r.oversizedTextures = 3
        r.textures = 3
        r.emptyNodes = 2
        let plan = LocalAdvisor.plan(report: r, profile: .mobile)
        let kinds = Set(plan.actions.map(\.kind))
        XCTAssertTrue(kinds.contains(.decimateStaticMeshes))
        XCTAssertTrue(kinds.contains(.downscaleTextures))
        XCTAssertTrue(kinds.contains(.removeEmptyNodes))
    }

    func testGLTFInspectorRejectsDraco() throws {
        XCTAssertNoThrow(try GLTFInspector.checkSupported(seraphURL()))

        var json = Data(#"{"asset":{"version":"2.0"},"extensionsRequired":["KHR_draco_mesh_compression"]}"#.utf8)
        while json.count % 4 != 0 { json.append(0x20) }
        var glb = Data("glTF".utf8)
        func u32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) } }
        glb += u32(2) + u32(20 + json.count) + u32(json.count) + Data("JSON".utf8) + json
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).glb")
        try glb.write(to: url)
        XCTAssertThrowsError(try GLTFInspector.checkSupported(url)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Draco"), error.localizedDescription)
        }
    }
}
