import Foundation
import Security

// MARK: - 备份：收藏/收藏夹/关注/历史/进度/搜索历史导出 JSON，
// 可存文件、也可 WebDAV（坚果云等）上传下载。备份不含密码，
// WebDAV 密码只存系统钥匙串，不进备份文件。

struct BackupData: Codable {
    var favorites: [VideoCard] = []
    var folders: [FavoriteFolder] = []
    var folderMap: [String: String] = [:]
    var follows: [String] = []
    var history: [HistoryEntry] = []
    var progress: [String: Double] = [:]
    var searchHistory: [String] = []
    var exportedAt: Date = Date()
}

@MainActor
enum BackupService {
    static func snapshot(from store: LibraryStore) -> BackupData {
        BackupData(
            favorites: store.favorites,
            folders: store.folders,
            folderMap: store.folderMap,
            follows: store.follows,
            history: store.history,
            progress: store.progress,
            searchHistory: store.searchHistory,
            exportedAt: Date()
        )
    }

    static func encode(_ data: BackupData) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(data)
    }

    static func decode(_ data: Data) throws -> BackupData {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BackupData.self, from: data)
    }

    /// 写到临时文件给分享面板用。
    static func exportFile(from store: LibraryStore) throws -> URL {
        let data = try encode(snapshot(from: store))
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        let name = "MissAV-backup-\(formatter.string(from: Date())).json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }
}

// MARK: - WebDAV

enum WebDAVError: LocalizedError {
    case badURL
    case http(Int)
    var errorDescription: String? {
        switch self {
        case .badURL: return "WebDAV 地址不对，要以 http:// 或 https:// 开头"
        case .http(let code): return "服务器返回 HTTP \(code)，检查地址、账号和应用密码"
        }
    }
}

enum WebDAVService {
    /// 备份文件固定名，放在填的地址目录下。
    static func fileURL(base: String) -> URL? {
        var trimmed = base.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") else { return nil }
        if !trimmed.hasSuffix("/") { trimmed += "/" }
        return URL(string: trimmed + "MissAV-backup.json")
    }

    private static func request(
        base: String, user: String, password: String, method: String
    ) throws -> URLRequest {
        guard let url = fileURL(base: base) else { throw WebDAVError.badURL }
        var req = URLRequest(url: url)
        req.httpMethod = method
        let auth = Data("\(user):\(password)".utf8).base64EncodedString()
        req.setValue("Basic \(auth)", forHTTPHeaderField: "Authorization")
        return req
    }

    static func upload(base: String, user: String, password: String, data: Data) async throws {
        var req = try request(base: base, user: user, password: password, method: "PUT")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await URLSession.shared.upload(for: req, from: data)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else { throw WebDAVError.http(code) }
    }

    static func download(base: String, user: String, password: String) async throws -> Data {
        let req = try request(base: base, user: user, password: password, method: "GET")
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw WebDAVError.http(code) }
        return data
    }
}

// MARK: - 钥匙串（只存 WebDAV 密码）

enum KeychainStore {
    private static let service = "com.kikyou1w.missav.webdav"

    static func save(password: String, account: String) {
        delete(account: account)
        guard let data = password.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func load(account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8)
        else { return "" }
        return text
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
