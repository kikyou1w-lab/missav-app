import SwiftUI

struct ActressTarget: Hashable {
    var name: String
}

struct VideoDetailView: View {
    var card: VideoCard?
    var code: String

    @EnvironmentObject private var store: LibraryStore
    @State private var detail: VideoDetail?
    @State private var error: String?
    @State private var loading = false
    @State private var autoplaySession: Int

    init(card: VideoCard, autoplay: Bool = false) {
        self.card = card
        self.code = card.code
        _autoplaySession = State(initialValue: autoplay ? 1 : 0)
    }

    init(code: String, autoplay: Bool = false) {
        self.card = nil
        self.code = code
        _autoplaySession = State(initialValue: autoplay ? 1 : 0)
    }

    /// 详情没回来之前先用卡片顶着，回来以后用详情里的卡片。
    var displayCard: VideoCard? { detail?.card ?? card }

    var durationSeconds: Double {
        parseDurationString(displayCard?.duration ?? "")
    }

    var startPosition: Double {
        store.resumePosition(code: code, duration: durationSeconds)
    }

    var body: some View {
        Group {
            if loading && detail == nil {
                LoadingView()
            } else if let detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        PlayerView(
                            detail: detail,
                            startPosition: startPosition,
                            autoplay: autoplaySession > 0,
                            onRetry: { Task { await load(force: true) } }
                        )
                        .id(autoplaySession)

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .top, spacing: 8) {
                                Text(detail.title)
                                    .font(.title3)
                                    .bold()
                                    .lineLimit(3)
                                if detail.uncensored {
                                    UncensoredBadge()
                                }
                            }

                            HStack(spacing: 12) {
                                Text(detail.code)
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                if !detail.releaseDate.isEmpty {
                                    Text(detail.releaseDate)
                                        .font(.subheadline)
                                        .foregroundColor(.secondary)
                                }
                                if !detail.duration.isEmpty {
                                    Text(detail.duration)
                                        .font(.subheadline)
                                        .foregroundColor(.secondary)
                                }
                            }

                            HStack(spacing: 12) {
                                if startPosition > 0 {
                                    Button {
                                        autoplaySession += 1
                                    } label: {
                                        Label("继续播放 · \(formatClockTime(startPosition))", systemImage: "play.fill")
                                            .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                                Button {
                                    store.toggleFavorite(detail.card)
                                } label: {
                                    Label(
                                        store.isFavorite(code: detail.code) ? "已收藏" : "收藏",
                                        systemImage: store.isFavorite(code: detail.code) ? "heart.fill" : "heart"
                                    )
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                            }

                            if !detail.actress.isEmpty {
                                infoRow(label: "演员") {
                                    FlowChips(items: detail.actress) { name in
                                        NavigationLink(value: ActressTarget(name: name)) {
                                            Text(name)
                                        }
                                    }
                                }
                            }

                            if !detail.genres.isEmpty {
                                infoRow(label: "类型") {
                                    FlowChips(items: detail.genres) { genre in
                                        NavigationLink(value: CategoryTarget(
                                            title: "类型 · \(genre)",
                                            path: "/en/genres/\(genre.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? genre)"
                                        )) {
                                            Text(genre)
                                        }
                                    }
                                }
                            }

                            // 影片信息：数据层没有简介字段，不编造简介，只列真实字段。
                            VStack(alignment: .leading, spacing: 6) {
                                Text("影片信息")
                                    .font(.headline)
                                infoLine(label: "编号", value: detail.code)
                                infoLine(label: "发布日期", value: detail.releaseDate)
                                infoLine(label: "系列", value: detail.series)
                                infoLine(label: "制作商", value: detail.maker)
                                infoLine(label: "导演", value: detail.director)
                                infoLine(label: "厂牌", value: detail.label)
                            }
                        }
                        .padding(.horizontal)
                    }
                    .padding(.bottom)
                }
            } else if let error {
                ErrorView(message: error) { Task { await load(force: true) } }
            }
        }
        .navigationTitle(displayCard?.title ?? code)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: ActressTarget.self) { target in
            ActressVideosView(name: target.name)
        }
        .navigationDestination(for: CategoryTarget.self) { target in
            CategoryListView(title: target.title, path: target.path)
        }
        .task { await load() }
    }

    private func infoRow<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.headline)
            content()
        }
    }

    @ViewBuilder
    private func infoLine(label: String, value: String) -> some View {
        if !value.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Text(label)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .frame(width: 64, alignment: .leading)
                Text(value)
                    .font(.subheadline)
            }
        }
    }

    private func load(force: Bool = false) async {
        if detail != nil && !force { return }
        loading = true
        defer { loading = false }
        do {
            let d = try await MissAVClient.shared.detail(code: code)
            detail = d
            error = nil
            store.recordHistory(card: d.card, position: startPosition, duration: durationSeconds)
        } catch {
            if detail == nil {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

// MARK: - 标签流式布局

struct FlowChips<Item: Hashable, Content: View>: View {
    var items: [Item]
    @ViewBuilder var content: (Item) -> Content

    var body: some View {
        // 简化版流式布局：横向滚动一排，避免自定义布局的测量复杂度。
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.self) { item in
                    content(item)
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .glassCard(cornerRadius: 14)
                }
            }
        }
    }
}

// MARK: - 女优视频列表：按名字搜

struct ActressVideosView: View {
    var name: String

    @State private var items: [VideoCard] = []
    @State private var loading = false
    @State private var error: String?
    @State private var searched = false

    var body: some View {
        Group {
            if loading && items.isEmpty {
                LoadingView()
            } else if let error, items.isEmpty {
                ErrorView(message: error) { Task { await load(force: true) } }
            } else if items.isEmpty {
                EmptyState(icon: "person", message: "没有找到 \(name) 的视频")
            } else {
                ScrollView {
                    VideoGrid(items: items)
                        .padding()
                }
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load(force: Bool = false) async {
        if searched && !force { return }
        searched = true
        loading = true
        defer { loading = false }
        do {
            items = try await MissAVClient.shared.search(keyword: name).list
            error = nil
        } catch {
            if items.isEmpty {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}
