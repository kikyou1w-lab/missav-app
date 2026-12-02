import SwiftUI

struct CategoryTarget: Hashable {
    var title: String
    var path: String
}

struct CategoryView: View {
    static let categories: [CategoryTarget] = [
        CategoryTarget(title: "最近更新", path: "/en/new"),
        CategoryTarget(title: "新作上市", path: "/en/release"),
        CategoryTarget(title: "无码流出", path: "/en/uncensored-leak"),
        CategoryTarget(title: "无码 FC2", path: "/en/fc2"),
        CategoryTarget(title: "今日热门", path: "/en/today-hot"),
        CategoryTarget(title: "中文字幕", path: "/en/chinese-subtitle"),
        CategoryTarget(title: "英文字幕", path: "/en/english-subtitle"),
        CategoryTarget(title: "类型 · 美乳", path: "/en/genres/Beautiful%20Breasts"),
        CategoryTarget(title: "类型 · 巨乳", path: "/en/genres/Big%20Breasts"),
        CategoryTarget(title: "类型 · 中出", path: "/en/genres/Creampie"),
    ]

    var body: some View {
        NavigationStack {
            List(Self.categories, id: \.path) { cat in
                NavigationLink(value: cat) {
                    HStack(spacing: 12) {
                        Image(systemName: "play.rectangle")
                            .foregroundColor(.secondary)
                        Text(cat.title)
                    }
                }
            }
            .navigationTitle("分类")
            .navigationDestination(for: CategoryTarget.self) { target in
                CategoryListView(title: target.title, path: target.path)
            }
            .navigationDestination(for: VideoCard.self) { card in
                VideoDetailView(card: card, autoplay: true)
            }
        }
    }
}

/// 通用列表页：分类、类型、女优都走这里，按 path 分页拉取。
struct CategoryListView: View {
    var title: String
    var path: String

    @State private var items: [VideoCard] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var loading = false
    @State private var loadingMore = false
    @State private var error: Error?

    var body: some View {
        Group {
            if loading && items.isEmpty {
                LoadingView()
            } else if let error, items.isEmpty {
                ErrorView(error: error) { Task { await reload() } }
            } else if items.isEmpty {
                EmptyState(icon: "film", message: "这个分类下暂时没有视频")
            } else {
                ScrollView {
                    VideoGrid(items: items)
                        .padding()
                    if hasMore {
                        Button(loadingMore ? "加载中…" : "加载更多") { Task { await loadMore() } }
                            .disabled(loadingMore)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .onAppear { Task { await loadMore() } }
                    }
                }
                .refreshable { await reload() }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
    }

    private func reload() async {
        page = 1
        hasMore = true
        items = []
        await loadPage(1, replace: true)
    }

    private func loadMore() async {
        guard hasMore, !loadingMore, !items.isEmpty else { return }
        await loadPage(page + 1, replace: false)
    }

    private func loadPage(_ p: Int, replace: Bool) async {
        if replace { loading = true } else { loadingMore = true }
        defer { loading = false; loadingMore = false }
        do {
            let res = try await MissAVClient.shared.list(path: path, page: p)
            if replace {
                items = res.list
            } else {
                var seen = Set(items.map { $0.id })
                for item in res.list where !seen.contains(item.id) {
                    seen.insert(item.id)
                    items.append(item)
                }
            }
            page = res.page
            hasMore = res.hasMore
            error = nil
        } catch {
            if items.isEmpty {
                self.error = error
            }
        }
    }
}
