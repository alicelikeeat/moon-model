import SwiftUI
import SwiftData

@main
struct MoonStudioApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(for: ModelRecord.self)
    }
}

struct RootView: View {
    /// 从「文件」App 共享 / 打开方式传进来的文件。
    @State private var incoming: [URL] = []
    @State private var incomingMoves: [MAMove] = []
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            Tab("模型库", systemImage: "cube.transparent", value: 0) {
                LibraryView(incoming: $incoming)
            }
            Tab("招式", systemImage: "figure.boxing", value: 2) {
                MovesView(incoming: $incomingMoves)
            }
            Tab("设置", systemImage: "gearshape", value: 1) {
                SettingsView()
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .onOpenURL { url in
            // Moon Action 招式文件进「招式」页，其他进模型库
            if ["moonmove", "moonmoves"].contains(url.pathExtension.lowercased()) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url), let moves = try? MoveLibrary.parse(data) {
                    tab = 2
                    incomingMoves = moves
                }
                return
            }
            tab = 0
            incoming = [url]
        }
    }
}
