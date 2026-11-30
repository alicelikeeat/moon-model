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
    var body: some View {
        TabView {
            Tab("模型库", systemImage: "cube.transparent") {
                LibraryView()
            }
            Tab("设置", systemImage: "gearshape") {
                SettingsView()
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
    }
}
