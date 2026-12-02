import SwiftUI

struct HomeView: View {
    @State private var home: HomeResponse?
    @State private var error: Error?
    @State private var loading = false
    @State private var heroIndex = 0
    @State private var moreItems: [VideoCard] = []
    @State private var morePage = 1
    @State private var moreHasMore = true
    @State private var loadingMore = false

    /// Hero 取首页第一节前 5 条
    var heroItems: [VideoCard] {
        guard let first = home?.sections.first else { return [] }
        return Array(first.items.prefix(5))
    }

    var body: some View {
        NavigationStack {
            Group {
                if loading && home == nil {
                    LoadingView()
                } else if let home {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            if !heroItems.isEmpty {
                                HeroCarousel(items: heroItems, index: $heroIndex)
                                    .padding(.horizontal)
                            }
                            ForEach(Array(home.sections.enumerated()), id: \.offset) { _, section in
                                if !section.items.isEmpty {
                                    VStack(alignment: .leading, spacing: 8) {
                                        SectionTitle(title: section.title)
                                        VideoGrid(items: section.items)
                                            .padding(.horizontal)
                                    }
                                }
                            }
                            if !moreItems.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    SectionTitle(title: "更多更新")
                                    VideoGrid(items: moreItems)
                                        .padding(.horizontal)
                                }
                            }
                            if moreHasMore {
                                Button(loadingMore ? "加载中…" : "加载更多") { Task { await loadMore() } }
                                    .disabled(loadingMore)
                                    .frame(maxWidth: .infinity)
                                    .padding()
                                    .onAppear { Task { await loadMore() } }
                            }
                        }
                        .padding(.vertical)
                    }
                    .refreshable { await load(force: true) }
                } else if let error {
                    ErrorView(error: error) { Task { await load(force: true) } }
                } else {
                    // 兜底：任何状态都没命中时也别留白屏，显示加载中
                    LoadingView()
                }
            }
            .navigationTitle("MissAV")
            .navigationDestination(for: VideoCard.self) { card in
                VideoDetailView(card: card, autoplay: true)
            }
            .task { await load() }
        }
    }

    private func load(force: Bool = false) async {
        if home != nil && !force { return }
        if loading { return }
        // 先显示上次存的首页（30 分钟内有效）：冷启动分区接口曾要 12.9 秒，
        // 以前只能白屏等；现在旧内容立刻顶上，后台静默刷新，刷到了就换新。
        // 强制刷新（下拉）不走缓存。
        if !force, home == nil, let cached = MissAVClient.loadCachedHome() {
            home = cached
            error = nil
        }
        loading = true
        defer { loading = false }
        do {
            let fresh = try await MissAVClient.shared.home()
            // 全空等于没拿到数据：不显示，走错误页让用户点重试
            guard !fresh.isEmpty else {
                if home == nil { self.error = MissAVError.empty }
                return
            }
            home = fresh
            error = nil
            moreItems = []
            morePage = 1
            moreHasMore = true
        } catch {
            // 有内容在显示时静默失败，不弹错误页；无内容才显示错误。
            // 缓存顶上的也算有内容，刷新失败就留着旧的。
            if home == nil {
                self.error = error
            }
        }
    }

    /// 上滑到底自动加载更多：用 /en/new 分页兜底追加
    private func loadMore() async {
        guard moreHasMore, !loadingMore, home != nil else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let res = try await MissAVClient.shared.list(path: "/en/new", page: morePage + 1)
            var seen = Set(moreItems.map { $0.id })
            for item in res.list where !seen.contains(item.id) {
                seen.insert(item.id)
                moreItems.append(item)
            }
            morePage = res.page
            moreHasMore = res.hasMore
        } catch {
            // 加载更多失败不弹整页错误，停在当前内容，下次上滑再试
        }
    }
}

// MARK: - Hero 轮播

struct HeroCarousel: View {
    var items: [VideoCard]
    @Binding var index: Int

    var body: some View {
        VStack(spacing: 8) {
            TabView(selection: $index) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, card in
                    NavigationLink(value: card) {
                        HeroCard(card: card)
                    }
                    .buttonStyle(.plain)
                    .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            HStack(spacing: 6) {
                ForEach(items.indices, id: \.self) { i in
                    Circle()
                        .fill(i == index ? Color.primary : Color.secondary.opacity(0.4))
                        .frame(width: 6, height: 6)
                        .onTapGesture { withAnimation { index = i } }
                }
            }
        }
        // 自动轮播：每 5 秒切下一张
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !items.isEmpty else { continue }
                withAnimation { index = (index + 1) % items.count }
            }
        }
    }
}

struct HeroCard: View {
    var card: VideoCard

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            VideoThumbImage(url: card.cover)
            LinearGradient(
                colors: [.clear, .black.opacity(0.75)],
                startPoint: .center, endPoint: .bottom
            )
            VStack(alignment: .leading, spacing: 4) {
                Text(card.title)
                    .font(.headline)
                    .foregroundColor(.white)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if card.uncensored { UncensoredBadge() }
                    if card.hasChineseSubtitle { ChineseSubtitleBadge() }
                    if !card.duration.isEmpty { DurationBadge(text: card.duration) }
                    Text(card.code)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.8))
                }
            }
            .padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
