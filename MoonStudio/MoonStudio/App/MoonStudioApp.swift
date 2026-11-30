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
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            Tab("模型库", systemImage: "cube.transparent", value: 0) {
                LibraryView(incoming: $incoming)
            }
            Tab("设置", systemImage: "gearshape", value: 1) {
                SettingsView()
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .onOpenURL { url in
            tab = 0
            incoming = [url]
        }
    }
}
