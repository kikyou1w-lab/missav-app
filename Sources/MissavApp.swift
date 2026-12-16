import SwiftUI

@main
struct MissavApp: App {
    @StateObject private var store = LibraryStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .modifier(PrivacyShield())
        }
    }
}

struct ContentView: View {
    var body: some View {
        TabView {
            HomeView()
                .tabItem { Label("首页", systemImage: "house") }
            CategoryView()
                .tabItem { Label("分类", systemImage: "square.grid.2x2") }
            SearchView()
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
            LibraryView()
                .tabItem { Label("我的", systemImage: "person") }
        }
    }
}
