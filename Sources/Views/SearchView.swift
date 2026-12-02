import SwiftUI

struct SearchView: View {
    @State private var keyword = ""
    @State private var results: [VideoCard] = []
    @State private var searched = false
    @State private var loading = false
    @State private var error: String?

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
                        ErrorView(message: error) { search() }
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
                VideoDetailView(card: card)
            }
        }
    }

    private func search() {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty else { return }
        loading = true
        searched = true
        Task {
            do {
                results = try await MissAVClient.shared.search(keyword: kw).list
                error = nil
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            loading = false
        }
    }
}
