import SwiftUI

struct HistoryTarget: Hashable {
    var code: String
    var autoplay: Bool
}

struct LibraryView: View {
    @EnvironmentObject private var store: LibraryStore
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var segment = 0 // 0 收藏，1 历史，2 关注，3 下载
    @State private var showClearConfirm = false
    @State private var selectedHistory: HistoryTarget?
    @State private var selectedFolderId: String? // nil = 全部
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var renameFolder: FavoriteFolder?
    @State private var renameText = ""
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("内容", selection: $segment) {
                    Text("收藏").tag(0)
                    Text("历史").tag(1)
                    Text("关注").tag(2)
                    Text("下载").tag(3)
                }
                .pickerStyle(.segmented)
                .padding()
                switch segment {
                case 1: historyView
                case 2: followsView
                case 3: downloadsView
                default: favoritesView
                }
            }
            .navigationTitle("我的")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .environmentObject(store)
            }
            .navigationDestination(for: VideoCard.self) { card in
                VideoDetailView(card: card)
            }
            .navigationDestination(item: $selectedHistory) { target in
                VideoDetailView(code: target.code, autoplay: target.autoplay)
            }
            .navigationDestination(for: ActressTarget.self) { target in
                ActressVideosView(name: target.name)
            }
            .alert("确定清空全部观看历史？", isPresented: $showClearConfirm) {
                Button("清空", role: .destructive) { store.clearHistory() }
                Button("取消", role: .cancel) {}
            }
            .alert("新建收藏夹", isPresented: $showNewFolder) {
                TextField("收藏夹名字", text: $newFolderName)
                Button("新建") {
                    if let folder = store.createFolder(name: newFolderName) {
                        selectedFolderId = folder.id
                    }
                    newFolderName = ""
                }
                Button("取消", role: .cancel) { newFolderName = "" }
            }
            .alert("重命名收藏夹", isPresented: Binding(
                get: { renameFolder != nil },
                set: { if !$0 { renameFolder = nil } }
            )) {
                TextField("新名字", text: $renameText)
                Button("保存") {
                    if let folder = renameFolder {
                        store.renameFolder(id: folder.id, name: renameText)
                    }
                    renameFolder = nil
                }
                Button("取消", role: .cancel) { renameFolder = nil }
            }
        }
    }

    // MARK: - 收藏（含收藏夹）

    private var favoritesView: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    folderChip(name: "全部", id: nil)
                    ForEach(store.folders) { folder in
                        folderChip(name: folder.name, id: folder.id)
                            .contextMenu {
                                Button("重命名") {
                                    renameText = folder.name
                                    renameFolder = folder
                                }
                                Button("删除收藏夹", role: .destructive) {
                                    store.deleteFolder(id: folder.id)
                                    if selectedFolderId == folder.id { selectedFolderId = nil }
                                }
                            }
                    }
                    Button {
                        showNewFolder = true
                    } label: {
                        Label("新建", systemImage: "plus")
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .glassCard(cornerRadius: 14)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
            let items = store.favorites(inFolder: selectedFolderId)
            if items.isEmpty {
                EmptyState(
                    icon: "heart",
                    message: selectedFolderId == nil
                        ? "还没有收藏，看到喜欢的视频点收藏"
                        : "这个收藏夹里还没有收藏，长按收藏可移动进来"
                )
            } else {
                ScrollView {
                    VideoGrid(items: items)
                        .padding()
                }
            }
        }
    }

    private func folderChip(name: String, id: String?) -> some View {
        Button {
            selectedFolderId = id
        } label: {
            Text(name)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    selectedFolderId == id
                        ? Color.accentColor.opacity(0.25)
                        : Color.secondary.opacity(0.12)
                )
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 历史

    private var historyView: some View {
        Group {
            if store.history.isEmpty {
                EmptyState(icon: "clock", message: "还没有观看记录")
            } else {
                List {
                    ForEach(store.history) { entry in
                        HistoryRow(
                            entry: entry,
                            onSelect: {
                                selectedHistory = HistoryTarget(code: entry.code, autoplay: false)
                            },
                            onResume: {
                                selectedHistory = HistoryTarget(code: entry.code, autoplay: true)
                            }
                        )
                    }
                    .onDelete { indexSet in
                        for i in indexSet {
                            store.removeHistory(code: store.history[i].code)
                        }
                    }
                    Section {
                        Button("清空历史", role: .destructive) { showClearConfirm = true }
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    // MARK: - 关注演员

    private var followsView: some View {
        Group {
            if store.follows.isEmpty {
                EmptyState(icon: "person.crop.circle.badge.plus", message: "还没有关注的演员，在详情页点演员旁边的关注")
            } else {
                List {
                    ForEach(store.follows, id: \.self) { name in
                        NavigationLink(value: ActressTarget(name: name)) {
                            Label(name, systemImage: "person.fill")
                        }
                    }
                    .onDelete { indexSet in
                        for i in indexSet {
                            store.toggleFollow(store.follows[i])
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    // MARK: - 下载

    private var downloadsView: some View {
        Group {
            if downloads.items.isEmpty {
                EmptyState(icon: "arrow.down.circle", message: "还没有下载，在详情页点下载离线看")
            } else {
                List {
                    ForEach(downloads.items) { item in
                        downloadRow(item)
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private func downloadRow(_ item: DownloadItem) -> some View {
        HStack(spacing: 12) {
            Button {
                selectedHistory = HistoryTarget(code: item.code, autoplay: item.state == "done")
            } label: {
                HStack(spacing: 12) {
                    VideoThumbImage(url: item.cover)
                        .frame(width: 100)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title)
                            .font(.subheadline)
                            .lineLimit(2)
                        Text(downloadStateText(item))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if item.state == "downloading" || item.state == "paused" {
                            ProgressView(value: item.progress)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            Spacer()
            if item.state == "downloading" {
                Button("暂停") { downloads.pause(code: item.code) }
                    .font(.caption)
            } else if item.state == "paused" || item.state == "failed" {
                Button(item.state == "failed" ? "重试" : "继续") {
                    downloads.resume(code: item.code)
                }
                .font(.caption)
            }
            Button(role: .destructive) {
                downloads.remove(code: item.code)
            } label: {
                Image(systemName: "trash")
            }
        }
    }

    private func downloadStateText(_ item: DownloadItem) -> String {
        switch item.state {
        case "done": return "已下载，可离线播放"
        case "paused": return "已暂停 \(Int(item.progress * 100))%"
        case "failed": return "下载失败：\(item.failureReason ?? "点重试")"
        default: return "下载中 \(Int(item.progress * 100))%"
        }
    }
}

struct HistoryRow: View {
    var entry: HistoryEntry
    var onSelect: () -> Void
    var onResume: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    VideoThumbImage(url: entry.cover)
                        .frame(width: 120)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.title)
                            .font(.subheadline)
                            .lineLimit(2)
                        Text("上次看到 \(formatClockTime(entry.position)) / 共 \(formatClockTime(entry.duration))")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(entry.date, style: .relative)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            Spacer()
            Button(action: onResume) {
                Label("继续播放", systemImage: "play.fill")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
        }
    }
}
