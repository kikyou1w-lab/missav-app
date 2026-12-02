import SwiftUI

struct SearchView: View {
    @State private var keyword = ""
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
                                    Text("共找到 \(results.count) 个相关视频")
                                        .font(.subheadline)
                                        .foregroundColor(.secondary)
                                        .padding(.horizontal)
                                    VideoGrid(items: results)
                                        .padding(.horizontal)
                                }
                                .padding(.vertical)
                            }
                        }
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

    private func search() {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty else { return }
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
