import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var keyword = ""
    @State private var onlyChinese = false
    @State private var onlyUncensored = false
    @State private var sortMode = 0 // 0 相关，1 时长长到短，2 编号
    @State private var results: [VideoCard] = []
    @State private var searched = false
    @State private var loading = false
    @State private var error: Error?
    /// 正在跑的搜索任务：连点两次搜索时先取消旧的，慢的旧结果回来
    /// 不能盖掉新的，否则搜 A 的结果会闪回搜 B 的页面上。
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    TextField("输入番号、女优、关键词", text: $keyword)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.search)
                        .onSubmit { search() }
                    Button("搜索") { search() }
                        .disabled(keyword.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding()
                if searched && !results.isEmpty {
                    HStack(spacing: 12) {
                        Toggle("中字", isOn: $onlyChinese).toggleStyle(.button)
                        Toggle("无码", isOn: $onlyUncensored).toggleStyle(.button)
                        Picker("排序", selection: $sortMode) {
                            Text("相关").tag(0)
                            Text("时长").tag(1)
                            Text("编号").tag(2)
                        }
                        .pickerStyle(.segmented)
                    }
                    .font(.caption)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                }
                Group {
                    if loading {
                        LoadingView()
                    } else if let error {
                        ErrorView(error: error) { search() }
                    } else if searched {
                        if results.isEmpty {
                            EmptyState(icon: "magnifyingglass", message: "没有找到相关视频，换个关键词试试")
                        } else {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("共找到 \(displayResults.count) 个相关视频")
                                        .font(.subheadline)
                                        .foregroundColor(.secondary)
                                        .padding(.horizontal)
                                    VideoGrid(items: displayResults)
                                        .padding(.horizontal)
                                }
                                .padding(.vertical)
                            }
                        }
                    } else if !store.searchHistory.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("搜索历史").font(.headline)
                                Spacer()
                                Button("清空") { store.clearSearchHistory() }
                                    .font(.caption)
                            }
                            FlowChips(items: store.searchHistory) { kw in
                                Button(kw) {
                                    keyword = kw
                                    search()
                                }
                            }
                            Spacer()
                        }
                        .padding()
                    } else {
                        EmptyState(icon: "magnifyingglass", message: "搜你想看的视频")
                    }
                }
            }
            .navigationTitle("搜索")
            .navigationDestination(for: VideoCard.self) { card in
                VideoDetailView(card: card, autoplay: true)
            }
        }
    }

    private var displayResults: [VideoCard] {
        var list = results
        if onlyChinese { list = list.filter { $0.hasChineseSubtitle } }
        if onlyUncensored { list = list.filter { $0.uncensored } }
        switch sortMode {
        case 1:
            list.sort { parseDurationString($0.duration) > parseDurationString($1.duration) }
        case 2:
            list.sort { $0.code < $1.code }
        default:
            break
        }
        return list
    }

    private func search() {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty else { return }
        store.recordSearch(kw)
        loading = true
        searched = true
        searchTask?.cancel()
        searchTask = Task {
            do {
                let list = try await MissAVClient.shared.search(keyword: kw).list
                guard !Task.isCancelled else { return }
                results = list
                error = nil
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error
            }
            loading = false
        }
    }
}
