import SwiftUI
import WebKit

// MARK: - WKWebView 取 HTML 兜底
//
// 只做一件事：Cloudflare 挑战 / 403 时，用真浏览器把页面跑出来，
// 取 document.documentElement.outerHTML 交给 MissAVClient 解析。
// 不做主界面、不拦截播放、不碰广告逻辑（广告在解析层 MissAVAdFilter 剔除）。
//
// 关键教训（首页空数据的根因）：挑战页加载完成也会触发 didFinish，
// 旧写法在第一次 didFinish 就立刻取 HTML 返回，拿到的还是
// "Just a moment..." 挑战页，解析不到卡片就报空。
// 现在改成轮询等：每 1.5 秒检查一次当前 HTML，只有出现内容链接才返回；
// 还在挑战就继续等挑战 JS 自己跳到内容页；加载完了、不是挑战页、
// 连续几次都没卡片，才判空；超时报 timeout，由调用方按验证未过处理。
//
// 两种用法：
//   1. 程序取 HTML：MissAVClient.fetchHTMLViaWebView(path:) -> shared.fetchHTML(url:)
//      用常驻的离屏 WKWebView；挑战需要人工点选时可能要走用法 2。
//   2. 界面展示：MissAVWebView（UIViewRepresentable），把 WebView 摆出来给
//      用户手动过验证，加载完成后通过 onHTML 回传 HTML。

@MainActor
final class WebViewHTMLFetcher: NSObject, WKNavigationDelegate {
    static let shared = WebViewHTMLFetcher()

    /// 取 HTML 超时 60 秒：挑战 JS 跑完通常只要几秒，慢网络也够
    static let timeoutSeconds: TimeInterval = 60

    /// 两次检查之间隔多久
    static let pollIntervalNanoseconds: UInt64 = 1_500_000_000

    /// 连续几次看到“已加载完、不是挑战页、但没卡片”才判空。
    /// #6 之前是 3 次 × 1.5 秒 = 4.5 秒就判空，还在加载中也计数，
    /// 挑战 JS / Alpine 渲染还没跑完就被判空并 stopLoading 掐断，
    /// 用户一点重试就立刻看到“数据为空”。现在加载中不计数，
    /// 加载完成且无卡片连续 10 次（约 15 秒）才判空。
    static let settledEmptyChecks = 10

    private lazy var webView: WKWebView = {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: config)
        // 和 URLSession 直连用同一个 UA：当前 iPhone Safari（黑料也是写死
        // 当前版 Safari UA 直连，不用默认的 CFNetwork UA）
        wv.customUserAgent = MissAVClient.iPhoneUA
        wv.navigationDelegate = self
        return wv
    }()

    private var continuation: CheckedContinuation<String, Error>?
    private var finished = false
    private var timeoutTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var emptyChecks = 0

    private override init() {
        super.init()
    }

    /// 加载 url，等页面真正出现内容再返回整页 HTML。单次只能跑一个任务，
    /// 已有任务在跑时抛 MissAVError.webViewBusy。
    func fetchHTML(url: URL) async throws -> String {
        if continuation != nil { throw MissAVError.webViewBusy }
        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            finished = false
            emptyChecks = 0
            timeoutTask = Task {
                try? await Task.sleep(nanoseconds: UInt64(Self.timeoutSeconds * 1_000_000_000))
                self.finish(with: .failure(MissAVError.timeout))
            }
            pollTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: Self.pollIntervalNanoseconds)
                    guard !self.finished else { return }
                    await self.checkOnce()
                }
            }
            webView.load(URLRequest(url: url))
        }
    }

    /// 取一次当前 HTML 并判断：有内容就结束；还在挑战就继续等；
    /// 不是挑战页、但没卡片，连续几次都这样才判空。
    private func checkOnce() async {
        guard !finished else { return }
        // 还在加载中不计数：页面没跑完时 HTML 里没卡片是正常的，
        // 计数会把“没加载完”误判成“加载完没数据”。
        guard !webView.isLoading else { emptyChecks = 0; return }
        guard let html = try? await currentHTML() else { return }
        if MissAVClient.isContentHTML(html) {
            finish(with: .success(html))
            return
        }
        if MissAVClient.isChallengeHTML(html) {
            emptyChecks = 0
            return
        }
        emptyChecks += 1
        if emptyChecks >= Self.settledEmptyChecks {
            finish(with: .failure(MissAVError.empty))
        }
    }

    private func currentHTML() async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            webView.evaluateJavaScript("document.documentElement.outerHTML") { value, error in
                if let html = value as? String {
                    cont.resume(returning: html)
                } else if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume(throwing: MissAVError.empty)
                }
            }
        }
    }

    /// 正在加载的页面停掉并按给定结果结束（只生效一次）
    private func finish(with result: Result<String, Error>) {
        guard !finished, let cont = continuation else { return }
        finished = true
        timeoutTask?.cancel()
        timeoutTask = nil
        pollTask?.cancel()
        pollTask = nil
        continuation = nil
        webView.stopLoading()
        cont.resume(with: result)
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // 只触发一次即时检查，不在这里直接返回 HTML：
        // 挑战页加载完成也会进 didFinish，那时拿到的还是挑战页。
        Task { await self.checkOnce() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(with: .failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // 用户取消（NSURLErrorCancelled）不算失败，忽略，等超时或下次加载
        if (error as NSError).code == NSURLErrorCancelled { return }
        finish(with: .failure(error))
    }
}

// MARK: - 界面展示用包装（手动过验证时摆出来）

struct MissAVWebView: UIViewRepresentable {
    var url: URL
    var onHTML: ((String) -> Void)? = nil

    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView()
        wv.customUserAgent = MissAVClient.iPhoneUA
        wv.navigationDelegate = context.coordinator
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if uiView.url != url {
            uiView.load(URLRequest(url: url))
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onHTML: onHTML)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var onHTML: ((String) -> Void)?

        init(onHTML: ((String) -> Void)? = nil) {
            self.onHTML = onHTML
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("document.documentElement.outerHTML") { [weak self] value, _ in
                // 挑战页不回传：等挑战通过后的那次 didFinish 再传内容页
                guard let html = value as? String, !MissAVClient.isChallengeHTML(html) else { return }
                self?.onHTML?(html)
            }
        }
    }
}
