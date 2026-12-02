import Foundation

// MARK: - 视频卡片（列表 / 首页共用）
//
// id = 编号小写，如 dldss-576；code = 大写编号，如 DLDSS-576。
// detailPath 是页面 href 原样（如 /en/dldss-576，含 /dm265/ 可变前缀时也原样保留），
// 解析时绝不自己拼前缀。

struct VideoCard: Identifiable, Codable, Hashable {
    var id: String
    var code: String
    var title: String
    var cover: String
    var duration: String
    var uncensored: Bool
    var detailPath: String
    /// 有中文字幕：本身就是中字版（编号带 -chinese-subtitle），
    /// 或 Recombee 的 has_chinese_subtitle 为 true（另有中字版可切）。
    var hasChineseSubtitle: Bool

    init(
        id: String,
        code: String = "",
        title: String = "",
        cover: String = "",
        duration: String = "",
        uncensored: Bool = false,
        detailPath: String = "",
        hasChineseSubtitle: Bool = false
    ) {
        self.id = id
        self.code = code.isEmpty ? id.uppercased() : code
        self.title = title
        self.cover = cover
        self.duration = duration
        self.uncensored = uncensored
        self.detailPath = detailPath.isEmpty ? "/en/\(id)" : detailPath
        self.hasChineseSubtitle = hasChineseSubtitle
    }

    enum CodingKeys: String, CodingKey {
        case id, code, title, cover, duration, uncensored, detailPath, hasChineseSubtitle
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? id.uppercased()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        cover = try c.decodeIfPresent(String.self, forKey: .cover) ?? ""
        duration = try c.decodeIfPresent(String.self, forKey: .duration) ?? ""
        uncensored = try c.decodeIfPresent(Bool.self, forKey: .uncensored) ?? false
        detailPath = try c.decodeIfPresent(String.self, forKey: .detailPath) ?? "/en/\(id)"
        hasChineseSubtitle = try c.decodeIfPresent(Bool.self, forKey: .hasChineseSubtitle) ?? false
    }
}

// MARK: - 视频详情（card 字段 + 详情字段）
//
// 详情页文本里没有时长（只在列表卡片上），duration 能从 og:video:duration /
// 播放器时间取到就填，取不到留空，不编造。
// streamURL 为 nil 且 streamFound 为 false 表示没拿到播放地址，调用方按无播放处理，
// 不要用假地址占位。

struct VideoDetail: Identifiable, Codable, Hashable {
    var id: String
    var code: String
    var title: String
    var cover: String
    var duration: String
    var uncensored: Bool
    var detailPath: String
    var releaseDate: String
    var actress: [String]
    var genres: [String]
    var series: String
    var maker: String
    var director: String
    var label: String
    var streamURL: String?
    var streamFound: Bool
    /// 存在可切换的中文字幕版（编号 + "-chinese-subtitle" 的独立条目，
    /// 站方内嵌中文字幕的另外一个版本，不是字幕文件）。
    var hasChineseSubtitle: Bool
    /// 当前详情本身就是中文字幕版（编号带 -chinese-subtitle 后缀）。
    var isChineseSubtitleVersion: Bool

    var card: VideoCard {
        VideoCard(
            id: id, code: code, title: title, cover: cover,
            duration: duration, uncensored: uncensored, detailPath: detailPath,
            hasChineseSubtitle: hasChineseSubtitle || isChineseSubtitleVersion
        )
    }

    init(
        id: String,
        code: String = "",
        title: String = "",
        cover: String = "",
        duration: String = "",
        uncensored: Bool = false,
        detailPath: String = "",
        releaseDate: String = "",
        actress: [String] = [],
        genres: [String] = [],
        series: String = "",
        maker: String = "",
        director: String = "",
        label: String = "",
        streamURL: String? = nil,
        streamFound: Bool = false,
        hasChineseSubtitle: Bool = false,
        isChineseSubtitleVersion: Bool = false
    ) {
        self.id = id
        self.code = code.isEmpty ? id.uppercased() : code
        self.title = title
        self.cover = cover
        self.duration = duration
        self.uncensored = uncensored
        self.detailPath = detailPath.isEmpty ? "/en/\(id)" : detailPath
        self.releaseDate = releaseDate
        self.actress = actress
        self.genres = genres
        self.series = series
        self.maker = maker
        self.director = director
        self.label = label
        self.streamURL = streamURL
        self.streamFound = streamFound
        self.hasChineseSubtitle = hasChineseSubtitle
        self.isChineseSubtitleVersion = isChineseSubtitleVersion
    }

