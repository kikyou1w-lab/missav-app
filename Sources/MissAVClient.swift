import Foundation
import CryptoKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - 数据层说明
//
// App 内直连抓站，不走 Worker：服务器端出口 IP 全被站方拦（Worker 16/16 403、
// curl 全 403），只有真手机网络 + iPhone Safari UA 这条路。
// 拿到 403 / 挑战页时抛 MissAVError.challenge，调用方走 WKWebView 兜底
// （WebViewHTMLFetcher，只取 HTML，不做主界面）。
//
// 广告要去掉、不保留：解析前先过 MissAVAdFilter，剔除广告块和推广内容，
// 站上的广告不要留在 App 里。注意顺序：详情页的 m3u8 藏在 <script> 里，
// 所以 parseDetail 先从原始 HTML 提 m3u8，再去广告解析其余字段。

enum MissAVError: LocalizedError {
    case challenge
    case http(Int)
    case badURL
    case empty
    case allDomainsFailed
    case searchFailed
    case webViewBusy
    case timeout

    var isChallenge: Bool {
        if case .challenge = self { return true }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .challenge: return "站方验证，请稍后重试"
        case .http(let code): return "网络错误 (\(code))"
        case .badURL: return "地址错误"
        case .empty: return "数据为空，请重试"
        case .allDomainsFailed: return "源站暂时无法访问"
        case .searchFailed: return "没有找到相关视频"
        case .webViewBusy: return "页面加载中，请稍等"
        case .timeout: return "加载超时，请重试"
        }
    }
}

// MARK: - 正则小工具（照 ikanmh 的 RX 思路自己写）

enum MissAVRX {
    /// 返回全部捕获组（[0] 是整个匹配，[1...] 是各分组），没匹配到返回 []
    static func first(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> [String?] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return [] }
        return groups(m, text)
    }

    static func all(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> [[String?]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { groups($0, text) }
    }

    static func replace(_ pattern: String, in text: String, with template: String, options: NSRegularExpression.Options = []) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return text }
        return re.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    private static func groups(_ m: NSTextCheckingResult, _ text: String) -> [String?] {
        (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            guard r.location != NSNotFound, let range = Range(r, in: text) else { return nil }
            return String(text[range])
        }
    }
}

extension Array where Element == String? {
    /// 取第 i 个捕获组，没有返回 nil
    func g(_ i: Int) -> String? {
        guard i < count else { return nil }
        return self[i]
    }
}

extension String {
    /// 空串变 nil，方便 `clean(a) ?? clean(b) ?? ""` 这种链式回退
    var nonEmpty: String? { isEmpty ? nil : self }
}

// MARK: - 文本工具

enum MissAVText {
    static func decodeEntities(_ s: String) -> String {
        var r = s
        r = r.replacingOccurrences(of: "&hellip;", with: "…")
        r = r.replacingOccurrences(of: "&nbsp;", with: " ")
        r = r.replacingOccurrences(of: "&amp;", with: "&")
        r = r.replacingOccurrences(of: "&quot;", with: "\"")
        r = r.replacingOccurrences(of: "&#39;", with: "'")
        r = r.replacingOccurrences(of: "&#x27;", with: "'")
        r = r.replacingOccurrences(of: "&apos;", with: "'")
        r = r.replacingOccurrences(of: "&lt;", with: "<")
        r = r.replacingOccurrences(of: "&gt;", with: ">")
        // 数字实体 &#123; / &#x7b;
        for groups in MissAVRX.all(#"&#(\d+);"#, in: r) {
            if let n = groups.g(1), let v = Int(n), let scalar = UnicodeScalar(v) {
                r = r.replacingOccurrences(of: "&#\(n);", with: String(scalar))
            }
        }
        return r
    }

