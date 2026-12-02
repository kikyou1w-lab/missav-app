import SwiftUI
import WebKit

// MARK: - WKWebView 取 HTML 兜底
//
// 只做一件事：Cloudflare 挑战 / 403 时，用真浏览器把页面跑出来，
// 取 document.documentElement.outerHTML 交给 MissAVClient 解析。
// 不做主界面、不拦截播放、不碰广告逻辑（广告在解析层 MissAVAdFilter 剔除）。
// 注意：403 / 挑战页的 HTML 也原样返回，让解析层判断，不要在这里丢掉。
//
// 两种用法：
//   1. 程序取 HTML：MissAVClient.fetchHTMLViaWebView(path:) -> shared.fetchHTML(url:)
//      用常驻的离屏 WKWebView；挑战需要人工点选时可能要走用法 2。
//   2. 界面展示：MissAVWebView（UIViewRepresentable），把 WebView 摆出来给
//      用户手动过验证，加载完成后通过 onHTML 回传 HTML。

@MainActor
final class WebViewHTMLFetcher: NSObject, WKNavigationDelegate {
    static let shared = WebViewHTMLFetcher()

    /// 取 HTML 超时 30 秒
    static let timeoutSeconds: TimeInterval = 30

    private lazy var webView: WKWebView = {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = self
        return wv
    }()

    private var continuation: CheckedContinuation<String, Error>?
    private var finished = false
    private var timeoutTask: Task<Void, Never>?

    private override init() {
        super.init()
    }

    /// 加载 url，等页面加载完成，返回整页 HTML。单次只能跑一个任务，
    /// 已有任务在跑时抛 MissAVError.webViewBusy。
    func fetchHTML(url: URL) async throws -> String {
        if continuation != nil { throw MissAVError.webViewBusy }
        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            finished = false
            timeoutTask = Task {
                try? await Task.sleep(nanoseconds: UInt64(Self.timeoutSeconds * 1_000_000_000))
                self.finish(with: .failure(MissAVError.timeout))
            }
            webView.load(URLRequest(url: url))
        }
    }

    /// 正在加载的页面停掉并按给定结果结束（只生效一次）
    private func finish(with result: Result<String, Error>) {
        guard !finished, let cont = continuation else { return }
        finished = true
        timeoutTask?.cancel()
        timeoutTask = nil
        continuation = nil
        webView.stopLoading()
        cont.resume(with: result)
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript("document.documentElement.outerHTML") { [weak self] value, error in
            guard let self else { return }
            Task { @MainActor in
                if let html = value as? String {
                    self.finish(with: .success(html))
                } else if let error {
                    self.finish(with: .failure(error))
                } else {
                    self.finish(with: .failure(MissAVError.empty))
                }
            }
        }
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
                if let html = value as? String {
                    self?.onHTML?(html)
                }
            }
        }
    }
}
