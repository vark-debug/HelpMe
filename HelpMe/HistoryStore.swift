import Foundation

struct HistoryEntry: Codable, Identifiable {
    let id: UUID
    let timestamp: TimeInterval
    let instruction: String
    let cwd: String
    let fileCount: Int

    var date: Date { Date(timeIntervalSince1970: timestamp) }
}

/// 最近指令存储：~/Library/Application Support/HelpMe/history.json，上限 50 条。
final class HistoryStore {

    static let shared = HistoryStore()
    private static let maxEntries = 50

    private var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("HelpMe", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    func load() -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([HistoryEntry].self, from: data) else {
            return []
        }
        return entries.sorted { $0.timestamp > $1.timestamp }
    }

    func append(instruction: String, cwd: String, fileCount: Int) {
        var entries = load()
        entries.insert(
            HistoryEntry(
                id: UUID(),
                timestamp: Date().timeIntervalSince1970,
                instruction: instruction,
                cwd: cwd,
                fileCount: fileCount
            ),
            at: 0
        )
        if entries.count > Self.maxEntries {
            entries = Array(entries.prefix(Self.maxEntries))
        }
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
