import SwiftUI
import CryptoKit
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 时间换算

/// "12:34" / "1:02:03" / "754" -> 秒；解析失败返回 0，不编造。
func parseDurationString(_ text: String) -> Double {
    let parts = text.trimmingCharacters(in: .whitespaces)
        .split(separator: ":").compactMap { Double($0) }
    switch parts.count {
    case 1: return parts[0]
    case 2: return parts[0] * 60 + parts[1]
    case 3: return parts[0] * 3600 + parts[1] * 60 + parts[2]
    default: return 0
    }
}

/// 秒 -> "12:34" / "1:02:03"
func formatClockTime(_ seconds: Double) -> String {
    let s = max(0, Int(seconds))
    let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
    return String(format: "%d:%02d", m, sec)
}

// MARK: - Liquid Glass

/// iOS 26 用 .glassEffect，低版本兜底 ultraThinMaterial；不写死只支持新系统。
struct GlassCardBackground: ViewModifier {
    var cornerRadius: CGFloat = 16

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius))
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }
}

extension View {
    func glassCard(cornerRadius: CGFloat = 16) -> some View {
        modifier(GlassCardBackground(cornerRadius: cornerRadius))
    }
}

// MARK: - 图片缓存：内存 NSCache + 磁盘 Caches/missav-images，磁盘上限 300MB

actor VideoImageCache {
    static let shared = VideoImageCache()

    private let memory = NSCache<NSString, UIImage>()
    private let maxDiskBytes: Int64 = 300 * 1024 * 1024
    private var inFlight: [String: Task<Data?, Never>] = [:]

    private let directory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("missav-images", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private init() {
        memory.totalCostLimit = 60 * 1024 * 1024
        memory.countLimit = 200
    }

    /// 先内存，再磁盘，都没有就下载；同一 URL 同一时间只下一个；失败不进缓存。
    func image(for url: URL) async -> UIImage? {
        let key = url.absoluteString
        if let cached = memory.object(forKey: key as NSString) {
            return cached
        }
        if let data = loadFromDisk(url), let img = UIImage(data: data) {
            memory.setObject(img, forKey: key as NSString, cost: data.count)
            return img
        }
        if let existing = inFlight[key] {
            guard let data = await existing.value, let img = UIImage(data: data) else { return nil }
            memory.setObject(img, forKey: key as NSString, cost: data.count)
            return img
        }
        let task = Task<Data?, Never> {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else { return nil }
                return data
            } catch {
                return nil
            }
        }
        inFlight[key] = task
        guard let data = await task.value else {
            inFlight[key] = nil
            return nil
        }
        inFlight[key] = nil
        guard let img = UIImage(data: data) else { return nil }
        memory.setObject(img, forKey: key as NSString, cost: data.count)
        storeToDisk(url, data: data)
        return img
    }

    func prefetch(urls: [URL]) async {
        for url in urls {
            Task { _ = await self.image(for: url) }
        }
    }

    private func fileURL(for url: URL) -> URL {
        let hash = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = hash.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name)
    }

    private func loadFromDisk(_ url: URL) -> Data? {
        try? Data(contentsOf: fileURL(for: url))
    }

    private func storeToDisk(_ url: URL, data: Data) {
        do {
            try data.write(to: fileURL(for: url), options: .atomic)
            pruneIfNeeded()
        } catch {
            // 写缓存失败不影响显示，忽略。
        }
    }

    /// 磁盘超 300MB 时按修改时间从最旧的开始删，直到不超。
    private func pruneIfNeeded() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var total: Int64 = 0
        var infos: [(URL, Int64, Date)] = []
        for file in files {
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize,
                  let date = values.contentModificationDate else { continue }
            total += Int64(size)
            infos.append((file, Int64(size), date))
        }
        guard total > maxDiskBytes else { return }
        infos.sort { $0.2 < $1.2 }
        for (file, size, _) in infos {
            if total <= maxDiskBytes { break }
            try? fm.removeItem(at: file)
            total -= size
        }
    }
}

// MARK: - 带缓存的视频封面

enum VideoThumbPhase {
    case empty
    case success(UIImage)
    case failure
}

/// 先查缓存，有就直接显示，没有就下载并写缓存。
/// content 拿到加载状态和一个重试动作（重试会重新请求，失败结果不进缓存）。
struct VideoThumb<Content: View>: View {
    var url: String
    var prefetchURLs: [String] = []
    @ViewBuilder var content: (VideoThumbPhase, @escaping () -> Void) -> Content

    @State private var phase: VideoThumbPhase = .empty
    @State private var retryNonce = 0

    var body: some View {
        content(phase) { retryNonce += 1 }
            .task(id: "\(url)-\(retryNonce)") { await load() }
            .onAppear { prefetch() }
    }

    private func load() async {
        phase = .empty
        guard let u = URL(string: url), !url.isEmpty else {
            phase = .failure
            return
        }
        if let img = await VideoImageCache.shared.image(for: u) {
            phase = .success(img)
        } else {
            phase = .failure
        }
    }

    private func prefetch() {
        guard !prefetchURLs.isEmpty else { return }
        let urls = prefetchURLs.compactMap { URL(string: $0) }
        guard !urls.isEmpty else { return }
        Task { await VideoImageCache.shared.prefetch(urls: urls) }
    }
}

