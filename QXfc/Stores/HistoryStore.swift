import Foundation
import Observation

/// 歷史紀錄裡的一筆檔案。
struct HistoryEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var path: String
    var addedAt: Date
    var duration: Double?
    var lufs: Double?

    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }
    var folderName: String { url.deletingLastPathComponent().lastPathComponent }
}

/// 最近播放過的檔案，存成 JSON。
@MainActor
@Observable
final class HistoryStore {
    static let limit = 200

    private(set) var entries: [HistoryEntry] = []
    /// 已經不在原位置的檔案（被搬走或刪除）。
    private(set) var missingPaths: Set<String> = []

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private var saveWork: DispatchWorkItem?

    init(directory: URL = AppEnvironment.supportDirectory) {
        fileURL = directory.appendingPathComponent("history.json")
        load()
    }

    func entry(for url: URL) -> HistoryEntry? {
        let path = url.standardizedFileURL.path
        return entries.first { $0.path == path }
    }

    func isMissing(_ entry: HistoryEntry) -> Bool {
        missingPaths.contains(entry.path)
    }

    /// 記錄一個檔案。`moveToTop` 為 true 時排到最前面；從清單裡切換檔案時傳 false，清單順序才不會跳動。
    func record(_ url: URL, moveToTop: Bool) {
        let path = url.standardizedFileURL.path
        missingPaths.remove(path)
        if let index = entries.firstIndex(where: { $0.path == path }) {
            guard moveToTop, index != 0 else { return }
            let entry = entries.remove(at: index)
            entries.insert(entry, at: 0)
        } else {
            entries.insert(HistoryEntry(path: path, addedAt: Date()), at: 0)
            if entries.count > HistoryStore.limit {
                entries.removeLast(entries.count - HistoryStore.limit)
            }
        }
        scheduleSave()
    }

    func update(_ url: URL, duration: Double? = nil, lufs: Double? = nil) {
        let path = url.standardizedFileURL.path
        guard let index = entries.firstIndex(where: { $0.path == path }) else { return }
        var entry = entries[index]
        if let duration { entry.duration = duration }
        if let lufs { entry.lufs = lufs }
        guard entry != entries[index] else { return }
        entries[index] = entry
        scheduleSave()
    }

    func remove(_ entry: HistoryEntry) {
        entries.removeAll { $0.id == entry.id }
        missingPaths.remove(entry.path)
        scheduleSave()
    }

    func markMissing(_ url: URL) {
        missingPaths.insert(url.standardizedFileURL.path)
    }

    func clear() {
        entries = []
        missingPaths = []
        scheduleSave()
    }

    /// 重新檢查每個檔案是否還在。
    func refreshMissing() {
        let manager = FileManager.default
        missingPaths = Set(entries.map(\.path).filter { !manager.fileExists(atPath: $0) })
    }

    // MARK: - 存檔

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        entries = (try? decoder.decode([HistoryEntry].self, from: data)) ?? []
        refreshMissing()
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
