import Foundation
import AVFoundation

// MARK: - 离线下载：HLS 用系统 AVAssetDownload（多连接由系统调度，
// 下好的 .movpkg 存在 Documents/Downloads，文件 App 里可见），
// 支持暂停/继续/删除/离线播放。不是假进度，进度来自系统回调。

struct DownloadItem: Identifiable, Codable, Hashable {
    var code: String
    var title: String
    var cover: String
    var streamURL: String
    var state: String // downloading / paused / done / failed
    var progress: Double
    var date: Date
    var failureReason: String? // 失败分类提示，旧数据没有此字段也能解码
    var id: String { code }
}

@MainActor
final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var items: [DownloadItem] = []
    private var tasks: [String: AVAssetDownloadTask] = [:]
    private let storeKey = "missav.downloads.v1"
    private lazy var session: AVAssetDownloadURLSession = {
        let config = URLSessionConfiguration.background(
            withIdentifier: "com.kikyou1w.missav.downloads"
        )
        return AVAssetDownloadURLSession(
            configuration: config, assetDownloadDelegate: self, delegateQueue: .main
        )
    }()

    override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: storeKey),
           let saved = try? JSONDecoder().decode([DownloadItem].self, from: data) {
            items = saved
        }
        // 重开 App 后把还没下完的任务接回来
        session.getAllTasks { [weak self] all in
            Task { @MainActor in
                guard let self else { return }
                for task in all {
                    if let code = task.taskDescription,
                       let downloadTask = task as? AVAssetDownloadTask {
                        self.tasks[code] = downloadTask
                    }
                }
            }
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: storeKey)
        }
    }

    nonisolated static var downloadsDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func localURL(code: String) -> URL {
        Self.downloadsDir.appendingPathComponent("\(code).movpkg")
    }

    func item(code: String) -> DownloadItem? { items.first { $0.code == code } }

    func isDownloaded(code: String) -> Bool {
        item(code: code)?.state == "done"
            && FileManager.default.fileExists(atPath: localURL(code: code).path)
    }

    func start(card: VideoCard, streamURL: String) {
        guard let url = URL(string: streamURL) else { return }
        if let existing = item(code: card.code), existing.state == "done" { return }
        items.removeAll { $0.code == card.code }
        items.insert(
            DownloadItem(
                code: card.code, title: card.title, cover: card.cover,
                streamURL: streamURL, state: "downloading", progress: 0, date: Date()
            ),
            at: 0
        )
        persist()
        let asset = AVURLAsset(url: url)
        guard let task = session.makeAssetDownloadTask(
            asset: asset, assetTitle: card.title, assetArtworkData: nil, options: nil
        ) else {
            update(code: card.code, state: "failed", failureReason: "播放地址不支持离线下载，换一条片或稍后重试")
            return
        }
        task.taskDescription = card.code
        tasks[card.code] = task
        task.resume()
    }

    func pause(code: String) {
        tasks[code]?.suspend()
        update(code: code, state: "paused")
    }

    func resume(code: String) {
        if let task = tasks[code] {
            task.resume()
            update(code: code, state: "downloading")
        } else if let item = item(code: code) {
            // 任务丢了（重装/系统清掉）就重新下
            start(
                card: VideoCard(id: code.lowercased(), code: code, title: item.title, cover: item.cover),
                streamURL: item.streamURL
            )
        }
    }

    func remove(code: String) {
        tasks[code]?.cancel()
        tasks.removeValue(forKey: code)
        try? FileManager.default.removeItem(at: localURL(code: code))
        items.removeAll { $0.code == code }
        persist()
    }

    private func update(code: String, state: String? = nil, progress: Double? = nil, failureReason: String? = nil) {
        guard let i = items.firstIndex(where: { $0.code == code }) else { return }
        if let state { items[i].state = state }
        if let progress { items[i].progress = progress }
        if state == "downloading" || state == "done" { items[i].failureReason = nil }
        if let failureReason { items[i].failureReason = failureReason }
        persist()
    }

    /// 下载失败分类：给用户能看懂的原因和下一步，不只报「失败」。
    nonisolated static func failureReason(for error: Error) -> String {
        let ns = error as NSError
        switch ns.code {
        case NSURLErrorNotConnectedToInternet:
            return "没网络，联网后点重试"
        case NSURLErrorTimedOut:
            return "连接超时，换节点或稍后重试"
        case NSURLErrorNetworkConnectionLost:
            return "网络中断，点重试可继续"
        case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return "连不上下载服务器，换节点后重试"
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid:
            return "安全连接失败，换节点后重试"
        case NSURLErrorHTTPTooManyRedirects:
            return "下载地址跳转异常，重新进详情页再下"
        case NSURLErrorResourceUnavailable, NSURLErrorFileDoesNotExist:
            return "下载地址已失效，重新进详情页刷新后再下"
        case NSURLErrorDataLengthExceedsMaximum:
            return "文件过大，系统拒绝下载"
        default:
            if ns.domain == NSCocoaErrorDomain {
                return "保存文件失败，检查手机剩余空间后重试"
            }
            return "下载失败（\(ns.code)），点重试；多次失败换节点"
        }
    }
}

extension DownloadManager: AVAssetDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didLoad timeRange: CMTimeRange,
        totalTimeRangesLoaded loadedTimeRanges: [NSValue],
        timeRangeExpectedToLoad: CMTimeRange
    ) {
        guard let code = assetDownloadTask.taskDescription else { return }
        let loaded = loadedTimeRanges.reduce(0.0) { $0 + $1.timeRangeValue.duration.seconds }
        let expected = timeRangeExpectedToLoad.duration.seconds
        let fraction = expected > 0 ? min(max(loaded / expected, 0), 1) : 0
        Task { @MainActor in
            DownloadManager.shared.update(code: code, progress: fraction)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let code = assetDownloadTask.taskDescription else { return }
        let dest = DownloadManager.downloadsDir.appendingPathComponent("\(code).movpkg")
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            Task { @MainActor in
                DownloadManager.shared.update(code: code, state: "done", progress: 1)
            }
        } catch {
            Task { @MainActor in
                DownloadManager.shared.update(
                    code: code, state: "failed",
                    failureReason: "保存文件失败，检查手机剩余空间后重试"
                )
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?
    ) {
        guard let code = task.taskDescription, let error else { return }
        // 用户暂停/取消不算失败
        if (error as NSError).code == NSURLErrorCancelled { return }
        Task { @MainActor in
            if DownloadManager.shared.item(code: code)?.state == "downloading" {
                DownloadManager.shared.update(
                    code: code, state: "failed",
                    failureReason: DownloadManager.failureReason(for: error)
                )
            }
        }
    }
}
