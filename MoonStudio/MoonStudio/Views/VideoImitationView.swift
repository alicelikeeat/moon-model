import SwiftUI
import PhotosUI
import AVKit
import UniformTypeIdentifiers

/// 相册视频 → 临时文件。
struct PickedVideo: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { video in
            SentTransferredFile(video.url)
        } importing: { received in
            let dir = FileManager.default.temporaryDirectory.appending(path: "VideoImport", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appending(path: "\(UUID().uuidString).\(received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension)")
            try FileManager.default.copyItem(at: received.file, to: dest)
            return PickedVideo(url: dest)
        }
    }
}

/// 看视频模仿动作：选视频 → 截取片段 → 逐帧识别 3D 姿态 → 生成招式 → 在编辑器里微调。
struct VideoImitationView: View {
    var onMove: (MAMove) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var photoItem: PhotosPickerItem?
    @State private var showFiles = false
    @State private var videoURL: URL?
    @State private var player: AVPlayer?
    @State private var duration = 0.0
    @State private var start = 0.0
    @State private var end = 1.5
    @State private var fps = 30.0
    @State private var options = MotionToMove.Options()
    @State private var progress: Double?
    @State private var output: MotionToMove.Output?
    @State private var detected = 0.0
    @State private var error: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                if let player {
                    Section {
                        VideoPlayer(player: player)
                            .frame(height: 260)
                            .listRowInsets(EdgeInsets())
                    }
                    Section {
                        LabeledSlider(title: "开始", value: Binding(get: { start }, set: { v in
                            start = min(v, max(0, duration - 0.2))
                            if end - start > 5 { end = start + 5 }
                            if end <= start + 0.2 { end = min(duration, start + 0.5) }
                            seek(start)
                        }), range: 0...max(0.01, duration), format: "%.2f s")
                        LabeledSlider(title: "结束", value: Binding(get: { end }, set: { v in
                            end = max(min(v, duration), start + 0.2)
                            if end - start > 5 { start = end - 5 }
                            seek(end)
                        }), range: 0...max(0.01, duration), format: "%.2f s")
                        Text(String(format: "片段 %.2f 秒（一招通常 0.3–2 秒，最长 5 秒）", end - start))
                            .font(.footnote).foregroundStyle(.secondary)
                    } header: {
                        Text("截取动作片段")
                    }
                    Section {
                        Picker("采样", selection: $fps) {
                            Text("30 fps").tag(30.0)
                            Text("60 fps（慢动作视频更准）").tag(60.0)
                        }
                        Toggle("左右镜像", isOn: $options.mirror)
                        Toggle("提取身体位移（冲刺 / 跳起）", isOn: $options.extractBody)
                        TextField("招式名称", text: $options.name)
                        LabeledSlider(title: "精简程度", value: Binding(get: { Double(options.tolerance) }, set: { options.tolerance = Float($0) }),
                                      range: 0.05...0.3, format: "%.2f")
                    } header: {
                        Text("选项")
                    } footer: {
                        Text("精简程度越大，关键帧越少、越好改；越小越贴近原视频。")
                    }
                    Section {
                        if let progress {
                            ProgressView(value: progress) { Text("正在识别 3D 姿态… \(Int(progress * 100))%") }
                            Button("取消", role: .cancel) { task?.cancel() }
                        } else {
                            Button {
                                run()
                            } label: {
                                Label("识别并生成招式", systemImage: "figure.boxing").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glassProminent)
                            .listRowBackground(Color.clear)
                        }
                    }
                }

                if let output {
                    Section("结果") {
                        LabeledContent("识别成功的帧", value: "\(Int(detected * 100))%")
                        LabeledContent("关键帧", value: "\(output.move.keys.count) 个")
                        LabeledContent("命中帧", value: String(format: "%.2f s（%@）", output.move.impact, effectorName(output.effector)))
                        LabeledContent("受击反应", value: (output.move.hitReact ?? .head).title)
                        if detected < 0.7 {
                            Label("识别率偏低：请用全身入镜、光线充足、动作不太快的视频，结果需要在编辑器里多修一下。",
                                  systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                        }
                        Button {
                            onMove(output.move)
                        } label: {
                            Label("在编辑器中打开", systemImage: "slider.horizontal.below.rectangle").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .listRowBackground(Color.clear)
                    }
                }

                Section {
                    PhotosPicker(selection: $photoItem, matching: .videos) {
                        Label(videoURL == nil ? "从相册选视频" : "换一个视频", systemImage: "photo.on.rectangle")
                    }
                    Button { showFiles = true } label: { Label("从「文件」选视频", systemImage: "folder") }
                } footer: {
                    Text("全部在手机上识别，不会上传视频。侧面或 45° 角、全身入镜、60 fps 慢动作视频效果最好。需要 iOS 17 以上的真机。")
                }

                if let error {
                    Section { Label(error, systemImage: "xmark.octagon").foregroundStyle(.red) }
                }
            }
            .navigationTitle("看视频模仿动作")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { task?.cancel(); dismiss() } }
            }
            .onChange(of: photoItem) {
                guard let photoItem else { return }
                Task {
                    do {
                        if let video = try await photoItem.loadTransferable(type: PickedVideo.self) { await load(video.url) }
                    } catch {
                        self.error = "无法读取这个视频：\(error.localizedDescription)"
                    }
                }
            }
            .sheet(isPresented: $showFiles) {
                DocumentPicker(onPick: { urls in
                    showFiles = false
                    if let url = urls.first { Task { await load(url) } }
                }, onCancel: { showFiles = false })
                .ignoresSafeArea()
            }
        }
    }

    private func effectorName(_ p: BodyPoint) -> String {
        switch p {
        case .wristL: return "左手"
        case .wristR: return "右手"
        case .ankleL: return "左脚"
        case .ankleR: return "右脚"
        default: return "身体"
        }
    }

    private func seek(_ t: Double) {
        player?.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    @MainActor
    private func load(_ url: URL) async {
        error = nil
        output = nil
        videoURL = url
        duration = await VideoPoseExtractor.duration(of: url)
        guard duration > 0 else { error = "无法读取视频时长，可能不是视频文件。"; return }
        start = 0
        end = min(duration, 1.5)
        player = AVPlayer(url: url)
    }

    private func run() {
        guard let url = videoURL else { return }
        error = nil
        output = nil
        progress = 0
        let (s, e, rate, opts) = (start, end, fps, options)
        task = Task { @MainActor in
            defer { progress = nil }
            do {
                let result = try await VideoPoseExtractor.extract(url: url, start: s, end: e, fps: rate) { p in
                    Task { @MainActor in progress = p }
                }
                detected = result.detectedRatio
                output = try MotionToMove.build(frames: result.frames.map { $0?.points }, times: result.times, fps: rate, options: opts)
            } catch is CancellationError {
                error = "已取消"
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
