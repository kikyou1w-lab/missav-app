import Foundation
import SwiftUI

// MARK: - 外挂字幕：导入 .srt/.vtt/.ass，按编号存本机，播放时叠加显示。
// 站方中字版是内嵌字幕的独立条目（已有开关），这里是用户自己导入的字幕文件。

struct SubtitleCue: Codable, Hashable {
    var start: Double
    var end: Double
    var text: String
}

extension Notification.Name {
    /// 字幕导入/移除后广播，播放中的叠加层收到立刻重读，不用重新进播放。
    static let missavSubtitleChanged = Notification.Name("missav.subtitle.changed")
}

enum SubtitleStore {
    static var dir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("Subtitles", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func fileURL(code: String) -> URL {
        dir.appendingPathComponent("\(code).json")
    }

    static func hasSubtitle(code: String) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(code: code).path)
    }

    static func load(code: String) -> [SubtitleCue] {
        guard let data = try? Data(contentsOf: fileURL(code: code)),
              let cues = try? JSONDecoder().decode([SubtitleCue].self, from: data)
        else { return [] }
        return cues
    }

    static func remove(code: String) {
        try? FileManager.default.removeItem(at: fileURL(code: code))
        NotificationCenter.default.post(name: .missavSubtitleChanged, object: code)
    }

    /// 导入字幕文件，返回解析出的条数；0 表示没解析出来。
    @discardableResult
    static func importFile(code: String, from url: URL) -> Int {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return 0 }
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? ""
        let cues = parse(text)
        guard !cues.isEmpty,
              let encoded = try? JSONEncoder().encode(cues) else { return 0 }
        try? encoded.write(to: fileURL(code: code))
        NotificationCenter.default.post(name: .missavSubtitleChanged, object: code)
        return cues.count
    }

    static func parse(_ text: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        let lines = text.components(separatedBy: .newlines)
        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Dialogue:") {
                // ASS: Dialogue: Layer,Start,End,Style,Name,MarginL,MarginR,MarginV,Effect,Text
                let parts = line.dropFirst("Dialogue:".count)
                    .split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false)
                if parts.count == 10,
                   let start = parseTime(String(parts[1])),
                   let end = parseTime(String(parts[2])) {
                    let body = clean(String(parts[9]))
                    if !body.isEmpty {
                        cues.append(SubtitleCue(start: start, end: end, text: body))
                    }
                }
                i += 1
                continue
            }
            if line.contains("-->") {
                let sides = line.components(separatedBy: "-->")
                if sides.count == 2,
                   let start = parseTime(sides[0]),
                   let end = parseTime(sides[1]) {
                    var bodyLines: [String] = []
                    i += 1
                    while i < lines.count {
                        let next = lines[i].trimmingCharacters(in: .whitespaces)
                        if next.isEmpty { break }
                        bodyLines.append(next)
                        i += 1
                    }
                    let body = clean(bodyLines.joined(separator: "\n"))
                    if !body.isEmpty {
                        cues.append(SubtitleCue(start: start, end: end, text: body))
                    }
                    continue
                }
            }
            i += 1
        }
        return cues.sorted { $0.start < $1.start }
    }

    private static func parseTime(_ raw: String) -> Double? {
        // 00:01:23,456 / 00:01:23.456 / 0:01:23.45 / 01:23.456
        let cleaned = raw.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
            .split(separator: " ").first.map(String.init) ?? ""
        let parts = cleaned.split(separator: ":").map(String.init)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let nums = parts.map { Double($0) }
        guard nums.allSatisfy({ $0 != nil }) else { return nil }
        if parts.count == 3 {
            return nums[0]! * 3600 + nums[1]! * 60 + nums[2]!
        }
        return nums[0]! * 60 + nums[1]!
    }

    private static func clean(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
        // 去 ASS 样式标签 {\\...} 和 HTML 标签 <...>
        text = text.replacingOccurrences(
            of: "\\{[^}]*\\}", with: "", options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: "<[^>]+>", with: "", options: .regularExpression
        )
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - 字幕叠加层（内嵌/全屏共用）

struct SubtitleOverlay: View {
    var code: String
    var currentTime: Double
    @State private var cues: [SubtitleCue] = []
    @AppStorage("missav.subtitle.offset") private var offset: Double = 0
    @AppStorage("missav.subtitle.fontSize") private var fontSize: Double = 17
    @AppStorage("missav.subtitle.bottom") private var bottomPadding: Double = 56
    @AppStorage("missav.subtitle.opacity") private var opacity: Double = 0.85

    private var currentText: String? {
        let t = currentTime + offset
        return cues.first { t >= $0.start && t <= $0.end }?.text
    }

    var body: some View {
        VStack {
            Spacer()
            if let text = currentText {
                Text(text)
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundColor(.white.opacity(opacity))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.45))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .padding(.horizontal, 16)
            }
        }
        .padding(.bottom, bottomPadding)
        .allowsHitTesting(false)
        .onAppear { cues = SubtitleStore.load(code: code) }
        .onChange(of: code) { _, newCode in cues = SubtitleStore.load(code: newCode) }
        .onReceive(NotificationCenter.default.publisher(for: .missavSubtitleChanged)) { note in
            if (note.object as? String) == code {
                cues = SubtitleStore.load(code: code)
            }
        }
    }
}