    static func stripTags(_ s: String) -> String {
        decodeEntities(MissAVRX.replace(#"<[^>]*>"#, in: s, with: ""))
    }

    /// 去标签、解实体、空白折叠成一个空格并去首尾空白
    static func clean(_ s: String?) -> String {
        stripTags(s ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// 协议相对地址补 https，http 升 https；data: URI 和空串原样返回
    static func normalizeHTTPS(_ u: String?) -> String {
        guard var s = u?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return "" }
        if s.hasPrefix("//") { s = "https:" + s }
        else if s.hasPrefix("http://") { s = "https://" + s.dropFirst("http://".count) }
        return s
    }

    /// 繁体转简体：用系统自带的繁简转换（CFStringTransform），
    /// 不自己写对照表；转不了的字符原样保留，英文/数字不受影响。
    static func simplifiedChinese(_ s: String) -> String {
        // 注意：StringTransform 没有 traditionalToSimplified 这个成员（构建 #24
        // 在这行报过错），用 ICU 转换名 "Traditional-Simplified" 才编得过。
        s.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? s
    }

    /// 秒数转 H:MM:SS 或 M:SS
    static func formatSeconds(_ seconds: Int) -> String {
        guard seconds > 0 else { return "" }
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
}

// MARK: - 去广告（MissAV 页面结构适配，自己重写）
//
// 站上的广告不要留在 App 里。解析入口（parseHome / parseList / parseDetail）
// 都先过 stripAds：
//   1. 整段删掉 <script> / <style> / <template> / <noscript> / <iframe>；
//      广告脚本和外嵌广告框都在这里面。注意：详情页提 m3u8 必须在 stripAds
//      之前做，m3u8 藏在 <script> 里，见 parseDetail。
//   2. 整块删掉 class / id 含广告标记的元素（dplayer / ssp-placement /
//      pgx-slot / pgx-card 等），用标签配对计数切整块，不只删开标签。
//   3. 删掉指向站外的 <a>（missav.* / surrit.com 之外全是推广外链）。
//   4. 推广文案过滤：标题、分区名、字段值命中推广词的直接丢弃（isPromo），
//      推广卡片不进列表，推广分区不成节。

enum MissAVAdFilter {
    /// 广告块的 class / id 标记（MissAV 页面实测出现的几类 + 通用广告标记）。
    /// 只按完整词匹配，不按 "card" 这种通用词匹配，避免误删视频卡片。
    static let adClassMarkers = [
        "dplayer", "ssp-placement", "pgx-slot", "pgx-card",
        "advertisement", "adsbygoogle", "sponsored", "popunder",
        "outbrain", "taboola", "ad-banner", "ad-container", "ad-slot",
    ]

    /// 推广文案关键词（标题 / 分区名 / 字段值命中即视为推广内容）。
    static let promoKeywords = [
        "广告", "赞助", "推广", "免费领取", "点击进入", "立即下载", "下载app",
        "博彩", "赌场", "casino", "sponsor", "advertisement",
        "澳门", "棋牌", "裸聊", "同城约", "约炮",
    ]

    /// 站内白名单域名：站内链接和 surrit 播放域名保留，其余外链视为推广
    /// 注意：站方详情链接是绝对地址 https://missav.media/en/...，
    /// missav.media / missav.fans 必须在白名单里，否则 stripAds 会把
    /// 站内卡片链接整段删掉，parseList 一个都抓不到（分类空数据的
    /// 一半根因）；mrstcdn.store 是封面 / 播放 CDN。
    static let allowedHosts = ["missav.ai", "missav.ws", "missav123.com", "missav.media", "missav.fans", "surrit.com", "mrstcdn.store"]

    static func isPromo(_ s: String?) -> Bool {
        guard let s, !s.isEmpty else { return false }
        let lower = s.lowercased()
        return promoKeywords.contains { lower.contains($0.lowercased()) }
    }

    static func stripAds(_ html: String) -> String {
        var result = html
        // 0. 先删 Alpine 指令属性（x-data / x-init / x-show / @click / :class …）：
        //    属性值本身就是 JS 源码（含 searchHistory、Cookies.set），且值里
        //    常有 =>，后面 stripTags 会在第一个 > 处把标签截断、把后半段
        //    JS 当正文漏出来。只删属性、留标签本身。
        result = MissAVRX.replace(
            #"(?s)\s+(?:x-data|x-init|x-show|x-text|x-html|x-model|x-bind(?::[a-zA-Z0-9_-]+)?|x-on(?::[a-zA-Z0-9_.-]+)?|@[a-zA-Z0-9_.-]+|:[a-zA-Z0-9_.-]+)\s*=\s*"[^"]*""#,
            in: result, with: "",
            options: [.caseInsensitive]
        )
        // 1. 脚本 / 样式 / 模板 / 兜底内容 / 内嵌框整段删
        for tag in ["script", "style", "template", "noscript", "iframe"] {
            result = MissAVRX.replace(
                "(?s)<\(tag)\\b[^>]*>.*?</\(tag)\\s*>",
                in: result, with: "",
                options: [.caseInsensitive]
            )
        }
        // 2. 广告标记元素整块删
        result = removeAdElements(result)
        // 3. 站外推广链接整段删（白名单域名之外；missav.media / .fans /
        //    mrstcdn.store 必须在白名单里，站内卡片链接和封面 CDN 都是
        //    这些域名，删了就解析不到卡片）
        result = MissAVRX.replace(
            "(?s)<a\\b[^>]*href=\"https?://(?!(?:[a-z0-9-]+\\.)*(?:missav\\.ai|missav\\.ws|missav123\\.com|missav\\.media|missav\\.fans|surrit\\.com|mrstcdn\\.store))[^\\\"]*\"[^>]*>.*?</a>",
            in: result, with: "",
            options: [.caseInsensitive]
        )
        return result
    }

    /// 删掉 class / id 含广告标记的元素整块（开标签到配对的闭标签）。
    static func removeAdElements(_ html: String) -> String {
        var result = html
        let marker = adClassMarkers.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let pattern = "<(div|section|aside|span|a)\\b[^>]*\\b(?:class|id)\\s*=\\s*\"[^\"]*(?:\(marker))[^\"]*\"[^>]*>"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return result }
        let matches = re.matches(in: result, range: NSRange(result.startIndex..., in: result))
        // 从后往前删，前面匹配的 range 不失效
        for m in matches.reversed() {
            guard let tagRange = Range(m.range(at: 1), in: result),
                  let openRange = Range(m.range, in: result) else { continue }
            let tag = String(result[tagRange]).lowercased()
            if let end = endOfElement(in: result, tag: tag, from: openRange.upperBound) {
                result.removeSubrange(openRange.lowerBound..<end)
            } else {
                result.removeSubrange(openRange)
            }
        }
        return result
    }

    /// 从 from 开始按同名标签配对计数，找到闭标签结束位置；没闭合返回 nil
    private static func endOfElement(in html: String, tag: String, from: String.Index) -> String.Index? {
        guard let openRe = try? NSRegularExpression(pattern: "<\(tag)(?:\\s[^>]*)?>", options: [.caseInsensitive]),
              let closeRe = try? NSRegularExpression(pattern: "</\(tag)\\s*>", options: [.caseInsensitive])
        else { return nil }
        var depth = 1
        var idx = from
        while idx < html.endIndex {
            let rest = NSRange(idx..., in: html)
            let nextOpen = openRe.firstMatch(in: html, range: rest)
            let nextClose = closeRe.firstMatch(in: html, range: rest)
            let openLoc = nextOpen.map { $0.range.location } ?? Int.max
            let closeLoc = nextClose.map { $0.range.location } ?? Int.max
            if closeLoc == Int.max && openLoc == Int.max { return nil }
            if openLoc < closeLoc, let open = nextOpen, let openRange = Range(open.range, in: html) {
                // 自闭合 <tag ... /> 不计深度
                if !html[openRange].hasSuffix("/>") { depth += 1 }
                idx = openRange.upperBound
            } else if let close = nextClose, let closeRange = Range(close.range, in: html) {
                depth -= 1
                idx = closeRange.upperBound
                if depth == 0 { return idx }
            } else {
                return nil
            }
        }
        return nil
    }
}

// MARK: - 站内 HTML 解析

enum MissAVParse {
    // MARK: 编号

    /// 变体后缀：-english-subtitle（英字版）、-uncensored-leak（无码流出版）
    static let variantSuffixes = ["-uncensored-leak", "-english-subtitle"]

    /// 去掉变体后缀，返回（基础编号小写，是否无码流出）
    static func baseCode(_ code: String) -> (base: String, uncensoredLeak: Bool) {
        var c = code.lowercased()
        var leak = false
        for suffix in variantSuffixes {
            if c.hasSuffix(suffix) {
                if suffix == "-uncensored-leak" { leak = true }
                c = String(c.dropLast(suffix.count))
                break
            }
        }
        return (c, leak)
    }

    /// 关键词去横杠小写后当编号试详情：dldss576 -> dldss-576（在末尾数字串前补横杠）
    static func dashBeforeTrailingDigits(_ code: String) -> String? {
        guard let range = code.range(of: #"\d+$"#, options: .regularExpression) else { return nil }
        let head = String(code[..<range.lowerBound])
        guard !head.isEmpty, !head.hasSuffix("-") else { return nil }
        return head + "-" + String(code[range])
    }

    /// 输入可能是完整地址 / 语言前缀 / 带横杠编号，统一取最后一段小写编号
    static func normalizeCode(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let q = s.firstIndex(of: "?") { s = String(s[..<q]) }
        if let h = s.firstIndex(of: "#") { s = String(s[..<h]) }
        if s.contains("/") { s = s.split(separator: "/").last.map(String.init) ?? s }
        if ["en", "zh", "ja", "ko"].contains(s) { return "" }
        return s
    }

    // MARK: 元信息

    static func metaContent(_ html: String, property: String) -> String {
        MissAVText.clean(
            MissAVRX.first(#"<meta[^>]*property="\#(property)"[^>]*content="([^"]*)""#, in: html).g(1)
            ?? MissAVRX.first(#"<meta[^>]*content="([^"]*)"[^>]*property="\#(property)""#, in: html).g(1)
        )
    }

    static func metaName(_ html: String, name: String) -> String {
        MissAVText.clean(
            MissAVRX.first(#"<meta[^>]*name="\#(name)"[^>]*content="([^"]*)""#, in: html).g(1)
            ?? MissAVRX.first(#"<meta[^>]*content="([^"]*)"[^>]*name="\#(name)""#, in: html).g(1)
        )
    }

    /// 详情页字段：找到 label 文本，取到所在小块结束前的内容，提 <a> 文本；
    /// 没有 <a> 则取冒号后的纯文本。推广文案直接过滤掉。
    ///
    /// label 定位必须收紧：站方真实结构是 <span>Code:</span> 这种独立词加冒号。
    /// 直接 range(of:) 会命中 JS 里的同名标识（body 的 x-data 里有
    /// codeURIComponent、弹窗上有 labelledby、meta 里有 director），窗口
    /// 截到后面大段 Alpine/JS 源码，再经 clean 当正文漏到界面上——详情页
    /// 标题下那段 searchHistory、Cookies.set 就是这么来的。所以这里只认
    /// 独立词（前后都不是标识符字符）且后面跟冒号的出现位置；再加一道
    /// JS 特征兜底，带脚本特征的文本一律不要。
    static func fieldLabelRange(_ html: String, label: String) -> Range<String.Index>? {
        var from = html.startIndex
        while let r = html.range(of: label, options: .caseInsensitive, range: from..<html.endIndex) {
            let beforeOK: Bool = {
                guard r.lowerBound > html.startIndex else { return true }
                let c = html[html.index(before: r.lowerBound)]
                return !(c.isLetter || c.isNumber || c == "_" || c == "-")
            }()
            let afterOK: Bool = {
                guard r.upperBound < html.endIndex else { return false }
                let c = html[r.upperBound]
                return !(c.isLetter || c.isNumber || c == "_" || c == "-")
            }()
            if beforeOK, afterOK {
                var idx = r.upperBound
                while idx < html.endIndex && html[idx].isWhitespace { idx = html.index(after: idx) }
                if idx < html.endIndex && html[idx] == ":" { return r }
            }
            from = r.upperBound
        }
        return nil
    }

    /// JS 源码特征：字段值里出现这些一定是脚本漏出来的，不是正文。
    static func looksLikeJS(_ s: String) -> Bool {
        ["searchHistory", "Cookies.", "getSearchHistory", "window.", "document.",
         "localStorage", "=>", "function(", "JSON.stringify", "addEventListener"]
            .contains { s.contains($0) }
    }

    static func fieldValues(_ html: String, label: String) -> [String] {
        let labels = ["Release date", "Code", "Title", "Actress", "Genre", "Series", "Maker", "Director", "Label"]
        guard let labelRange = fieldLabelRange(html, label: label) else { return [] }
        let tail = String(html[labelRange.upperBound...])
        var window = String(tail.prefix(3000))
        // 截到本字段所在小块结束：四个闭标签里位置最早的那个
        let closers = ["</div>", "</li>", "</tr>", "</section>"]
        var cutAt: String.Index? = nil
        for closer in closers {
            if let r = window.range(of: closer, options: .caseInsensitive) {
                if cutAt == nil || r.lowerBound < cutAt! { cutAt = r.lowerBound }
            }
        }
        if let cutAt { window = String(window[..<cutAt]) }
        // 再截到下一个已知字段 label（防止小块没闭合时串到下一字段）
        for other in labels where other.lowercased() != label.lowercased() {
            if let r = window.range(of: other, options: .caseInsensitive) {
                window = String(window[..<r.lowerBound])
            }
        }
        let links = MissAVRX.all(#"<a\b[^>]*>([\s\S]*?)</a>"#, in: window)
            .map { MissAVText.clean($0.g(1)) }
            .filter { !$0.isEmpty && !MissAVAdFilter.isPromo($0) && !looksLikeJS($0) }
        if !links.isEmpty { return links }
        var text = MissAVText.clean(window)
        if let colon = text.firstIndex(of: ":") ?? text.firstIndex(of: "：") {
            text = MissAVText.clean(String(text[text.index(after: colon)...]))
        }
        // 字段值都是短文本（编号 / 日期 / 人名 / 厂牌）：超长或带 JS 特征
        // 的一定是脚本漏出来的，直接丢掉，别当正文显示。
        guard !text.isEmpty, !MissAVAdFilter.isPromo(text), !looksLikeJS(text), text.count <= 200 else { return [] }
        return [text]
    }

    // MARK: 列表卡片

    /// 详情链接：站方用绝对地址 https://missav.media/en/编号（相对地址
    /// /en/编号 也可能出现），前缀 /dm265/ 可变，按 href 原样取相对
    /// path（第 1 组）；编号必须含数字（DLDSS-576、SIRO-5778、
    /// FC2-PPV-1234567），这样 /en/genres/...、/en/actresses/Yukine-Nagasaki
    /// 这类无数字 slug 自动排除。
    /// 旧写法只认 href="/en/..." 相对地址，站方实际全是绝对地址，
    /// parseList 一条都匹配不到，分类永远空——这是分类空数据的另一半根因。
    static let detailLinkPattern = #"href="(?:https?://(?:[a-z0-9-]+\.)*missav\.[a-z]+)?((?:/dm\d+)?/(?:en|zh|ja|ko)/([a-z0-9]+(?:-[a-z0-9]+)*))[^"]*""#

    static func parseCard(linkGroups: [String?], chunk: String) -> VideoCard? {
        guard let path = linkGroups.g(1), var rawCode = linkGroups.g(2) else { return nil }
        rawCode = rawCode.lowercased()
        guard rawCode.rangeOfCharacter(from: .decimalDigits) != nil else { return nil }
        let (id, leak) = baseCode(rawCode)
        guard !id.isEmpty else { return nil }
        // 时长：卡片上的 H:MM:SS 或 M:SS
        let duration = MissAVRX.first(#"(\d{1,2}:\d{2}:\d{2}|\d{1,2}:\d{2})"#, in: chunk).g(1) ?? ""
        // 标题：链接的 title 属性优先；没有就扫 chunk 里所有 <a> 的内文，
        // 取第一个非空的（封面 <a> 里只有 <img>，内文为空，要跳过它取标题 <a>）。
        // 角标文字（Uncensored / 無碼）和时长串不算标题。
        var title = ""
        for groups in MissAVRX.all(#"title="([^"]*)""#, in: chunk) {
            let t = MissAVText.clean(groups.g(1))
            if !t.isEmpty { title = t; break }
        }
        if title.isEmpty {
            for groups in MissAVRX.all(#"<a\b[^>]*>([\s\S]*?)</a>"#, in: chunk) {
                var t = MissAVText.clean(groups.g(1))
                if !duration.isEmpty { t = MissAVText.clean(t.replacingOccurrences(of: duration, with: "")) }
                if t.isEmpty || t == "Uncensored" || t == "無碼" || t == "无码" { continue }
                title = t
                break
            }
        }
        guard !title.isEmpty, !MissAVAdFilter.isPromo(title) else { return nil }
        // HTML 页标题是繁体中文（分类走 /zh/ 页）：显示前用系统繁简转换
        // 转简体；英文标题转了也没变化，不用分语言判断。
        title = MissAVText.simplifiedChinese(title)
        // 真卡片块里一定有封面图（cover-t.jpg）或时长；导航 / 页脚的
        // 链接（/en/actresses、/en/10musume 这类）两者都没有，拦在这里，
        // 否则它们会被当成视频卡片混进列表。
        guard chunk.contains("cover-t.jpg") || !duration.isEmpty else { return nil }
        // 封面：卡片图是懒加载，取 data-src / data-original / src；1px 占位和 data: URI 不要。
        // 注意顺序：卡片块里 <video data-src="...preview.mp4"> 在 <img data-src="...cover-t.jpg">
        // 前面，直接取第一个会把预览视频当封面，缩略图加载不出来；优先取 cover-t.jpg。
        var cover = ""
        var firstCandidate = ""
        for groups in MissAVRX.all(#"(?:data-src|data-original|src)\s*=\s*"([^"]+)""#, in: chunk) {
            guard let u = groups.g(1), !u.isEmpty else { continue }
            if u.hasPrefix("data:") { continue }
            let lower = u.lowercased()
            if lower.contains("placeholder") || lower.contains("blank") || lower.contains("1px") { continue }
            if lower.contains(".gif") && !lower.contains("thumb") { continue }
            if lower.contains(".mp4") { continue }
            let normalized = MissAVText.normalizeHTTPS(u)
            if firstCandidate.isEmpty { firstCandidate = normalized }
            if lower.contains("cover-t.jpg") {
                cover = normalized
                break
            }
        }
        if cover.isEmpty { cover = firstCandidate }
        let uncensored = leak
            || chunk.range(of: "Uncensored", options: .caseInsensitive) != nil
            || chunk.contains("無碼") || chunk.contains("无码")
        // 中字版本身就是独立条目（编号带 -chinese-subtitle 后缀），卡片上打中字标。
        let hasChineseSubtitle = rawCode.hasSuffix("-chinese-subtitle")
        return VideoCard(
            id: id, code: id.uppercased(), title: title, cover: cover,
            duration: duration, uncensored: uncensored, detailPath: path,
            hasChineseSubtitle: hasChineseSubtitle
        )
    }

    /// 整页抓卡片：先去广告，再按详情链接切段解析，去重。空页返回 []，由调用方抛 empty。
    /// 直接用正则匹配的 range 定位（不用字符串查找，同一 href 出现两次时也不会错位）。
    /// 同一张卡片在 HTML 里有 3 个链接（封面、时长、标题），编号相同且紧挨着；
    /// 把连续同编号的几段拼成一段再解析，否则封面（在第一段）和标题 / 时长
    /// （在后两段）永远不在同一段里，封面取不到、标题取不到。
    static func parseList(html: String) -> [VideoCard] {
        let cleanHTML = MissAVAdFilter.stripAds(html)
        guard let re = try? NSRegularExpression(pattern: detailLinkPattern) else { return [] }
        let matches = re.matches(in: cleanHTML, range: NSRange(cleanHTML.startIndex..., in: cleanHTML))
        var out: [VideoCard] = []
        var seen = Set<String>()
        var pendingID = ""
        var pendingGroups: [String?]? = nil
        var pendingChunk = ""
        func flush() {
            guard let groups = pendingGroups, !pendingChunk.isEmpty else { return }
            if let card = parseCard(linkGroups: groups, chunk: pendingChunk), !seen.contains(card.id) {
                seen.insert(card.id)
                out.append(card)
            }
            pendingID = ""
            pendingGroups = nil
            pendingChunk = ""
        }
        for (idx, m) in matches.enumerated() {
            guard let matchRange = Range(m.range, in: cleanHTML) else { continue }
            let groups: [String?] = (0..<m.numberOfRanges).map { i in
                let r = m.range(at: i)
                guard r.location != NSNotFound, let range = Range(r, in: cleanHTML) else { return nil }
                return String(cleanHTML[range])
            }
            // 每个链接取从它开始到下一个链接之前的一段当 chunk（封面 / 时长 / 角标都在附近）
            let start = matchRange.lowerBound
            let end: String.Index
            if idx + 1 < matches.count, let nextRange = Range(matches[idx + 1].range, in: cleanHTML) {
                end = nextRange.lowerBound
            } else {
                end = cleanHTML.index(start, offsetBy: min(4000, cleanHTML.distance(from: start, to: cleanHTML.endIndex)))
            }
            let chunk = String(cleanHTML[start..<end])
            let code = groups.g(2)?.lowercased() ?? ""
            let (id, _) = baseCode(code)
            if !id.isEmpty, id == pendingID {
                pendingChunk += chunk
            } else {
                flush()
                pendingID = id
                pendingGroups = groups
                pendingChunk = chunk
            }
        }
        flush()
        return out
    }

    // MARK: 首页

    /// 分区标题中英映射：中文归一成英文 canonical，未知分区保留原名。
    /// 页头 h1 是站名标题（Watch HD JAV Online...）时，它起的那节就是首节推荐。
    static func canonicalSectionTitle(_ raw: String) -> String {
        if raw.contains("Watch HD JAV") { return "Recommended for you" }
        switch raw {
        case "推薦", "推荐": return "Recommended for you"
        case "新作": return "New Releases"
        case "最近更新": return "Recent update"
        case "無碼", "无码": return "Uncensored"
        case "隨機", "随机": return "Random"
        default: return raw
        }
    }

    /// 已知分区名（中英文都认：Recommended/推薦、New Releases/新作、
    /// Recent update/最近更新、Uncensored/無碼、Random/隨機、Creampie、
    /// Big Breasts、Wife 等）；未知分区有卡片也保留为一节，见 parseHome。
    static func parseHome(html: String) -> HomeResponse {
        let cleanHTML = MissAVAdFilter.stripAds(html)
        // 按 h1/h2/h3/h4 切段：每个标题起一节，到下一个标题为止
        let headings = MissAVRX.all(#"<h[1234][^>]*>([\s\S]*?)</h[1234]>"#, in: cleanHTML)
        var sections: [HomeSection] = []
        if !headings.isEmpty {
            // 标题在原文中的位置
            var bounds: [(title: String, start: String.Index, end: String.Index)] = []
            var searchFrom = cleanHTML.startIndex
            for h in headings {
                guard let raw = h.g(1) else { continue }
                let title = MissAVText.clean(raw)
                guard !title.isEmpty,
                      let r = cleanHTML.range(of: raw, range: searchFrom..<cleanHTML.endIndex) ?? cleanHTML.range(of: title, range: searchFrom..<cleanHTML.endIndex)
                else { continue }
                bounds.append((title: title, start: r.lowerBound, end: r.upperBound))
                searchFrom = r.upperBound
            }
            for (idx, b) in bounds.enumerated() {
                let segEnd = idx + 1 < bounds.count ? bounds[idx + 1].start : cleanHTML.endIndex
                let segment = String(cleanHTML[b.end..<segEnd])
                let items = parseList(html: segment)
                guard !items.isEmpty else { continue }
                let title = canonicalSectionTitle(b.title)
                guard !MissAVAdFilter.isPromo(title) else { continue }
                if let existing = sections.firstIndex(where: { $0.title == title }) {
                    var merged = sections[existing].items
                    var seen = Set(merged.map { $0.id })
                    for item in items where !seen.contains(item.id) {
                        seen.insert(item.id)
                        merged.append(item)
                    }
                    sections[existing].items = merged
                } else {
                    sections.append(HomeSection(title: title, items: items))
                }
            }
            // 首节兜底：实测首页前 12 条卡片在第一个标题之前（抓到的首页文本里
            // "Recent update" 之前已有 12 条），首节标题不在 h1–h4 里时这段
            // 会被漏掉。去重后放最前面当推荐节。
            if let first = bounds.first {
                let headItems = parseList(html: String(cleanHTML[..<first.start]))
                if !headItems.isEmpty {
                    let seen = Set(sections.flatMap { $0.items.map { $0.id } })
                    let fresh = headItems.filter { !seen.contains($0.id) }
                    if !fresh.isEmpty {
                        sections.insert(HomeSection(title: "Recommended for you", items: fresh), at: 0)
                    }
                }
            }
        }
        // 兜底：没切出任何节但整页有卡片，整页算一节
        if sections.isEmpty {
            let items = parseList(html: cleanHTML)
            if !items.isEmpty {
                sections.append(HomeSection(title: "Recommended for you", items: items))
            }
        }
        return HomeResponse(sections: sections)
    }

    // MARK: m3u8 提取（2026-12-02 用真实详情页 HTML 验证过）
    //
    // 0）Dean Edwards 打包 JS（当前唯一正路）：详情页播放地址藏在
    //    eval(function(p,a,c,k,e,d){...}('...',17,17,'m3u8|...|source'.split('|'),0,{})) 里，
    //    解包后是 source='https://c-surrit.mrstcdn.store/{uuid}/playlist.m3u8'
    //    （主播放列表，另有 720p/1080p 分档）。dldss-576、cawb-056、
    //    cawb-073-uncensored-leak 三个详情页同款格式，解出的主列表
    //    curl 实测 200、692 字节、是合法 master m3u8（有 Referer 和
    //    无 Referer 都 200）；旧地址 https://surrit.mrstcdn.store/... 回
    //    403 "Cloudflare protection detected"，CDN 早就换了。
    // 1）～3）是旧格式回退（surrit.com 时代），留着以防站方改回去。

    /// 解 Dean Edwards 打包串：按进制把字典词按下标倒序代回打包串，
    /// 再从解出的源码里提 master playlist 地址。
    static func streamURLFromPackedJS(_ html: String) -> String? {
        guard let kString = MissAVRX.first(#"'(m3u8\|[^']*)'\.split\('\|'\)"#, in: html).g(1) else { return nil }
        let packedGroups = MissAVRX.first(#"\}\('(.*?)',(\d+),(\d+),'"#, in: html)
        guard let packed = packedGroups.g(1),
              let base = Int(packedGroups.g(2) ?? ""),
              let count = Int(packedGroups.g(3) ?? ""),
              base >= 2, base <= 36, count > 0
        else { return nil }
        let dict = kString.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard dict.count >= count else { return nil }
        var decoded = packed
        // 打包器就是倒序代回：下标从 count-1 到 0，词为空跳过（空词
        // 对应的原字符保持原样，比如字典第 12 项是空串时 'c' 保留，
        // 拼出 c-surrit.mrstcdn.store 这个 host 前缀）。
        for idx in stride(from: count - 1, through: 0, by: -1) {
            let word = dict[idx]
            guard !word.isEmpty else { continue }
            let token = baseDigits(idx, base: base)
            let pattern = "\\b\(NSRegularExpression.escapedPattern(for: token))\\b"
            // 替换模板里的 $ 要转义成 $$，否则会被当成捕获组引用
            let template = word.replacingOccurrences(of: "$", with: "$$")
            decoded = MissAVRX.replace(pattern, in: decoded, with: template)
        }
        // 解出的源码里只有 master 含 playlist.m3u8（720p/1080p 分档
        // 是 video.m3u8），取第一个就是自适应主列表，AVPlayer 自己选档。
        return MissAVRX.first(#"https://[A-Za-z0-9\-./_]+playlist\.m3u8"#, in: decoded).g(0)
    }

    /// 数字转指定进制（打包器词典下标用的是该进制写法，如 17 进制的 16 是 "g"）
    private static func baseDigits(_ n: Int, base: Int) -> String {
        let digits = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        guard n > 0 else { return "0" }
        var value = n
        var out = ""
        while value > 0 {
            out = String(digits[value % base]) + out
            value /= base
        }
        return out
    }

    /// 1）混淆 JS：'m3u8|...|video，捕获组按 | 切分倒序拼
    ///    https://surrit.com/{uuid}/playlist.m3u8
    ///    例 'm3u8|0469e7e38d84|9343|488f|4161|88c7e9f6|com|surrit|https|video
    ///    -> https://surrit.com/88c7e9f6-4161-488f-9343-0469e7e38d84/playlist.m3u8
    static func streamURLFromObfuscatedJS(_ html: String) -> String? {
        guard let group = MissAVRX.first(#"'m3u8(.*?)video"#, in: html).g(1) else { return nil }
        // 注意：Swift 的 split 默认丢空串，Python 的 split("|") 会保留；
        // 这里必须保留空串，否则倒序后的下标全错位。
        let rawParts = group.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        let arr = Array(rawParts.reversed())
        // 标准形：捕获组首尾是 "|"，倒序后下标 1..8 有效
        // （["", "https", "surrit", "com", uuid5...uuid1, ""]）
        if arr.count >= 9, arr[1] == "http" || arr[1] == "https" {
            let uuid = arr[4...8].joined(separator: "-")
            guard uuid.range(of: #"^[0-9a-fA-F-]+$"#, options: .regularExpression) != nil else { return nil }
            return "\(arr[1])://\(arr[2]).\(arr[3])/\(uuid)/playlist.m3u8"
        }
        // 宽松形：首尾没有 "|"，倒序后下标 0..7 有效
        if arr.count >= 8, arr[0] == "http" || arr[0] == "https" {
            let uuid = arr[3...7].joined(separator: "-")
            guard uuid.range(of: #"^[0-9a-fA-F-]+$"#, options: .regularExpression) != nil else { return nil }
            return "\(arr[0])://\(arr[1]).\(arr[2])/\(uuid)/playlist.m3u8"
        }
        return nil
    }

    /// 2）直接找 https?://....m3u8（优先 surrit.com 的）
    static func streamURLFromDirectLink(_ html: String) -> String? {
        let flat = html.replacingOccurrences(of: #"\\\/"#, with: "/")
        let all = MissAVRX.all(#"https?://[^\s\"'<>]+\.m3u8(?:\?[^\s\"'<>]*)?"#, in: flat)
            .compactMap { $0.g(0) }
            .map { MissAVText.normalizeHTTPS($0) }
        if let surrit = all.first(where: { $0.contains("surrit.com") }) { return surrit }
        return all.first
    }

    /// 3）找 surrit.com/{uuid}/，拼 playlist.m3u8
    static func streamURLFromSurritPath(_ html: String) -> String? {
        let flat = html.replacingOccurrences(of: #"\\\/"#, with: "/")
        guard let uuid = MissAVRX.first(#"surrit\.com/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})"#, in: flat).g(1)
        else { return nil }
        return "https://surrit.com/\(uuid)/playlist.m3u8"
    }

    static func extractStreamURL(_ html: String) -> String? {
        streamURLFromPackedJS(html)
            ?? streamURLFromObfuscatedJS(html)
            ?? streamURLFromDirectLink(html)
            ?? streamURLFromSurritPath(html)
    }

    // MARK: 详情

    /// 详情页解析。注意：m3u8 必须先从原始 HTML 提（它在 <script> 里），
    /// 再去广告解析其余字段；详情页没有相关视频区块，不解析相关视频。
    static func parseDetail(html: String, code: String) -> VideoDetail {
        let streamURL = extractStreamURL(html)
        let cleanHTML = MissAVAdFilter.stripAds(html)
        let (id, leak) = baseCode(normalizeCode(code))
        let displayCode = MissAVText.clean(fieldValues(cleanHTML, label: "Code").first).nonEmpty ?? id.uppercased()

        // 标题：og:title -> twitter:title -> h1，去掉站名后缀
        var title = metaContent(cleanHTML, property: "og:title").nonEmpty
            ?? metaName(cleanHTML, name: "twitter:title").nonEmpty
            ?? MissAVText.clean(MissAVRX.first(#"<h1[^>]*>([\s\S]*?)</h1>"#, in: cleanHTML).g(1)).nonEmpty
            ?? ""
        title = MissAVRX.replace(#"\s*[-|]\s*MissAV\s*$"#, in: title, with: "")
        title = MissAVRX.replace(#"^MissAV\s*[-|]\s*"#, in: title, with: "")
        title = MissAVText.clean(title)
        if MissAVAdFilter.isPromo(title) { title = "" }

        // 封面：og:image -> twitter:image -> video[data-poster]；卡片图是 1px 占位，不用它
        var cover = metaContent(cleanHTML, property: "og:image").nonEmpty
            ?? metaName(cleanHTML, name: "twitter:image").nonEmpty
            ?? MissAVText.clean(MissAVRX.first(#"<video\b[^>]*data-poster="([^"]*)""#, in: cleanHTML).g(1)).nonEmpty
            ?? ""
        cover = MissAVText.normalizeHTTPS(cover)
        if cover.hasPrefix("data:") { cover = "" }

        // 发布日期：og:video:release_date -> <time datetime> -> "Release date" 字段
        var releaseDate = metaContent(cleanHTML, property: "og:video:release_date")
        if releaseDate.isEmpty {
            releaseDate = MissAVText.clean(
                MissAVRX.first(#"<time\b[^>]*datetime="(\d{4}-\d{2}-\d{2})"#, in: cleanHTML).g(1)
            )
        }
        if releaseDate.isEmpty {
            releaseDate = fieldValues(cleanHTML, label: "Release date").first ?? ""
        }
        if MissAVRX.first(#"^(\d{4}-\d{2}-\d{2})"#, in: releaseDate).g(1) == nil,
           let d = MissAVRX.first(#"(\d{4}-\d{2}-\d{2})"#, in: releaseDate).g(1) {
            releaseDate = d
        }

        // 时长：详情页文本里没有时长，只看 og:video:duration / 播放器时间；取不到留空
        var duration = ""
        if let secStr = metaContent(cleanHTML, property: "og:video:duration").nonEmpty,
           let sec = Int(secStr) {
            duration = MissAVText.formatSeconds(sec)
        }
        if duration.isEmpty {
            duration = MissAVText.clean(
                MissAVRX.first(#"class="[^"]*plyr__time--duration[^"]*"[^>]*>([^<]*)<"#, in: cleanHTML).g(1)
            )
        }
        if duration.isEmpty,
           let max = MissAVRX.first(#"data-plyr=['"]seek['"][^>]*aria-valuemax="(\d+)""#, in: cleanHTML).g(1),
           let sec = Int(max) {
            duration = MissAVText.formatSeconds(sec)
        }

        let actress = fieldValues(cleanHTML, label: "Actress")
        let genres = fieldValues(cleanHTML, label: "Genre")
        let series = fieldValues(cleanHTML, label: "Series").first ?? ""
        let maker = fieldValues(cleanHTML, label: "Maker").first ?? ""
        let director = fieldValues(cleanHTML, label: "Director").first ?? ""
        let label = fieldValues(cleanHTML, label: "Label").first ?? ""

        let uncensored = leak
            || genres.contains { $0.range(of: "Uncensored", options: .caseInsensitive) != nil }
            || cleanHTML.range(of: "Uncensored", options: .caseInsensitive) != nil

        return VideoDetail(
            id: id,
            code: displayCode.isEmpty ? id.uppercased() : displayCode,
            title: title,
            cover: cover,
            duration: duration,
            uncensored: uncensored,
            detailPath: "/en/\(id)",
            releaseDate: releaseDate,
            actress: actress,
            genres: genres,
            series: series,
            maker: maker,
            director: director,
            label: label,
            streamURL: streamURL,
            streamFound: streamURL != nil
        )
    }
}

// MARK: - 直连客户端

actor MissAVClient {
    static let shared = MissAVClient()

    /// iPhone Safari 当前版 UA（桌面 UA 会拿到另一套版面，解析会错；
    /// 黑料也是写死当前版 Safari UA 直连，不用默认的 CFNetwork UA）
    static let iPhoneUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    /// 同站域名只写一处，按顺序试。missav.media / .fans 放最前面：
    /// 服务器实测它们直接回 200、服务端渲染（列表 12 张卡片、详情
    /// 200），不弹 Cloudflare 挑战；missav.ai / .ws / .123 全是
    /// 403 Just a moment，只能走 WebView 兜底，放后面当后备。
    static let hosts = ["missav.media", "missav.fans", "missav.ai", "missav.ws", "missav123.com"]

    /// 上次成功的域名下标，下次先试它
    private var hostIndex = 0

    /// 挑战页特征：Cloudflare Just a moment / Attention Required
    static let challengeMarkers = ["just a moment", "attention required", "challenges.cloudflare.com", "cf-challenge"]

    static func isChallengeHTML(_ html: String) -> Bool {
        let lower = html.lowercased()
        return challengeMarkers.contains { lower.contains($0) }
    }

    /// 内容页：不是挑战页、且至少含一个详情链接（/en/编号这种），
    /// 或含详情页标志（og:title / Release date，详情页没有相关视频区块）。
    /// 首页空数据的根因就是这里没卡住：以前 WebView 第一次 didFinish
    /// 就把挑战页 HTML 当成功返回，解析不到卡片就报空。
    static func isContentHTML(_ html: String) -> Bool {
        guard !isChallengeHTML(html) else { return false }
        if !MissAVRX.first(MissAVParse.detailLinkPattern, in: html).isEmpty { return true }
        if !MissAVParse.metaContent(html, property: "og:title").isEmpty { return true }
        return html.contains("Release date")
    }

    // MARK: 抓取

    /// 单次请求，不重试；失败由调用方换域名
    private func download(urlString: String) async throws -> String {
        guard let url = URL(string: urlString) else { throw MissAVError.badURL }
        var request = URLRequest(url: url)
        request.setValue(Self.iPhoneUA, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        // 单域名 10 秒：服务器实测直连 200 一般 0.6–1.4 秒，10 秒已有 7 倍余量；
        // 15 秒时全域名失败要等 75 秒才进 WebView 兜底，是“有时候很慢”的一半。
        request.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw MissAVError.http(-1) }
        if http.statusCode == 403 { throw MissAVError.challenge }
        guard 200..<300 ~= http.statusCode else { throw MissAVError.http(http.statusCode) }
        let html: String
        if let s = String(data: data, encoding: .utf8) { html = s }
        else { html = String(decoding: data, as: UTF8.self) }
        if Self.isChallengeHTML(html) { throw MissAVError.challenge }
        return html
    }

    /// 按域名顺序抓一个 path，成功就记住这个域名
    func fetchHTML(path: String) async throws -> String {
        let p = path.hasPrefix("/") ? path : "/" + path
        var lastError: Error = MissAVError.allDomainsFailed
        for attempt in 0..<Self.hosts.count {
            let host = Self.hosts[(hostIndex + attempt) % Self.hosts.count]
            do {
                let html = try await download(urlString: "https://\(host)\(p)")
                hostIndex = (hostIndex + attempt) % Self.hosts.count
                return html
            } catch {
                lastError = error
                // 挑战页是站方拦当前出口：missav.ai/.ws/.123 直连本来就全是
                // 403，换域名也大概率一样。两个域名都挑战就别再挨个试了，
                // 直接进 WebView 兜底；超时等非挑战错误仍按序试完。
                if let e = error as? MissAVError, e.isChallenge, attempt >= 1 {
                    throw MissAVError.challenge
                }
            }
        }
        throw lastError
    }

    /// WKWebView 兜底取 HTML：challenge 时 View 层调这个。
    /// 按域名顺序试：拿到内容页才返回；拿到的还是挑战页就换下一个域名；
    /// 全部域名都过不了挑战才抛 challenge（调用方显示“站方验证”，不是“数据为空”）；
    /// 全部域名都不是挑战页、但都没卡片，才抛 empty。
    /// 旧写法只试 hostIndex 那一个域名、且挑战页 HTML 原样返回当成功，
    /// 是首页空数据的另一半根因。
    func fetchHTMLViaWebView(path: String) async throws -> String {
        let p = path.hasPrefix("/") ? path : "/" + path
        var lastError: Error = MissAVError.challenge
        // WebView 一家最长 60 秒才超时：5 家按序试完最坏 5 分钟才报错，
        // 是“有时候很慢”的另一半。只试前 3 家（hostIndex 排在前面的
        // 就是上次成功的域名，missav.media/.fans 通常第一家就过）。
        for attempt in 0..<min(3, Self.hosts.count) {
            let host = Self.hosts[(hostIndex + attempt) % Self.hosts.count]
            guard let url = URL(string: "https://\(host)\(p)") else { continue }
            do {
                let html = try await WebViewHTMLFetcher.shared.fetchHTML(url: url)
                if Self.isContentHTML(html) {
                    hostIndex = (hostIndex + attempt) % Self.hosts.count
                    return html
                }
                lastError = Self.isChallengeHTML(html) ? MissAVError.challenge : MissAVError.empty
            } catch let e as MissAVError {
                // 挑战一直没跑完（timeout）：按验证未过算，换下一个域名再试
                if case .timeout = e {
                    lastError = MissAVError.challenge
                } else {
                    lastError = e
                }
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// 先 URLSession 直连；被 403 / 挑战页拦住时，自动用 WKWebView 兜底取 HTML
    ///（真浏览器能过验证，WKWebView 有望同样过）。WebView 也失败才往上抛错。
    private func fetchHTMLWithFallback(path: String) async throws -> String {
        do {
            return try await fetchHTML(path: path)
        } catch let e as MissAVError where e.isChallenge {
            return try await fetchHTMLViaWebView(path: path)
        }
    }

    // MARK: 4 个接口

    func home(language: String = "en") async throws -> HomeResponse {
        // 首选 Recombee：首页内容来自 Recombee 接口，原始 HTML 是空壳，
        // 解析 HTML 拿不到卡片。Recombee 失败才回退到旧的 HTML 解析。
        do {
            let fresh = try await homeViaRecombee(language: language)
            Self.saveCachedHome(fresh)
            return fresh
        } catch {
            // 回退：下面 HTML 路径失败时抛它自己的错
        }
        // 回退路径也走 /zh/ 页：卡片标题在中文页里就是繁体中文，
        // parseList/parseHome 提取后转简体；分区名仍按 canonical 映射成
        // 原来的英文节名，界面节名不动。
        let html = try await fetchHTMLWithFallback(path: "/zh")
        // 纵深防御：挑战页 HTML 绝不能进解析，否则又报“数据为空”
        if Self.isChallengeHTML(html) { throw MissAVError.challenge }
        let parsed = MissAVParse.parseHome(html: html)
        guard !parsed.isEmpty else { throw MissAVError.empty }
        Self.saveCachedHome(parsed)
        return parsed
    }

    // MARK: - 首页磁盘缓存（先显示旧的、后台再刷新）

    /// 首页上次成功的结果，30 分钟内有效：冷启动（Recombee 分区接口
    /// 首次曾要 12.9 秒）不再白屏等，HomeView 先拿它顶上、后台静默刷新。
    /// 只存卡片（标题/封面/时长），不存播放地址；过期或解析失败就当没有。
    private static let homeCacheMaxAge: TimeInterval = 30 * 60

    private struct CachedHome: Codable {
        var savedAt: Date
        var home: HomeResponse
    }

    private static var homeCacheURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return caches.appendingPathComponent("missav-home.json")
    }

    private static func saveCachedHome(_ home: HomeResponse) {
        guard !home.isEmpty else { return }
        guard let data = try? JSONEncoder().encode(CachedHome(savedAt: Date(), home: home)) else { return }
        try? data.write(to: homeCacheURL, options: .atomic)
    }

    static func loadCachedHome() -> HomeResponse? {
        guard let data = try? Data(contentsOf: homeCacheURL),
              let cached = try? JSONDecoder().decode(CachedHome.self, from: data),
              Date().timeIntervalSince(cached.savedAt) < homeCacheMaxAge,
              !cached.home.isEmpty else { return nil }
        return cached.home
    }

    func list(path: String, page: Int = 1) async throws -> ListResponse {
        var p = path.hasPrefix("/") ? path : "/" + path
        // 分类列表走 /zh/ 页：卡片标题在中文页里就是繁体中文，
        // parseCard 提取后转简体再显示；/en/ 前缀的 path（分类、类型、
        // 女优、首页“更多更新”）都按这个规则换，调用方不用改。
        if p.hasPrefix("/en/") {
            p = "/zh/" + p.dropFirst("/en/".count)
        } else if p == "/en" {
            p = "/zh"
        }
        if page > 1 {
            p += p.contains("?") ? "&page=\(page)" : "?page=\(page)"
        }
        let html = try await fetchHTMLWithFallback(path: p)
        if Self.isChallengeHTML(html) { throw MissAVError.challenge }
        let items = MissAVParse.parseList(html: html)
        guard !items.isEmpty else { throw MissAVError.empty }
        // 每页 12 条：满页或有下一页链接都算还有更多
        let hasMore = items.count >= 12
            || html.contains("?page=\(page + 1)")
            || html.contains("&page=\(page + 1)")
        return ListResponse(list: items, page: page, hasMore: hasMore)
    }

    /// probeChineseSubtitle=false 时跳过中字探测：详情页只抓一次原版就
    /// 返回，调用方（VideoDetailView）先渲染原版画面，中字版在后台再
    /// 探测、回来再悄悄换地址。探测本身要再花一次 GET（404 也要约 1.2 秒），
    /// 以前它串行挡在详情渲染前面，是点进详情页慢的主因之一。
    /// 默认 true：搜索直查等调用方仍要一次拿到完整详情。
    func detail(code: String, language: String = "en", probeChineseSubtitle: Bool = true) async throws -> VideoDetail {
        let normalized = MissAVParse.normalizeCode(code)
        guard !normalized.isEmpty else { throw MissAVError.badURL }
        // 中字版探测必须在原版详情之后跑：要拿原版 streamURL 和中字版的比对。
        // 只判 200 是错的——2026-12-02 服务器实测 FC2-PPV-5013872：中字版详情页
        // GET 回 200，但页面里 dvd_id 仍是原编号，解出的播放地址和原版完全一样，
        // 主列表三档全是 CLOSED-CAPTIONS=NONE、无字幕流。站方对无中字版的片也会
        // 回 200 壳子、给原版流（不存在的编号才回 404）。探测失败一律当没有，
        // 原版照常播，不卡详情加载。
        let isChineseVersion = normalized.hasSuffix("-chinese-subtitle")
        // 英文详情与中文标题并行抓：/zh/ 详情页 og:title 是繁体中文，
        // 只取标题；中文页抓不到（403/超时/没标题）就留英文标题，
        // 不挡详情渲染、不报错。两路并行，总耗时约等于最慢的一路。
        async let enHTML = fetchHTMLWithFallback(path: "/\(language)/\(normalized)")
        async let zhHTML = try? fetchHTML(path: "/zh/\(normalized)")
        let html = try await enHTML
        if Self.isChallengeHTML(html) { throw MissAVError.challenge }
        var parsed = MissAVParse.parseDetail(html: html, code: normalized)
        if let zh = await zhHTML, !Self.isChallengeHTML(zh) {
            let zhTitle = MissAVParse.metaContent(zh, property: "og:title").nonEmpty
                ?? MissAVParse.metaName(zh, name: "twitter:title").nonEmpty
            if let zhTitle, !MissAVAdFilter.isPromo(zhTitle) {
                parsed.title = MissAVText.simplifiedChinese(zhTitle)
            }
        }
        guard !parsed.title.isEmpty || !parsed.actress.isEmpty || !parsed.genres.isEmpty || parsed.streamFound
        else { throw MissAVError.empty }
        parsed.isChineseSubtitleVersion = isChineseVersion
        parsed.hasChineseSubtitle = isChineseVersion ? false : (probeChineseSubtitle
            ? await Self.hasChineseSubtitleVariant(
                code: normalized, language: language, originalStreamURL: parsed.streamURL)
            : false)
        return parsed
    }

    /// 中文字幕版探测：详情页 GET /en/<编号>-chinese-subtitle，200 还不够，
    /// 必须把页里提到的 streamURL（extractStreamURL）和原版的比对：
    /// 地址一样（或中字版提不到地址）就判为无；只有地址不同且能拿到才判为有。
    /// 站方没有字幕文件 / 字幕流（m3u8 里 CLOSED-CAPTIONS=NONE，详情页 0 个 <track>、
    /// 0 个 .vtt），中文字幕只存在于这个内嵌字幕的独立版本里，所以只能这样探测。
    /// 只做一次直接 GET，不走 WebView 兜底；403/超时/断网都当作没有（失败闭合）。
    static func hasChineseSubtitleVariant(code: String, language: String = "en", originalStreamURL: String? = nil) async -> Bool {
        guard !code.hasSuffix("-chinese-subtitle") else { return false }
        guard let url = URL(string: "https://\(hosts[0])/\(language)/\(code)-chinese-subtitle") else { return false }
        var request = URLRequest(url: url)
        request.setValue(iPhoneUA, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 10
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let html = String(data: data, encoding: .utf8),
              let variantURL = MissAVParse.extractStreamURL(html)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !variantURL.isEmpty
        else { return false }
        // 中字版给的还是原版流：站方回的 200 壳子，不是真的中字版。
        if let original = originalStreamURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !original.isEmpty, variantURL == original { return false }
        return true
    }

    func search(keyword: String) async throws -> SearchResponse {
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { throw MissAVError.searchFailed }
        // 1）先试 Recombee 搜索
        do {
            let list = try await searchViaRecombee(keyword: kw)
            if !list.isEmpty { return SearchResponse(keyword: kw, list: list) }
        } catch {
            // 失败就走编号直查；challenge 不会在这里出现（Recombee 不走站方页面）
        }
        // 2）编号直查：关键词去横杠小写后当 code 试详情，成功即返回单条
        var candidates: [String] = []
        let lowered = kw.lowercased()
        candidates.append(lowered)
        let compact = lowered.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
        if compact != lowered, !candidates.contains(compact) { candidates.append(compact) }
        if let dashed = MissAVParse.dashBeforeTrailingDigits(compact), !candidates.contains(dashed) {
            candidates.append(dashed)
        }
        for code in candidates {
            guard !code.isEmpty else { continue }
            do {
                let d = try await detail(code: code)
                return SearchResponse(keyword: kw, list: [d.card])
            } catch {
                // 挑战页直接往上抛，调用方走 WebView 兜底，不再换候选试
                if let e = error as? MissAVError, e.isChallenge { throw error }
                continue
            }
        }
        // 再失败抛错，不要编假结果
        throw MissAVError.searchFailed
    }

    // MARK: Recombee（首页 + 搜索，匿名 id + HMAC-SHA1 签名 POST）
    //
    // 站方前端就是这么拿首页的：window.recombeeClient =
    //   new ApiClient("missav-default", <公开前端 token>,
    //                 { baseUri: "client-rapi-missav.missav.media" })
    // 注意三点，缺一不可（2026-12-02 服务器 curl 实测）：
    //   1. 域名必须是自定义的 client-rapi-missav.missav.media，
    //      通用域名 client-rapi.recombee.com 回 404（数据库在 us-west 区）、
    //      client-rapi-us-west.recombee.com 回 403（Database is not allowed
    //      on this URL）；
    //   2. URL 要按 JS 客户端签名：/{db}{path}?frontend_timestamp={unix}
    //      再加 HMAC-SHA1(token, 该串) 的 frontend_sign；
    //   3. 首页先调 RecommendItemSegmentsToUser 拿 3 个分区（scenario
    //      mobile-home-segments），再按分区调 RecommendItemsToUser
    //      （mobile-home-recommended / mobile-home-segment-items）。
    // 实测：segments 200（3 个分区）、items 200（12 条，含 title_cn /
    // title_zh / title_en / duration / dm / has_chinese_subtitle /
    // is_uncensored_leak），
    // 封面按 https://d-surrit.mrstcdn.store/{编号}/cover-t.jpg 拼，
    // 详情链接按 dm ? /dm{dm}/en/{编号} : /en/{编号} 拼。
    // token 是站方前端公开带的（app.*.js 里明文），不是密钥。

    static let recombeeHost = "client-rapi-missav.missav.media"
    static let recombeeDatabase = "missav-default"
    static let recombeePublicToken = "Ikkg568nlM51RHvldlPvc2GzZPE9R4XGzaH9Qj4zK9npbbbTly1gj9K4mgRn0QlV"

    /// 站方用的匿名 id：Cookie 里的 user_uuid，一个随机 UUID，存下来复用，
    /// 和站方行为一致（365 天有效）；每次随机换 id 会丢掉个性化推荐。
    private static var recombeeUserId: String {
        let key = "missav.recombee.userId.v1"
        if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty { return saved }
        let id = UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    private static func hmacSHA1Hex(key: String, message: String) -> String {
        let symmetricKey = SymmetricKey(data: Data(key.utf8))
        let code = HMAC<Insecure.SHA1>.authenticationCode(for: Data(message.utf8), using: symmetricKey)
        return Data(code).map { String(format: "%02x", $0) }.joined()
    }

    /// Recombee 通用 POST：签名 URL + JSON body，返回顶层 JSON 字典。
    /// 非 200 按 HTTP 错误抛，调用方决定回退还是报错。
    /// 静态方法：首页并行拉多个节时任务组里直接调，不抓 actor 的 self。
    private static func recombeePOST(path: String, body: [String: Any], timeout: TimeInterval = 30) async throws -> [String: Any] {
        guard !Self.recombeePublicToken.isEmpty else { throw MissAVError.searchFailed }
        let ts = Int(Date().timeIntervalSince1970)
        let unsigned = "/\(Self.recombeeDatabase)\(path)?frontend_timestamp=\(ts)"
        let sig = Self.hmacSHA1Hex(key: Self.recombeePublicToken, message: unsigned)
        guard let url = URL(string: "https://\(Self.recombeeHost)\(unsigned)&frontend_sign=\(sig)") else {
            throw MissAVError.badURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://missav.media", forHTTPHeaderField: "Origin")
        request.setValue("https://missav.media/en", forHTTPHeaderField: "Referer")
        request.timeoutInterval = timeout
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
            throw MissAVError.http((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MissAVError.searchFailed
        }
        return json
    }

    /// RecommendItemsToUser 的 body：站方首页的 recommendItemsToUserSettings
    /// 原样照搬（returnProperties + includedProperties + logic 只在推荐节带）。
    private static func recommendItemsBody(scenario: String, count: Int, filter: String?, withLogic: Bool) -> [String: Any] {
        var body: [String: Any] = [
            "count": count,
            "scenario": scenario,
            "returnProperties": true,
            "includedProperties": [
                "title_cn", "title_zh", "title_en", "duration", "has_chinese_subtitle",
                "has_english_subtitle", "is_uncensored_leak", "dm",
            ],
            "cascadeCreate": true,
        ]
        if let filter { body["filter"] = filter }
        if withLogic {
            body["logic"] = [
                "name": "missav:personal",
                "settings": ["spotlightVideoIds": []],
            ]
        }
        return body
    }

    /// Recombee 一条 recomm 转卡片：id 是编号（含 -uncensored-leak 这类
    /// 变体后缀时 id 取基础编号，detailPath 用原始编号拼，站方就是这么拼的）；
    /// 标题是“编号大写 + title_en”（站方 generateFullItemTitle 同款）；
    /// 封面按 d-surrit CDN 拼 cover-t.jpg；时长是秒数，转 H:MM:SS。
    private static func cardFromRecomm(_ item: [String: Any]) -> VideoCard? {
        guard let rawId = item["id"] as? String else { return nil }
        let normalized = MissAVParse.normalizeCode(rawId)
        guard !normalized.isEmpty else { return nil }
        let (id, leak) = MissAVParse.baseCode(normalized)
        guard !id.isEmpty else { return nil }
        let values = item["values"] as? [String: Any]
        // 中文标题优先：title_cn 是站方给的简体中文，title_zh 是繁体；
        // 两个都过一遍系统繁简转换再显示（title_cn 里也还残留个别繁体字，
        // 如“穿著”，简体字本身转了也不变）；都没有才留英文标题，不编假标题。
        let titleText = (values?["title_cn"] as? String).flatMap { MissAVText.clean($0).nonEmpty }.map { MissAVText.simplifiedChinese($0) }
            ?? (values?["title_zh"] as? String).flatMap { MissAVText.clean($0).nonEmpty }.map { MissAVText.simplifiedChinese($0) }
            ?? (values?["title_en"] as? String).flatMap { MissAVText.clean($0).nonEmpty }
            ?? (values?["title"] as? String).flatMap { MissAVText.clean($0).nonEmpty }
            ?? ""
        guard !titleText.isEmpty, !MissAVAdFilter.isPromo(titleText) else { return nil }
        let title = "\(id.uppercased()) \(titleText)"
        var duration = ""
        if let sec = values?["duration"] as? Int, sec > 0 {
            duration = MissAVText.formatSeconds(sec)
        } else if let sec = values?["duration"] as? Double, sec > 0 {
            duration = MissAVText.formatSeconds(Int(sec))
        }
        let dm = values?["dm"] as? Int ?? 0
        let detailPath = dm > 0 ? "/dm\(dm)/en/\(normalized)" : "/en/\(normalized)"
        let uncensored = leak || (values?["is_uncensored_leak"] as? Bool ?? false)
        // 中字标记：Recombee 的 has_chinese_subtitle 字段，或编号本身就是中字版。
        let isChineseVersion = normalized.hasSuffix("-chinese-subtitle")
        let hasChineseSubtitle = isChineseVersion || (values?["has_chinese_subtitle"] as? Bool ?? false)
        return VideoCard(
            id: id, code: id.uppercased(), title: title,
            cover: "https://d-surrit.mrstcdn.store/\(normalized)/cover-t.jpg",
            duration: duration, uncensored: uncensored, detailPath: detailPath,
            hasChineseSubtitle: hasChineseSubtitle
        )
    }

    private static func cardsFromRecomms(_ json: [String: Any]) -> [VideoCard] {
        guard let recomms = json["recomms"] as? [[String: Any]] else { return [] }
        var out: [VideoCard] = []
        var seen = Set<String>()
        for item in recomms {
            guard let card = cardFromRecomm(item), !seen.contains(card.id) else { continue }
            seen.insert(card.id)
            out.append(card)
        }
        return out
    }

    /// 首页走 Recombee：先拿 3 个分区，再拿推荐节 + 每个分区的 12 条。
    /// 分区接口失败不直接抛（推荐节还能出）；最后一个节都没有才抛 empty。
    /// 推荐节 + 各分区并行拉：之前是串行，冷启动光分区就要 12.9 秒，
    /// 再串行拉 4 个节要 20–40 秒；并行后总耗时约等于最慢的一路。
    private func homeViaRecombee(language: String = "en") async throws -> HomeResponse {
        let userId = Self.recombeeUserId
        // 分区接口和推荐节并行跑：以前先等分区（暖 0.9 秒、冷启动曾 12.9 秒）
        // 再拉各节，总耗时是两者相加；现在总耗时约等于最慢的一路。
        // 分区失败仍只出推荐节，不直接报空。
        async let segmentsJson = try? Self.recombeePOST(
            path: "/recomms/users/\(userId)/item-segments/",
            body: ["count": 3, "scenario": "mobile-home-segments", "cascadeCreate": true],
            timeout: 30
        )
        async let recommendedCards = Self.fetchHomeSection(
            userId: userId, scenario: "mobile-home-recommended", filter: nil, withLogic: true, timeout: 30)
        var segmentIds: [String] = []
        if let recomms = (await segmentsJson)?["recomms"] as? [[String: Any]] {
            segmentIds = recomms.compactMap { $0["id"] as? String }.filter { !$0.isEmpty }
        }
        // 注意：async let 不能在 TaskGroup 的 addTask 闭包里捕获
        // （swiftc 报 "capturing 'async let' variables is not supported"，
        // #15 原写法编不过）。两个 async let 在声明时就已并行跑起来，
        // 这里先 await 推荐节（总耗时仍约等于最慢的一路），再进 TaskGroup
        // 拉各分区，推荐节进组时传的是已拿到的普通值，不再捕获 async let。
        let recCards = await recommendedCards
        let fetched: [Int: [VideoCard]] = await withTaskGroup(of: (Int, [VideoCard]).self, returning: [Int: [VideoCard]].self) { group in
            group.addTask {
                (-1, recCards)
            }
            for (idx, genre) in segmentIds.enumerated() {
                group.addTask {
                    (idx, await Self.fetchHomeSection(userId: userId, scenario: "mobile-home-segment-items", filter: "\"\(genre)\" in 'genres'", withLogic: false, timeout: 20))
                }
            }
            var out: [Int: [VideoCard]] = [:]
            for await (idx, cards) in group { out[idx] = cards }
            return out
        }
        var sections: [HomeSection] = []
        if let recCards = fetched[-1], !recCards.isEmpty {
            sections.append(HomeSection(title: "Recommended for you", items: recCards))
        }
        for (idx, genre) in segmentIds.enumerated() {
            if let cards = fetched[idx], !cards.isEmpty {
                sections.append(HomeSection(title: genre, items: cards))
            }
        }
        guard !sections.isEmpty else { throw MissAVError.empty }
        return HomeResponse(sections: sections)
    }

    /// 首页一节：失败返回空数组，由调用方跳过，不抛错。
    private static func fetchHomeSection(userId: String, scenario: String, filter: String?, withLogic: Bool, timeout: TimeInterval) async -> [VideoCard] {
        guard let json = try? await Self.recombeePOST(
            path: "/recomms/users/\(userId)/items/",
            body: Self.recommendItemsBody(scenario: scenario, count: 12, filter: filter, withLogic: withLogic),
            timeout: timeout
        ) else { return [] }
        return Self.cardsFromRecomms(json)
    }

    /// Recombee 返回的 id 列表转卡片。标题 / 封面只取 returnProperties 里
    /// 有的值，取不到就用编号大写当标题、封面留空，不编造。
    private func searchViaRecombee(keyword: String, count: Int = 24) async throws -> [VideoCard] {
        let json = try await Self.recombeePOST(
            path: "/search/users/\(Self.recombeeUserId)/items/",
            body: [
                "searchQuery": keyword,
                "count": count,
                "cascadeCreate": true,
                "returnProperties": true,
                // 搜索默认会回全部字段，这里显式点名中文标题字段，
                // 和首页走同一套 cardFromRecomm 标题优先级。
                "includedProperties": [
                    "title_cn", "title_zh", "title_en", "duration",
                    "has_chinese_subtitle", "has_english_subtitle",
                    "is_uncensored_leak", "dm",
                ],
            ],
            timeout: 20
        )
        return Self.cardsFromRecomms(json)
    }
}