    init(
        card: VideoCard,
        releaseDate: String = "",
        actress: [String] = [],
        genres: [String] = [],
        series: String = "",
        maker: String = "",
        director: String = "",
        label: String = "",
        streamURL: String? = nil,
        streamFound: Bool = false
    ) {
        self.init(
            id: card.id, code: card.code, title: card.title, cover: card.cover,
            duration: card.duration, uncensored: card.uncensored, detailPath: card.detailPath,
            releaseDate: releaseDate, actress: actress, genres: genres,
            series: series, maker: maker, director: director, label: label,
            streamURL: streamURL, streamFound: streamFound,
            hasChineseSubtitle: card.hasChineseSubtitle,
            isChineseSubtitleVersion: card.id.hasSuffix("-chinese-subtitle")
        )
    }

    enum CodingKeys: String, CodingKey {
        case id, code, title, cover, duration, uncensored, detailPath,
             releaseDate, actress, genres, series, maker, director, label,
             streamURL, streamFound, hasChineseSubtitle, isChineseSubtitleVersion
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? id.uppercased()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        cover = try c.decodeIfPresent(String.self, forKey: .cover) ?? ""
        duration = try c.decodeIfPresent(String.self, forKey: .duration) ?? ""
        uncensored = try c.decodeIfPresent(Bool.self, forKey: .uncensored) ?? false
        detailPath = try c.decodeIfPresent(String.self, forKey: .detailPath) ?? "/en/\(id)"
        releaseDate = try c.decodeIfPresent(String.self, forKey: .releaseDate) ?? ""
        actress = try c.decodeIfPresent([String].self, forKey: .actress) ?? []
        genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        series = try c.decodeIfPresent(String.self, forKey: .series) ?? ""
        maker = try c.decodeIfPresent(String.self, forKey: .maker) ?? ""
        director = try c.decodeIfPresent(String.self, forKey: .director) ?? ""
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        streamURL = try c.decodeIfPresent(String.self, forKey: .streamURL)
        streamFound = try c.decodeIfPresent(Bool.self, forKey: .streamFound) ?? (streamURL != nil)
        hasChineseSubtitle = try c.decodeIfPresent(Bool.self, forKey: .hasChineseSubtitle) ?? false
        isChineseSubtitleVersion = try c.decodeIfPresent(Bool.self, forKey: .isChineseSubtitleVersion) ?? false
    }
}

// MARK: - 首页

struct HomeSection: Identifiable, Codable, Hashable {
    var title: String
    var items: [VideoCard]

    var id: String { title }

    init(title: String, items: [VideoCard] = []) {
        self.title = title
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case title, items
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        items = try c.decodeIfPresent([VideoCard].self, forKey: .items) ?? []
    }
}

struct HomeResponse: Codable, Hashable {
    var sections: [HomeSection]

    /// 全部节都空等于没拿到数据，绝不能当内容显示或存进缓存
    var isEmpty: Bool { sections.allSatisfy { $0.items.isEmpty } }

    init(sections: [HomeSection] = []) {
        self.sections = sections
    }

    enum CodingKeys: String, CodingKey {
        case sections
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sections = try c.decodeIfPresent([HomeSection].self, forKey: .sections) ?? []
    }
}

// MARK: - 列表 / 搜索

struct ListResponse: Identifiable, Codable, Hashable {
    var list: [VideoCard]
    var page: Int
    var hasMore: Bool

    var id: String { "list-\(page)" }

    init(list: [VideoCard] = [], page: Int = 1, hasMore: Bool = false) {
        self.list = list
        self.page = page
        self.hasMore = hasMore
    }

    enum CodingKeys: String, CodingKey {
        case list, page, hasMore
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        list = try c.decodeIfPresent([VideoCard].self, forKey: .list) ?? []
        page = try c.decodeIfPresent(Int.self, forKey: .page) ?? 1
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
    }
}

struct SearchResponse: Identifiable, Codable, Hashable {
    var keyword: String
    var list: [VideoCard]

    var id: String { "search-\(keyword)" }

    init(keyword: String = "", list: [VideoCard] = []) {
        self.keyword = keyword
        self.list = list
    }

    enum CodingKeys: String, CodingKey {
        case keyword, list
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyword = try c.decodeIfPresent(String.self, forKey: .keyword) ?? ""
        list = try c.decodeIfPresent([VideoCard].self, forKey: .list) ?? []
    }
}
