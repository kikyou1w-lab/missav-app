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

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var favorites: [VideoCard] = []
    @Published private(set) var history: [HistoryEntry] = []
    @Published private(set) var progress: [String: Double] = [:] // code -> 秒

    private let favoritesKey = "missav.favorites.v1"
    private let historyKey = "missav.history.v1"
    private let progressKey = "missav.progress.v1"

    init() {
        favorites = load(key: favoritesKey) ?? []
        history = load(key: historyKey) ?? []
        progress = load(key: progressKey) ?? [:]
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
        save(favorites, key: favoritesKey)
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
