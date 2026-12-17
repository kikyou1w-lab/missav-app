import SwiftUI
import CryptoKit
import LocalAuthentication
import UniformTypeIdentifiers

// MARK: - 设置：隐私、字幕、外部播放器、缓存、备份/WebDAV

func passcodeHash(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

struct SettingsView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @AppStorage("missav.privacy.blur") private var privacyBlur = false
    @AppStorage("missav.privacy.passcodeHash") private var storedHash = ""
    @AppStorage("missav.privacy.faceID") private var faceIDUnlock = false
    @AppStorage("missav.subtitle.offset") private var subOffset: Double = 0
    @AppStorage("missav.subtitle.fontSize") private var subFontSize: Double = 17
    @AppStorage("missav.subtitle.bottom") private var subBottom: Double = 56
    @AppStorage("missav.subtitle.opacity") private var subOpacity: Double = 0.85
    @AppStorage("missav.player.loop") private var loopPlay = false
    @AppStorage("missav.player.showStartup") private var showStartup = false
    @AppStorage("missav.externalPlayer.template") private var externalTemplate = ""
    @AppStorage("missav.webdav.base") private var webdavBase = "https://dav.jianguoyun.com/dav/"
    @AppStorage("missav.webdav.user") private var webdavUser = ""

    @State private var newPasscode = ""
    @State private var webdavPassword = ""
    @State private var exportURL: URL?
    @State private var showImporter = false
    @State private var message: String?
    @State private var busy = false
    @State private var cacheSizeText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("隐私") {
                    Toggle("后台卡片模糊", isOn: $privacyBlur)
                    if storedHash.isEmpty {
                        HStack {
                            SecureField("设置口令（至少4位）", text: $newPasscode)
                            Button("启用口令锁") {
                                guard newPasscode.count >= 4 else {
                                    message = "口令至少 4 位"
                                    return
                                }
                                storedHash = passcodeHash(newPasscode)
                                newPasscode = ""
                                message = "口令锁已启用，下次打开 App 要输口令"
                            }
                        }
                    } else {
                        Toggle("Face ID 解锁", isOn: $faceIDUnlock)
                        Text("开启后打开 App 先用 Face ID，失败再输口令。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Button("关闭口令锁", role: .destructive) {
                            storedHash = ""
                            faceIDUnlock = false
                            message = "口令锁已关闭"
                        }
                    }
                }

                Section("播放") {
                    Toggle("循环播放", isOn: $loopPlay)
                    Toggle("显示起播耗时", isOn: $showStartup)
                    TextField("自定义外部播放器（{url} 占位）", text: $externalTemplate)
                        .autocorrectionDisabled()
                }

                Section("外挂字幕") {
                    Stepper("延迟 \(String(format: "%.1f", subOffset)) 秒", value: $subOffset, in: -10...10, step: 0.5)
                    Stepper("字号 \(Int(subFontSize))", value: $subFontSize, in: 12...32, step: 1)
                    Stepper("底部位置 \(Int(subBottom))", value: $subBottom, in: 20...220, step: 4)
                    HStack {
                        Text("不透明度")
                        Slider(value: $subOpacity, in: 0.3...1)
                    }
                    Text("在详情页点「导入字幕」选 .srt/.vtt/.ass 文件，正在播放也会即时生效。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section("缓存") {
                    HStack {
                        Text("图片/首页/网络缓存")
                        Spacer()
                        Text(cacheSizeText).foregroundColor(.secondary)
                    }
                    Button("清理全部缓存", role: .destructive) { clearCache() }
                    Text("不会清收藏、关注、历史、下载和字幕。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section("备份与恢复") {
                    Button("导出备份文件") {
                        do {
                            exportURL = try BackupService.exportFile(from: store)
                        } catch {
                            message = "导出失败：\(error.localizedDescription)"
                        }
                    }
                    if let exportURL {
                        ShareLink(item: exportURL) {
                            Label("分享/保存备份文件", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button("从文件导入备份") { showImporter = true }
                    Text("备份含收藏、收藏夹、关注、历史、进度、搜索历史；不含账号密码和下载文件。导入是合并，已有的不会被覆盖。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section("WebDAV 云备份（坚果云等）") {
                    TextField("服务器地址", text: $webdavBase)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("账号（邮箱）", text: $webdavUser)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                    SecureField("应用密码（不是登录密码）", text: $webdavPassword)
                    HStack {
                        Button("立即备份到云端") { Task { await webdavUpload() } }
                            .disabled(busy)
                        Spacer()
                        Button("从云端恢复") { Task { await webdavDownload() } }
                            .disabled(busy)
                    }
                    Text("坚果云在网页「账户信息 → 安全选项 → 第三方应用管理」生成应用密码。密码只存这台手机钥匙串，不进备份文件。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                webdavPassword = KeychainStore.load(account: "webdav")
                refreshCacheSize()
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.json, .item]
            ) { result in
                switch result {
                case .success(let url):
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try Data(contentsOf: url)
                        store.importBackup(try BackupService.decode(data))
                        message = "备份已导入（合并完成）"
                    } catch {
                        message = "导入失败：这不是能用的 MissAV 备份文件"
                    }
                case .failure:
                    message = "没选到文件"
                }
            }
            .alert("提示", isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) {
                Button("好") { message = nil }
            } message: {
                Text(message ?? "")
            }
        }
    }

    // MARK: - 缓存

    private func cacheDirs() -> [URL] {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return [
            caches.appendingPathComponent("missav-images", isDirectory: true),
            caches.appendingPathComponent("missav-home.json"),
        ]
    }

    private func dirSize(_ url: URL) -> Int64 {
        var total: Int64 = 0
        if let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey]
        ) {
            for case let file as URL in enumerator {
                total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        } else if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            total = Int64(size)
        }
        return total
    }

    private func refreshCacheSize() {
        let bytes = cacheDirs().reduce(Int64(0)) { $0 + dirSize($1) }
            + Int64(URLCache.shared.currentDiskUsage)
        cacheSizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func clearCache() {
        for url in cacheDirs() {
            try? FileManager.default.removeItem(at: url)
        }
        URLCache.shared.removeAllCachedResponses()
        refreshCacheSize()
        message = "缓存已清理"
    }

    // MARK: - WebDAV

    private func webdavUpload() async {
        busy = true
        defer { busy = false }
        KeychainStore.save(password: webdavPassword, account: "webdav")
        do {
            let data = try BackupService.encode(BackupService.snapshot(from: store))
            try await WebDAVService.upload(
                base: webdavBase, user: webdavUser, password: webdavPassword, data: data
            )
            message = "已备份到云端"
        } catch {
            message = "备份失败：\(error.localizedDescription)"
        }
    }

    private func webdavDownload() async {
        busy = true
        defer { busy = false }
        KeychainStore.save(password: webdavPassword, account: "webdav")
        do {
            let data = try await WebDAVService.download(
                base: webdavBase, user: webdavUser, password: webdavPassword
            )
            store.importBackup(try BackupService.decode(data))
            message = "已从云端恢复（合并完成）"
        } catch {
            message = "恢复失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 隐私遮罩：后台模糊 + 口令锁

struct PrivacyShield: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("missav.privacy.blur") private var privacyBlur = false
    @AppStorage("missav.privacy.passcodeHash") private var storedHash = ""
    @AppStorage("missav.privacy.faceID") private var faceIDUnlock = false
    @State private var locked = false
    @State private var input = ""
    @State private var wrong = false
    @State private var faceIDTrying = false

    func body(content: Content) -> some View {
        ZStack {
            content
                .blur(radius: (privacyBlur && scenePhase != .active) || locked ? 24 : 0)
            if locked {
                VStack(spacing: 16) {
                    Image(systemName: "lock.fill").font(.largeTitle)
                    Text("输入口令解锁").font(.headline)
                    SecureField("口令", text: $input)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 240)
                        .onSubmit { unlock() }
                    if wrong {
                        Text("口令不对").font(.caption).foregroundColor(.red)
                    }
                    Button("解锁") { unlock() }
                        .buttonStyle(.borderedProminent)
                    if faceIDUnlock {
                        Button {
                            tryFaceID()
                        } label: {
                            Label("Face ID 解锁", systemImage: "faceid")
                        }
                        .disabled(faceIDTrying)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.ultraThinMaterial)
            }
        }
        .onAppear {
            if !storedHash.isEmpty {
                locked = true
                if faceIDUnlock { tryFaceID() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, !storedHash.isEmpty {
                locked = true
                input = ""
            }
            if phase == .active, locked, faceIDUnlock {
                tryFaceID()
            }
        }
    }

    private func tryFaceID() {
        guard locked, faceIDUnlock, !faceIDTrying else { return }
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError) else {
            return // 没录 Face ID / 不可用：留口令输入，不报错打扰
        }
        faceIDTrying = true
        context.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            localizedReason: "解锁 MissAV"
        ) { success, _ in
            Task { @MainActor in
                faceIDTrying = false
                if success {
                    locked = false
                    wrong = false
                    input = ""
                }
            }
        }
    }

    private func unlock() {
        if passcodeHash(input) == storedHash {
            locked = false
            wrong = false
            input = ""
        } else {
            wrong = true
        }
    }
}
