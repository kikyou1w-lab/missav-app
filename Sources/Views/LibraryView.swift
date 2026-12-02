import SwiftUI

struct HistoryTarget: Hashable {
    var code: String
    var autoplay: Bool
}

struct LibraryView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var segment = 0 // 0 收藏，1 历史
    @State private var showClearConfirm = false
    @State private var selectedHistory: HistoryTarget?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("内容", selection: $segment) {
                    Text("收藏").tag(0)
                    Text("历史").tag(1)
                }
                .pickerStyle(.segmented)
                .padding()
                if segment == 0 {
                    favoritesView
                } else {
                    historyView
                }
            }
            .navigationTitle("我的")
            .navigationDestination(for: VideoCard.self) { card in
                VideoDetailView(card: card)
            }
            .navigationDestination(item: $selectedHistory) { target in
                VideoDetailView(code: target.code, autoplay: target.autoplay)
            }
            .alert("确定清空全部观看历史？", isPresented: $showClearConfirm) {
                Button("清空", role: .destructive) { store.clearHistory() }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private var favoritesView: some View {
        Group {
            if store.favorites.isEmpty {
                EmptyState(icon: "heart", message: "还没有收藏，看到喜欢的视频点收藏")
            } else {
                ScrollView {
                    VideoGrid(items: store.favorites)
                        .padding()
                }
            }
        }
    }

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
