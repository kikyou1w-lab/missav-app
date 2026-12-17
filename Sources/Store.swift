import Foundation

/// 一条观看历史：只留每个视频最新一条。
struct HistoryEntry: Identifiable, Codable, Hashable {
    var code: String
    var title: String
    var cover: String
    var position: Double // 秒
    var duration: Double // 秒
    var date: Date

    var id: String { code }
}

struct FavoriteFolder: Identifiable, Codable, Hashable {
    var id: String
    var name: String
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var favorites: [VideoCard] = []
    @Published private(set) var history: [HistoryEntry] = []
    @Published private(set) var progress: [String: Double] = [:] // code -> 秒
    @Published private(set) var folders: [FavoriteFolder] = []
    @Published private(set) var folderMap: [String: String] = [:] // code -> folderId
    @Published private(set) var follows: [String] = [] // 关注的演员名
    @Published private(set) var searchHistory: [String] = []

    private let favoritesKey = "missav.favorites.v1"
    private let historyKey = "missav.history.v1"
    private let progressKey = "missav.progress.v1"
    private let foldersKey = "missav.folders.v1"
    private let folderMapKey = "missav.folderMap.v1"
    private let followsKey = "missav.follows.v1"
    private let searchHistoryKey = "missav.searchHistory.v1"

    init() {
        favorites = load(key: favoritesKey) ?? []
        history = load(key: historyKey) ?? []
        progress = load(key: progressKey) ?? [:]
        folders = load(key: foldersKey) ?? []
        folderMap = load(key: folderMapKey) ?? [:]
        follows = load(key: followsKey) ?? []
        searchHistory = load(key: searchHistoryKey) ?? []
    }

    private func load<T: Decodable>(key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    // MARK: - 收藏

    func isFavorite(code: String) -> Bool {
        favorites.contains { $0.code == code }
    }

    func toggleFavorite(_ card: VideoCard) {
        if let i = favorites.firstIndex(where: { $0.code == card.code }) {
            favorites.remove(at: i)
        } else {
            favorites.insert(card, at: 0)
        }
        save(favorites, key: favoritesKey)
    }

    func removeFavorite(code: String) {
        favorites.removeAll { $0.code == code }
        folderMap.removeValue(forKey: code)
        save(favorites, key: favoritesKey)
        save(folderMap, key: folderMapKey)
    }

    // MARK: - 收藏夹

    @discardableResult
    func createFolder(name: String) -> FavoriteFolder? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !folders.contains(where: { $0.name == trimmed }) else { return nil }
        let folder = FavoriteFolder(id: UUID().uuidString, name: trimmed)
        folders.append(folder)
        save(folders, key: foldersKey)
        return folder
    }

    func renameFolder(id: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let i = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[i].name = trimmed
        save(folders, key: foldersKey)
    }

    /// 删收藏夹只删夹，里面的收藏回到默认（不丢）。
    func deleteFolder(id: String) {
        folders.removeAll { $0.id == id }
        folderMap = folderMap.filter { $0.value != id }
        save(folders, key: foldersKey)
        save(folderMap, key: folderMapKey)
    }

    func moveFavorite(code: String, toFolder folderId: String?) {
        if let folderId {
            folderMap[code] = folderId
        } else {
            folderMap.removeValue(forKey: code)
        }
        save(folderMap, key: folderMapKey)
    }

    func addFavorite(_ card: VideoCard, toFolder folderId: String?) {
        if !isFavorite(code: card.code) {
            favorites.insert(card, at: 0)
            save(favorites, key: favoritesKey)
        }
        moveFavorite(code: card.code, toFolder: folderId)
    }

    /// 详情页显示用：已收藏时返回所在收藏夹名，默认夹返回「默认收藏夹」，未收藏返回 nil。
    func favoriteFolderName(code: String) -> String? {
        guard isFavorite(code: code) else { return nil }
        guard let folderId = folderMap[code] else { return "默认收藏夹" }
        return folders.first { $0.id == folderId }?.name ?? "默认收藏夹"
    }

    func favorites(inFolder folderId: String?) -> [VideoCard] {
        guard let folderId else { return favorites }
        return favorites.filter { folderMap[$0.code] == folderId }
    }

    // MARK: - 关注演员

    func isFollowing(_ name: String) -> Bool { follows.contains(name) }

    func toggleFollow(_ name: String) {
        if let i = follows.firstIndex(of: name) {
            follows.remove(at: i)
        } else {
            follows.insert(name, at: 0)
        }
        save(follows, key: followsKey)
    }

    // MARK: - 搜索历史

    func recordSearch(_ keyword: String) {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty else { return }
        searchHistory.removeAll { $0 == kw }
        searchHistory.insert(kw, at: 0)
        if searchHistory.count > 30 { searchHistory = Array(searchHistory.prefix(30)) }
        save(searchHistory, key: searchHistoryKey)
    }

    func clearSearchHistory() {
        searchHistory = []
        save(searchHistory, key: searchHistoryKey)
    }

    // MARK: - 备份导入（合并，不覆盖已有）

    func importBackup(_ data: BackupData) {
        for card in data.favorites where !isFavorite(code: card.code) {
            favorites.append(card)
        }
        for folder in data.folders where !folders.contains(where: { $0.id == folder.id || $0.name == folder.name }) {
            folders.append(folder)
        }
        for (code, folderId) in data.folderMap where folderMap[code] == nil {
            folderMap[code] = folderId
        }
        for name in data.follows where !follows.contains(name) {
            follows.append(name)
        }
        for entry in data.history where !history.contains(where: { $0.code == entry.code }) {
            history.append(entry)
        }
        history.sort { $0.date > $1.date }
        for (code, pos) in data.progress where progress[code] == nil {
            progress[code] = pos
        }
        for kw in data.searchHistory where !searchHistory.contains(kw) {
            searchHistory.append(kw)
        }
        save(favorites, key: favoritesKey)
        save(folders, key: foldersKey)
        save(folderMap, key: folderMapKey)
        save(follows, key: followsKey)
        save(history, key: historyKey)
        save(progress, key: progressKey)
        save(searchHistory, key: searchHistoryKey)
    }

    // MARK: - 历史与进度

    func recordHistory(card: VideoCard, position: Double, duration: Double) {
        let entry = HistoryEntry(
            code: card.code, title: card.title, cover: card.cover,
            position: position, duration: duration, date: Date()
        )
        history.removeAll { $0.code == card.code }
        history.insert(entry, at: 0)
        if history.count > 100 { history = Array(history.prefix(100)) }
        save(history, key: historyKey)
    }

    func saveProgress(code: String, position: Double) {
        progress[code] = position
        save(progress, key: progressKey)
        if let i = history.firstIndex(where: { $0.code == code }) {
            history[i].position = position
            history[i].date = Date()
            save(history, key: historyKey)
        }
    }

    /// 续播位置：距开头不足 3 秒或距片尾不足 5 秒从头播，其余从上次位置继续。
    func resumePosition(code: String, duration: Double) -> Double {
        guard let saved = progress[code] else { return 0 }
        if saved < 3 { return 0 }
        if duration > 0 && duration - saved < 5 { return 0 }
        return saved
    }

    func removeHistory(code: String) {
        history.removeAll { $0.code == code }
        save(history, key: historyKey)
    }

    func clearHistory() {
        history = []
        save(history, key: historyKey)
    }
}