/// 视频封面（16:9），只加载数据层返回的封面图地址，走图片缓存。
/// 外框先按格子宽度定死 16:9，图片只在框里填充裁剪，不让原图尺寸撑大卡片。
/// 加载失败点一下重试。
/// prefetchURLs：本张出现时顺带预下后几张封面，往下翻时不用现等
/// （服务器实测冷封面 0.6–2.1 秒一张，以前翻到哪才下到哪）。
struct VideoThumbImage: View {
    var url: String
    var prefetchURLs: [String] = []

    var body: some View {
        Color.clear
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay {
                VideoThumb(url: url, prefetchURLs: prefetchURLs) { phase, retry in
                    switch phase {
                    case .success(let image):
                        Image(uiImage: image).resizable().scaledToFill()
                    case .failure:
                        Color.gray.opacity(0.3)
                            .overlay {
                                VStack(spacing: 4) {
                                    Image(systemName: "play.rectangle")
                                    Text("加载失败，点一下重试")
                                        .font(.caption2)
                                }
                                .foregroundColor(.secondary)
                            }
                            .onTapGesture { retry() }
                    case .empty:
                        Color.gray.opacity(0.15).overlay { ProgressView() }
                    }
                }
            }
            .clipped()
            .cornerRadius(10)
    }
}

// MARK: - 角标与小组件

/// 右下角时长角标，如 12:34
struct DurationBadge: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.caption2)
            .bold()
            .foregroundColor(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color.black.opacity(0.7))
            .cornerRadius(4)
    }
}

/// 左上角无码角标
struct UncensoredBadge: View {
    var body: some View {
        Text("无码")
            .font(.caption2)
            .bold()
            .foregroundColor(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color.red.opacity(0.85))
            .cornerRadius(4)
    }
}

struct SectionTitle: View {
    var title: String

    var body: some View {
        Text(title)
            .font(.headline)
            .padding(.horizontal)
    }
}

struct EmptyState: View {
    var icon: String
    var message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text(message)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct LoadingView: View {
    var body: some View {
        ProgressView()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ErrorView: View {
    var message: String
    var retry: () -> Void
    /// 错误图标：默认 wifi 感叹号；用 init(error:retry:) 时按错误类型换
    ///（断网 wifi.slash、超时 clock、站方验证 shield、空数据 film），
    /// 不再所有错都顶一个 wifi 图标让用户以为“没有网络”。
    var icon: String = "wifi.exclamationmark"

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text(message)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button("重试", action: retry)
                .buttonStyle(.bordered)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension ErrorView {
    /// 按错误类型给图标和文案：断网、超时、站方验证、数据为空各有说法。
    init(error: Error, retry: @escaping () -> Void) {
        self.message = Self.message(for: error)
        self.retry = retry
        self.icon = Self.icon(for: error)
    }

    private static func message(for error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                return "没有网络连接，请检查网络后重试"
            case .networkConnectionLost:
                return "网络连接已断开，请重试"
            case .timedOut:
                return "加载超时，请重试"
            default:
                break
            }
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private static func icon(for error: Error) -> String {
        if let e = error as? MissAVError {
            switch e {
            case .challenge: return "exclamationmark.shield"
            case .timeout: return "clock"
            case .empty: return "film"
            case .allDomainsFailed: return "server.rack"
            case .searchFailed: return "magnifyingglass"
            case .badURL: return "link.badge.xmark"
            case .webViewBusy: return "hourglass"
            case .http: return "wifi.exclamationmark"
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "wifi.slash"
            case .timedOut:
                return "clock"
            case .cannotFindHost, .cannotConnectToHost:
                return "server.rack"
            default:
                return "wifi.exclamationmark"
            }
        }
        return "wifi.exclamationmark"
    }
}

struct ChineseSubtitleBadge: View {
    var body: some View {
        Text("中字")
            .font(.caption2)
            .bold()
            .foregroundColor(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color.blue.opacity(0.85))
            .cornerRadius(4)
    }
}

// MARK: - 首页 / 分类 / 搜索 / 收藏共用的网格卡片

/// 封面 16:9 + 2 行标题 + 1 行编号；时长角标右下，无码角标左上。
/// 每张卡片高度完全一样，同一行不会参差不齐。
struct VideoGridCard: View {
    var card: VideoCard
    var prefetchURLs: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .bottomTrailing) {
                VideoThumbImage(url: card.cover, prefetchURLs: prefetchURLs)
                if !card.duration.isEmpty {
                    DurationBadge(text: card.duration)
                        .padding(6)
                }
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 4) {
                    if card.uncensored {
                        UncensoredBadge()
                    }
                    if card.hasChineseSubtitle {
                        ChineseSubtitleBadge()
                    }
                }
                .padding(6)
            }
            Text(card.title)
                .font(.subheadline)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 40, alignment: .top)
            Text(card.code)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }
}

/// 两列海报网格
struct VideoGrid: View {
    var items: [VideoCard]

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.flexible()), GridItem(.flexible())],
            spacing: 12
        ) {
            // 每张卡片出现时，顺带预下后面两张的封面：往下翻时图已经
            // 在缓存里了，不用现等。只预 2 张，太多会抢当前屏的带宽。
            ForEach(Array(items.enumerated()), id: \.element.id) { idx, card in
                NavigationLink(value: card) {
                    VideoGridCard(
                        card: card,
                        prefetchURLs: Array(items.dropFirst(idx + 1).prefix(2)).map(\.cover)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }
}
