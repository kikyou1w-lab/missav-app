import SwiftUI

struct ActressTarget: Hashable {
    var name: String
}

struct VideoDetailView: View {
    var card: VideoCard?
    var code: String

    @EnvironmentObject private var store: LibraryStore
    @State private var detail: VideoDetail?
    @State private var error: Error?
    @State private var loading = false
    @State private var autoplaySession: Int
    /// 中字版详情（独立条目）：开中字时只换播放地址，编号/标题/收藏/断点都留在原版上。
    @State private var chineseDetail: VideoDetail?
    /// 中文字幕开关：有中字版时默认开；中字版没拉到就自动关回原版，不打断播放。
    @State private var subtitleOn = false
    @State private var subtitleLoading = false
    /// 中字后台探测的代次：load() 每跑一次就 +1，旧的后台任务回来时
    /// 代次对不上就丢弃，避免强制刷新后旧结果盖掉新一轮的状态。
    @State private var chineseProbeGeneration = 0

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
                            detail: playerDetail(for: detail),
                            startPosition: startPosition,
                            autoplay: autoplaySession > 0,
                            onRetry: { Task { await load(force: true) } }
                        )
                        .id(autoplaySession)

                        subtitleRow(for: detail)
                            .padding(.horizontal)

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
                ErrorView(error: error) { Task { await load(force: true) } }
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

    /// 播放用的详情：开中字时只换播放地址，编号/标题/收藏/断点都留在原版上，
    /// 断点续看和收藏不会因为切中字版而断成两条记录。
    private func playerDetail(for detail: VideoDetail) -> VideoDetail {
        var d = detail
        if subtitleOn, let ch = chineseDetail, let url = ch.streamURL, !url.isEmpty {
            d.streamURL = url
            d.streamFound = true
        }
        return d
    }

    /// 中文字幕行：站方没有字幕文件/字幕流，中文字幕只存在于内嵌字幕的
    /// 独立版本（编号 + "-chinese-subtitle"）里，所以这里是切版本、不是叠字幕。
    /// 有中字版就给开关（默认开），没有就明说没有，不编“已翻译”的假字幕。
    @ViewBuilder
    private func subtitleRow(for detail: VideoDetail) -> some View {
        if detail.isChineseSubtitleVersion {
            Label("中文字幕版", systemImage: "captions.bubble.fill")
                .font(.subheadline)
                .foregroundColor(.secondary)
        } else if detail.hasChineseSubtitle {
            HStack {
                Label("中文字幕", systemImage: "captions.bubble")
                    .font(.subheadline)
                Spacer()
                if subtitleLoading {
                    ProgressView()
                }
                Toggle("", isOn: $subtitleOn)
                    .labelsHidden()
            }
            .onChange(of: subtitleOn) { _, on in
                if on { Task { await loadChineseVariant() } }
            }
        } else {
            Text("该片暂无中文字幕版")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    /// 拉中字版详情（只换播放地址）：失败就留在原版播，不报错、不打断播放。
    /// 中字版给的流和原版一样时也不是真的中字版：关开关、不存中字详情。
    private func loadChineseVariant() async {
        guard let detail, detail.hasChineseSubtitle, chineseDetail == nil, !subtitleLoading else { return }
        subtitleLoading = true
        defer { subtitleLoading = false }
        do {
            let ch = try await MissAVClient.shared.detail(code: detail.id + "-chinese-subtitle")
            if let url = ch.streamURL?.trimmingCharacters(in: .whitespacesAndNewlines),
               !url.isEmpty,
               let original = detail.streamURL?.trimmingCharacters(in: .whitespacesAndNewlines),
               !original.isEmpty, url == original {
                subtitleOn = false
                return
            }
            chineseDetail = ch
        } catch {
            subtitleOn = false
        }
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
        if force {
            chineseDetail = nil
            subtitleOn = false
        }
        loading = true
        defer { loading = false }
        do {
            // 先渲染原版：只抓一次原版详情就赋值 detail、画面出来，不再等
            // 中字探测（一次 GET，404 也要约 1.2 秒）+ 中字版详情（再一次
            // 抓取）这两轮串行网络。服务器实测原版抓取约 0.6–1.4 秒，
            // 以前三轮串行要 2.5–4.2 秒才出画面，手机上更慢。
            // 中字开关的初始值先用卡片上的标记顶着（Recombee 卡片自带
            // has_chinese_subtitle），后台探测回来再纠正。
            var d = try await MissAVClient.shared.detail(code: code, probeChineseSubtitle: false)
            if let card { d.hasChineseSubtitle = d.hasChineseSubtitle || card.hasChineseSubtitle }
            detail = d
            error = nil
            store.recordHistory(card: d.card, position: startPosition, duration: durationSeconds)
            // 中字版在后台拉：回来且流地址和原版不同才切过去。换地址走
            // PlayerView.switchStream（等 readyToPlay 再 seek+play、不断
            // 位置），不重建播放器，不会把黑屏 0:00 修回去；自动播放的
            // 意图由 PlayerView.autoplayPending 接着，不会丢。
            // card == nil（从历史/收藏按编号进来）时卡片上没有中字标记，
            // 也要跑一次后台探测，否则真有中字版的片永远显示“暂无”。
            chineseProbeGeneration += 1
            let generation = chineseProbeGeneration
            if (d.hasChineseSubtitle || card == nil), !d.isChineseSubtitleVersion {
                Task { await loadChineseVariantInBackground(original: d, generation: generation) }
            }
        } catch {
            if detail == nil {
                self.error = error
            }
        }
    }

    /// 后台拉中字版详情（load() 已先渲染原版，这里不挡画面）：
    /// 流地址和原版一样时是站方回的 200 壳子、不是真的中字版
    /// （例 FC2-PPV-5013872），算探测为无：开关不开、不显示开关、
    /// 显示“该片暂无中文字幕版”。拉取本身失败（断网/超时）则不改
    /// hasChineseSubtitle，开关留着可重试，只是不默认开。
    private func loadChineseVariantInBackground(original: VideoDetail, generation: Int) async {
        guard !Task.isCancelled else { return }
        subtitleLoading = true
        // 只清自己这一代的转圈：旧任务被新一轮顶掉时，别把新任务的
        // 转圈也顺手清了。
        defer { if generation == chineseProbeGeneration { subtitleLoading = false } }
        guard let ch = try? await MissAVClient.shared.detail(code: original.id + "-chinese-subtitle"),
              let url = ch.streamURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !url.isEmpty,
              !Task.isCancelled,
              generation == chineseProbeGeneration,
              detail?.id == original.id
        else { return }
        if let originalURL = original.streamURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !originalURL.isEmpty, url == originalURL {
            // 壳子：不是真的中字版，纠正标记，详情页显示“暂无”。
            if generation == chineseProbeGeneration, detail?.id == original.id { detail?.hasChineseSubtitle = false }
            return
        }
        guard !Task.isCancelled, generation == chineseProbeGeneration, detail?.id == original.id else { return }
        // 真有中字版：把标记也置 true（从历史按编号进来时初始是 false，
        // 不置这里开关永远出不来，播放却悄悄切了中字版，界面和播放对不上）。
        detail?.hasChineseSubtitle = true
        chineseDetail = ch
        subtitleOn = true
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
    @State private var error: Error?
    @State private var searched = false

    var body: some View {
        Group {
            if loading && items.isEmpty {
                LoadingView()
            } else if let error, items.isEmpty {
                ErrorView(error: error) { Task { await load(force: true) } }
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
                self.error = error
            }
        }
    }
}
