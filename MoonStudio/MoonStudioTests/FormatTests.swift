import XCTest
import SceneKit
import UIKit
@testable import MoonStudio

/// Tripo 风格 GLB（Draco / Meshopt / WebP）与 FBX ZIP 的端到端测试。
@MainActor
final class FormatTests: XCTestCase {
    private func fixture(_ name: String) throws -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        return try XCTUnwrap(Bundle(for: Self.self).url(forResource: base, withExtension: ext, subdirectory: "Fixtures"), name)
    }

    /// 缩略图里非背景像素的比例，用来确认模型确实被渲染在画面里。
    private func coverage(_ jpeg: Data?) throws -> Double {
        let image = try XCTUnwrap(jpeg.flatMap(UIImage.init(data:))?.cgImage)
        let w = 96, h = 96
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bg = (Int(0.09 * 255), Int(0.10 * 255), Int(0.14 * 255))
        var hit = 0
        for i in 0..<(w * h) {
            let d = abs(Int(pixels[i * 4]) - bg.0) + abs(Int(pixels[i * 4 + 1]) - bg.1) + abs(Int(pixels[i * 4 + 2]) - bg.2)
            if d > 30 { hit += 1 }
        }
        return Double(hit) / Double(w * h)
    }

    func testDracoPluginIsCompiledIn() {
        XCTAssertTrue(SceneLoader.dracoAvailable, "DracoSwift 头文件没有被找到，Draco GLB 将无法打开")
    }

    func testTripoStyleGLBVariants() async throws {
        let reference = try await SceneLoader.load(url: fixture("fox.glb"))
        let ref = SceneAnalyzer.analyze(reference, profile: .mobile)
        print("FORMAT fox.glb tris \(ref.triangles) bones \(ref.bones) anims \(ref.animationNames) textures \(ref.textures) height \(ref.heightMeters)")
        XCTAssertGreaterThan(ref.bones, 0)
        XCTAssertEqual(ref.animations, 3)

        for name in ["fox-draco.glb", "fox-meshopt.glb", "fox-webp.glb", "tripo-style-draco-webp.glb"] {
            let scene = try await SceneLoader.load(url: fixture(name))
            let r = SceneAnalyzer.analyze(scene, profile: .mobile)
            print("FORMAT \(name) tris \(r.triangles) bones \(r.bones) anims \(r.animations) textures \(r.textures) height \(r.heightMeters)")
            XCTAssertEqual(r.triangles, ref.triangles, name)
            XCTAssertEqual(r.bones, ref.bones, name)
            XCTAssertEqual(r.animations, ref.animations, name)
            XCTAssertGreaterThan(r.textures, 0, "\(name) 贴图丢失")
            XCTAssertEqual(r.heightMeters, ref.heightMeters, accuracy: max(0.01, ref.heightMeters * 0.02), name)
            let cov = try coverage(Thumbnailer.snapshot(scene))
            print("FORMAT \(name) thumbnail coverage \(cov)")
            XCTAssertGreaterThan(cov, 0.03, "\(name) 缩略图里看不到模型")
        }
    }

    func testFBXZipImport() async throws {
        let bundles = try ModelStorage.importFiles([fixture("samba-fbx.zip")])
        XCTAssertEqual(bundles.count, 1)
        let bundle = try XCTUnwrap(bundles.first)
        defer { try? FileManager.default.removeItem(at: ModelStorage.root.appending(path: bundle.folderName)) }
        XCTAssertEqual(bundle.format, .fbx)
        XCTAssertEqual(bundle.mainRelativePath, "Samba Dancing/Samba Dancing.fbx")

        let scene = try await SceneLoader.load(url: bundle.mainURL)
        let r = SceneAnalyzer.analyze(scene, profile: .mobile)
        print("FORMAT samba.fbx tris \(r.triangles) verts \(r.vertices) bones \(r.bones) skinned \(r.skinnedMeshes) anims \(r.animationNames) size \(r.sizeMeters) minY \(r.minY)")
        XCTAssertEqual(r.triangles, 55_320)
        XCTAssertEqual(r.skinnedMeshes, 2)
        XCTAssertGreaterThanOrEqual(r.bones, 50)
        XCTAssertEqual(r.animations, 1)
        XCTAssertEqual(r.maxInfluences, 4)
        // CPU 蒙皮后的世界尺寸：约 1.8 m 高，脚在地面
        XCTAssertEqual(r.heightMeters, 1.80, accuracy: 0.05)
        XCTAssertEqual(r.minY, 0, accuracy: 0.05)

        let clip = try XCTUnwrap(AnimationLibrary.collect(scene).first)
        XCTAssertEqual(clip.duration, 18.2, accuracy: 0.2)

        let cov = try coverage(Thumbnailer.snapshot(scene))
        print("FORMAT samba thumbnail coverage \(cov)")
        XCTAssertGreaterThan(cov, 0.03)

        // FBX 编辑后存 SCN，骨骼与动画都要保留
        let scn = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).scn")
        try SceneExporter.write(scene, to: scn)
        let back = try await SceneLoader.load(url: scn)
        XCTAssertEqual(SceneQuery.bones(back).count, SceneQuery.bones(scene).count)
        XCTAssertEqual(AnimationLibrary.collect(back).count, 1)
    }

    func testZipWithoutModelExplains() throws {
        XCTAssertThrowsError(try ModelStorage.importFiles([fixture("no-model.zip")])) { error in
            XCTAssertTrue(error.localizedDescription.contains("没有可识别的模型"), error.localizedDescription)
        }
    }

    /// Tripo 下载的文件扩展名可能与内容不符：按内容识别。
    func testMislabeledFilesAreDetectedByContent() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // ZIP 被命名成 .glb
        let fakeGLB = dir.appending(path: "tripo_convert_zip.glb")
        try FileManager.default.copyItem(at: fixture("samba-fbx.zip"), to: fakeGLB)
        XCTAssertEqual(FileSniffer.detect(fakeGLB), .zip)
        let zipBundle = try XCTUnwrap(ModelStorage.importFiles([fakeGLB]).first)
        XCTAssertEqual(zipBundle.format, .fbx)
        _ = try await SceneLoader.load(url: zipBundle.mainURL)

        // GLB 被命名成 .fbx
        let fakeFBX = dir.appending(path: "tripo_convert_glb.fbx")
        try FileManager.default.copyItem(at: fixture("tripo-style-draco-webp.glb"), to: fakeFBX)
        let glbBundle = try XCTUnwrap(ModelStorage.importFiles([fakeFBX]).first)
        XCTAssertEqual(glbBundle.format, .glb)
        XCTAssertEqual(glbBundle.mainURL.pathExtension, "glb")
        let scene = try await SceneLoader.load(url: glbBundle.mainURL)
        XCTAssertEqual(SceneAnalyzer.analyze(scene, profile: .mobile).bones, 24)

        // 没有扩展名的 GLB
        let noExt = dir.appending(path: "download")
        try FileManager.default.copyItem(at: fixture("fox-meshopt.glb"), to: noExt)
        XCTAssertEqual(try XCTUnwrap(ModelStorage.importFiles([noExt]).first).format, .glb)

        // 下载失败得到的网页
        let html = dir.appending(path: "expired.glb")
        try Data("<!DOCTYPE html><html><body>Link expired</body></html>".utf8).write(to: html)
        XCTAssertThrowsError(try ModelStorage.importFiles([html])) { error in
            XCTAssertTrue(error.localizedDescription.contains("网页"), error.localizedDescription)
        }

        // 空文件（iCloud 未下载）
        let empty = dir.appending(path: "empty.glb")
        try Data().write(to: empty)
        XCTAssertThrowsError(try ModelStorage.importFiles([empty])) { error in
            XCTAssertTrue(error.localizedDescription.contains("空文件"), error.localizedDescription)
        }
        for b in [zipBundle, glbBundle] { try? FileManager.default.removeItem(at: ModelStorage.root.appending(path: b.folderName)) }
    }
}
