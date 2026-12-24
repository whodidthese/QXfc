import AppKit
import Foundation
import Observation

/// 工作空間資料夾裡的一個音訊檔。
struct WorkspaceFile: Identifiable, Equatable {
    var url: URL
    var size: Int64
    var modified: Date

    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

/// 工作空間：一個使用者選定的資料夾，用來收集要比較的檔案與匯出的成果，不動到原始檔。
@MainActor
@Observable
final class WorkspaceStore {
    private enum Keys {
        static let current = "workspace.current"
        static let recents = "workspace.recents"
        static let autoCopy = "workspace.autoCopy"
    }
    static let recentLimit = 8

    private(set) var url: URL?
    private(set) var recents: [URL] = []
    private(set) var files: [WorkspaceFile] = []
    /// 載入檔案時自動複製一份到工作空間，之後播放與編輯的都是那份副本。
    var autoCopy: Bool {
        didSet { defaults.set(autoCopy, forKey: Keys.autoCopy) }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var monitor: DispatchSourceFileSystemObject?
    @ObservationIgnored private var refreshWork: DispatchWorkItem?

    init(defaults: UserDefaults = AppEnvironment.defaults) {
        self.defaults = defaults
        autoCopy = defaults.bool(forKey: Keys.autoCopy)
        recents = (defaults.stringArray(forKey: Keys.recents) ?? [])
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let path = defaults.string(forKey: Keys.current) {
            let candidate = URL(fileURLWithPath: path, isDirectory: true)
            if candidate.isDirectoryOnDisk {
                url = candidate
                startMonitoring()
                refresh()
            }
        }
    }

    var name: String? { url?.lastPathComponent }

    // MARK: - 選擇資料夾

    func choose() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose a Workspace Folder")
        panel.prompt = String(localized: "Choose")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = url
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        setCurrent(chosen)
    }

    func setCurrent(_ newURL: URL?) {
        stopMonitoring()
        url = newURL?.standardizedFileURL
        files = []
        if let url {
            defaults.set(url.path, forKey: Keys.current)
            recents.removeAll { $0.path == url.path }
            recents.insert(url, at: 0)
            if recents.count > WorkspaceStore.recentLimit {
                recents.removeLast(recents.count - WorkspaceStore.recentLimit)
            }
            defaults.set(recents.map(\.path), forKey: Keys.recents)
            startMonitoring()
            refresh()
        } else {
            defaults.removeObject(forKey: Keys.current)
        }
    }

    // MARK: - 內容

    func contains(_ fileURL: URL) -> Bool {
        guard let url else { return false }
        return fileURL.standardizedFileURL.deletingLastPathComponent().path == url.path
    }

    func refresh() {
        guard let url else {
            files = []
            return
        }
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        let listed: [WorkspaceFile] = contents.compactMap { item in
            guard AudioSource.isKnownAudioFile(item),
                  let values = try? item.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true
            else { return nil }
            return WorkspaceFile(
                url: item.standardizedFileURL,
                size: Int64(values.fileSize ?? 0),
                modified: values.contentModificationDate ?? .distantPast)
        }
        let sorted = listed.sorted {
            $0.modified != $1.modified ? $0.modified > $1.modified : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        if sorted != files { files = sorted }
    }

    /// 把檔案複製進工作空間，回傳副本的位置。原始檔不會被更動。
    ///
    /// 檔案已經在工作空間裡，或裡面已有同名且大小相同的檔案時，不重複複製。
    @discardableResult
    func copyIn(_ source: URL) throws -> URL {
        guard let url else { throw CocoaError(.fileNoSuchFile) }
        if contains(source) { return source.standardizedFileURL }

        let manager = FileManager.default
        let sameName = url.appendingPathComponent(source.lastPathComponent)
        if manager.fileExists(atPath: sameName.path) {
            let sourceSize = (try? manager.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.int64Value
            let existingSize = (try? manager.attributesOfItem(atPath: sameName.path)[.size] as? NSNumber)?.int64Value
            if sourceSize != nil, sourceSize == existingSize { return sameName.standardizedFileURL }
        }
        let destination = FileNaming.uniqueURL(
            in: url,
            baseName: source.deletingPathExtension().lastPathComponent,
            fileExtension: source.pathExtension)
        try manager.copyItem(at: source, to: destination)
        refresh()
        return destination.standardizedFileURL
    }

    func trash(_ file: WorkspaceFile) throws {
        try FileManager.default.trashItem(at: file.url, resultingItemURL: nil)
        refresh()
    }

    func revealInFinder() {
        guard let url else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - 監看資料夾變動

    private func startMonitoring() {
        guard let url else { return }
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        monitor = source
    }

    private func stopMonitoring() {
        monitor?.cancel()
        monitor = nil
    }

    private func scheduleRefresh() {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }
}
