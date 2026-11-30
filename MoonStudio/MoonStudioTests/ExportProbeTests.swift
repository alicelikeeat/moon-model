import XCTest
import SceneKit
import SceneKit.ModelIO
import ModelIO
@testable import MoonStudio

/// 诊断：两条 USDZ 导出路径，各自在新进程里第一个运行。
@MainActor
final class ExportProbeTests: XCTestCase {
    private func load() async throws -> SCNScene {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Moon-Seraph", withExtension: "glb"))
        return try await SceneLoader.load(url: url)
    }

    private func out(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-\(name)")
    }

    func testA_SceneKitUSDZ() async throws {
        let scene = try await load()
        let url = out("sk.usdz")
        print("PROBE A start")
        SceneOptimizer.normalizeTextureContents(scene)
        let ok = scene.write(to: url, options: nil, delegate: nil, progressHandler: nil)
        print("PROBE A written", ok, ModelStorage.fileSize(url))
        let back = try SCNScene(url: url)
        print("PROBE A reload bones", SceneQuery.bones(back).count, "clips", AnimationLibrary.collect(back).count,
              "tris", SceneAnalyzer.analyze(back, profile: .mobile).triangles)
    }

    func testB_ModelIOUSDZ() async throws {
        let scene = try await load()
        let url = out("mdl.usdz")
        print("PROBE B start canExport", MDLAsset.canExportFileExtension("usdz"))
        try MDLAsset(scnScene: scene).export(to: url)
        print("PROBE B written", ModelStorage.fileSize(url))
        let back = try SCNScene(url: url)
        print("PROBE B reload bones", SceneQuery.bones(back).count, "clips", AnimationLibrary.collect(back).count,
              "tris", SceneAnalyzer.analyze(back, profile: .mobile).triangles)
    }

    func testC_SceneKitUSDZAfterSCNWrite() async throws {
        let scene = try await load()
        let scn = out("x.scn")
        try SceneExporter.write(scene, to: scn)
        let url = out("sk2.usdz")
        print("PROBE C start")
        let ok = scene.write(to: url, options: nil, delegate: nil, progressHandler: nil)
        print("PROBE C written", ok, ModelStorage.fileSize(url))
    }
}
