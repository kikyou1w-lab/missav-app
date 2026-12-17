import SwiftUI
import UniformTypeIdentifiers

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
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var showSubtitleImporter = false
    @State private var actionMessage: String?
    @AppStorage("missav.externalPlayer.template") private var externalTemplate = ""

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

                            statusRow(for: detail)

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
                                Menu {
                                    Button(store.isFavorite(code: detail.code) ? "取消收藏" : "收藏到默认") {
                                        store.toggleFavorite(detail.card)
                                    }
                                    ForEach(store.folders) { folder in
                                        Button("收藏到「\(folder.name)」") {
                                            store.addFavorite(detail.card, toFolder: folder.id)
                                        }
                                    }
                                    if store.isFavorite(code: detail.code) {
                                        Button("移到默认") {
                                            store.moveFavorite(code: detail.code, toFolder: nil)
                                        }
                                    }
                                } label: {
                                    Label(
                                        store.isFavorite(code: detail.code) ? "已收藏" : "收藏",
                                        systemImage: store.isFavorite(code: detail.code) ? "heart.fill" : "heart"
                                    )
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                            }

                            actionRow(for: detail)

                            if !detail.actress.isEmpty {
                                infoRow(label: "演员") {
                                    FlowChips(items: detail.actress) { name in
                                        HStack(spacing: 6) {
                                            NavigationLink(value: ActressTarget(name: name)) {
                                                Text(name)
                                            }
                                            Button {
                                                store.toggleFollow(name)
                                            } label: {
                                                Image(systemName: store.isFollowing(name) ? "person.fill.checkmark" : "person.badge.plus")
                                                    .font(.caption)
                                            }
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

    /// 状态行：继续播放进度 / 收藏状态 / 下载状态 / 导入字幕，
    /// 已有功能直接露出来，不用猜有没有。
    @ViewBuilder
    private func statusRow(for detail: VideoDetail) -> some View {
        let item = downloads.item(code: detail.code)
        VStack(alignment: .leading, spacing: 6) {
            if startPosition > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                    Text(durationSeconds > 0
                        ? "已定位到上次看到的 \(formatClockTime(startPosition)) / 共 \(formatClockTime(durationSeconds))"
                        : "已定位到上次看到的 \(formatClockTime(startPosition))")
                    Spacer()
                    Button("从头播放") {
                        store.saveProgress(code: detail.code, position: 0)
                        autoplaySession += 1
                    }
                    .font(.caption)
                }
                if durationSeconds > 0 {
                    ProgressView(value: min(max(startPosition / durationSeconds, 0), 1))
                }
            }
            HStack(spacing: 14) {
                if let folder = store.favoriteFolderName(code: detail.code) {
                    Label("已收藏 · \(folder)", systemImage: "heart.fill")
                        .foregroundColor(.pink)
                }
                if downloads.isDownloaded(code: detail.code) {
                    Label("已下载，可离线播放", systemImage: "checkmark.circle.fill")
                        .foregroundColor(.green)
                } else if let item, item.state == "downloading" {
                    Label("下载中 \(Int(item.progress * 100))%", systemImage: "arrow.down.circle")
                } else if let item, item.state == "paused" {
                    Label("下载已暂停 \(Int(item.progress * 100))%", systemImage: "pause.circle")
                } else if let item, item.state == "failed" {
                    Label("下载失败", systemImage: "exclamationmark.circle")
                        .foregroundColor(.red)
                }
                if SubtitleStore.hasSubtitle(code: detail.code) {
                    Label("已导入字幕", systemImage: "captions.bubble.fill")
                }
            }
            if let item, item.state == "failed", let reason = item.failureReason {
                Text(reason)
                    .font(.caption)
                    .foregroundColor(.red)
            }
        }
        .font(.caption)
        .foregroundColor(.secondary)
    }

    /// 播放用的详情：开中字时只换播放地址，编号/标题/收藏/断点都留在原版上，
    /// 断点续看和收藏不会因为切中字版而断成两条记录。
    private func playerDetail(for detail: VideoDetail) -> VideoDetail {
        var d = detail
        // 下好了就离线播本地文件，不走网络
        if downloads.isDownloaded(code: detail.code) {
            d.streamURL = downloads.localURL(code: detail.code).absoluteString
            d.streamFound = true
            return d
        }
        if subtitleOn, let ch = chineseDetail, let url = ch.streamURL, !url.isEmpty {
            d.streamURL = url
            d.streamFound = true
        }
        return d
    }

    /// 下载 / 外部播放器 / 复制链接 / 导入字幕
    @ViewBuilder
    private func actionRow(for detail: VideoDetail) -> some View {
        HStack(spacing: 12) {
            downloadButton(for: detail)
            Menu {
                Button("Infuse") { openExternal(scheme: "infuse://x-callback-url/play?url=", detail: detail) }
                Button("VLC") { openExternal(scheme: "vlc-x-callback://x-callback-url/stream?url=", detail: detail) }
                Button("SenPlayer") { openExternal(scheme: "senplayer://x-callback-url/play?url=", detail: detail) }
                if !externalTemplate.isEmpty {
                    Button("自定义播放器") { openExternal(template: externalTemplate, detail: detail) }
                }
            } label: {
                Label("外部播放", systemImage: "arrow.up.forward.app")
            }
            .disabled(detail.streamURL == nil)
            Button {
                if let url = detail.streamURL {
                    UIPasteboard.general.string = url
                    actionMessage = "播放链接已复制"
                }
            } label: {
                Label("复制链接", systemImage: "link")
            }
            .disabled(detail.streamURL == nil)
            Menu {
                Button("导入字幕文件") { showSubtitleImporter = true }
                if SubtitleStore.hasSubtitle(code: detail.code) {
                    Button("移除导入的字幕", role: .destructive) {
                        SubtitleStore.remove(code: detail.code)
                        actionMessage = "已移除导入的字幕，已即时生效"
                    }
                }
            } label: {
                Label("字幕", systemImage: "captions.bubble")
            }
        }
        .font(.subheadline)
        .fileImporter(
            isPresented: $showSubtitleImporter,
            allowedContentTypes: [.item]
        ) { result in
            if case .success(let url) = result {
                let count = SubtitleStore.importFile(code: detail.code, from: url)
                actionMessage = count > 0
                    ? "字幕已导入，共 \(count) 条，已即时生效"
                    : "没能读出字幕，支持 .srt/.vtt/.ass"
            }
        }
        .alert("提示", isPresented: Binding(
            get: { actionMessage != nil },
            set: { if !$0 { actionMessage = nil } }
        )) {
            Button("好") { actionMessage = nil }
        } message: {
            Text(actionMessage ?? "")
        }
    }

    @ViewBuilder
    private func downloadButton(for detail: VideoDetail) -> some View {
        let item = downloads.item(code: detail.code)
        if downloads.isDownloaded(code: detail.code) {
            Label("已下载", systemImage: "checkmark.circle.fill")
                .foregroundColor(.green)
        } else if let item, item.state == "downloading" {
            Button {
                downloads.pause(code: detail.code)
            } label: {
                Label("下载中 \(Int(item.progress * 100))%", systemImage: "pause.circle")
            }
        } else if let item, item.state == "paused" || item.state == "failed" {
            Button {
                downloads.resume(code: detail.code)
            } label: {
                Label(item.state == "failed" ? "下载失败·重试" : "继续下载", systemImage: "arrow.down.circle")
            }
        } else {
            Button {
                if let url = detail.streamURL {
                    downloads.start(card: detail.card, streamURL: url)
                    actionMessage = "开始下载，在「我的 → 下载」看进度"
                }
            } label: {
                Label("下载", systemImage: "arrow.down.circle")
            }
            .disabled(detail.streamURL == nil)
        }
    }

    private func openExternal(scheme: String, detail: VideoDetail) {
        guard let stream = detail.streamURL,
              let encoded = stream.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let url = URL(string: scheme + encoded) else { return }
        UIApplication.shared.open(url) { ok in
            if !ok {
                Task { @MainActor in actionMessage = "没装这个播放器，或者地址格式不对" }
            }
        }
    }

    private func openExternal(template: String, detail: VideoDetail) {
        guard let stream = detail.streamURL,
              let encoded = stream.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let url = URL(string: template.replacingOccurrences(of: "{url}", with: encoded))
        else { return }
        UIApplication.shared.open(url) { ok in
            if !ok {
                Task { @MainActor in actionMessage = "没装这个播放器，或者地址格式不对" }
            }
        }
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
    @EnvironmentObject private var store: LibraryStore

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
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(store.isFollowing(name) ? "已关注" : "关注") {
                    store.toggleFollow(name)
                }
            }
        }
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
