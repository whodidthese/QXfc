import AppKit
import AVFoundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// 目前載入的檔案，以及背景分析完成後補上的波形與響度。
struct Track: Identifiable {
    let id = UUID()
    var source: AudioSource
    var waveform: WaveformData?
    var loudness: LoudnessResult?

    var url: URL { source.url }
    var info: TrackInfo { source.info }
    var name: String { source.url.lastPathComponent }
}

enum SideTab: String {
    case history, workspace
}

/// 編輯面板的音量調整方式。
enum GainChoice: String, CaseIterable, Identifiable {
    case none, loudness, peak, manual

    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return String(localized: "Off")
        case .loudness: return String(localized: "Loudness")
        case .peak: return String(localized: "Peak")
        case .manual: return String(localized: "Manual")
        }
    }
}

/// 視窗上方的短暫訊息。
struct Toast: Identifiable, Equatable {
    let id = UUID()
    var message: String
    var isError = false
    /// 有值時顯示「在 Finder 顯示」與「播放」。
    var fileURL: URL?
}

/// 還在輸入、尚未套用的欄位。
@MainActor
protocol PendingInput: AnyObject {
    /// 結束編輯並讓出焦點。`commit` 為 false 時捨棄輸入的文字。
    func endEditing(commit: Bool)
}

/// App 的全部狀態與操作。畫面只讀這裡的值、呼叫這裡的方法。
@MainActor
@Observable
final class AppState {
    static let shared = AppState()

    private enum Keys {
        static let loop = "playback.loop"
        static let volume = "playback.volume"
        static let equalLoudness = "playback.equalLoudness"
        static let targetLUFS = "loudness.target"
        static let peakCeiling = "loudness.ceiling"
        static let showEdit = "panel.edit"
        static let showSide = "panel.side"
        static let sideTab = "panel.sideTab"
        static let alwaysOnTop = "window.alwaysOnTop"
        static let fade = "edit.fade"
        static let gainChoice = "edit.gainChoice"
        static let format = "edit.format"
        static let bitrate = "edit.bitrate"
    }

    /// 切點淡入淡出的長度。
    static let fadeMilliseconds = 5.0
    static let bitrateOptions = [96, 128, 160, 192, 256, 320]

    @ObservationIgnored private let defaults = AppEnvironment.defaults
    @ObservationIgnored let player = PlayerEngine()
    @ObservationIgnored let windowController = WindowController()
    let history = HistoryStore()
    let workspace = WorkspaceStore()
    /// 裁切條的縮放與捲動。
    let trimZoom = TrimZoom()

    // MARK: 目前的檔案

    private(set) var track: Track?
    private(set) var isLoading = false
    private(set) var isPlaying = false
    /// 播放位置（取樣點）。
    private(set) var position: Int64 = 0

    // MARK: 播放設定

    private(set) var loop: Bool
    private(set) var volume: Double
    /// 等響度試聽：播放時把音量拉到目標響度，不改檔。
    private(set) var equalLoudness: Bool
    private(set) var targetLUFS: Double
    private(set) var peakCeiling: Double

    // MARK: 面板

    private(set) var showEdit: Bool
    private(set) var showSide: Bool
    private(set) var sideTab: SideTab
    private(set) var alwaysOnTop: Bool

    // MARK: 編輯

    private(set) var trimStart: Int64 = 0
    private(set) var trimEnd: Int64 = 0
    var fadeEnabled: Bool {
        didSet { defaults.set(fadeEnabled, forKey: Keys.fade) }
    }
    private(set) var gainChoice: GainChoice
    private(set) var manualGainDB: Double = 0
    /// 輸出格式；nil 表示與來源相同。
    var chosenFormat: OutputFormat? {
        didSet { defaults.set(chosenFormat?.rawValue ?? "source", forKey: Keys.format) }
    }
    var bitrate: Int {
        didSet { defaults.set(bitrate, forKey: Keys.bitrate) }
    }
    /// 裁切選取範圍的響度；尚未算出或沒有裁切時為 nil。
    private(set) var selectionLoudness: LoudnessResult?
    private(set) var isExporting = false
    private(set) var exportProgress: Double = 0

    var toast: Toast?

    /// 正在輸入裁切時間的欄位。
    @ObservationIgnored weak var pendingInput: PendingInput?

    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var selectionTask: Task<Void, Never>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var toastWork: DispatchWorkItem?
    @ObservationIgnored private var playRangeWork: DispatchWorkItem?
    @ObservationIgnored private var lastScrub = Date.distantPast
    /// App 還沒準備好就收到的開檔要求（例如從 Finder 啟動）。
    @ObservationIgnored private var autoplayOnLoad = true

    private init() {
        defaults.register(defaults: [
            Keys.volume: 1.0,
            Keys.targetLUFS: -14.0,
            Keys.peakCeiling: -1.0,
            Keys.fade: true,
            Keys.bitrate: 192,
            Keys.sideTab: SideTab.history.rawValue,
            Keys.gainChoice: GainChoice.none.rawValue,
            Keys.format: "source",
        ])
        loop = defaults.bool(forKey: Keys.loop)
        volume = defaults.double(forKey: Keys.volume)
        equalLoudness = defaults.bool(forKey: Keys.equalLoudness)
        targetLUFS = defaults.double(forKey: Keys.targetLUFS)
        peakCeiling = defaults.double(forKey: Keys.peakCeiling)
        showEdit = defaults.bool(forKey: Keys.showEdit)
        showSide = defaults.bool(forKey: Keys.showSide)
        sideTab = SideTab(rawValue: defaults.string(forKey: Keys.sideTab) ?? "") ?? .history
        alwaysOnTop = defaults.bool(forKey: Keys.alwaysOnTop)
        fadeEnabled = defaults.bool(forKey: Keys.fade)
        gainChoice = GainChoice(rawValue: defaults.string(forKey: Keys.gainChoice) ?? "") ?? .none
        chosenFormat = OutputFormat(rawValue: defaults.string(forKey: Keys.format) ?? "")
        bitrate = defaults.integer(forKey: Keys.bitrate)

        player.loop = loop
        player.volume = Float(volume)
        player.onFinished = { [weak self] in
            MainActor.assumeIsolated { self?.playbackFinished() }
        }
        AssetDecoder.clearCache()
    }

    // MARK: - 衍生值

    var frameCount: Int64 { track?.info.frameCount ?? 0 }
    var sampleRate: Double { track?.info.sampleRate ?? 44100 }
    var duration: Double { track?.info.duration ?? 0 }

    /// 播放進度 0…1。
    var progress: Double {
        frameCount > 0 ? min(1, max(0, Double(position) / Double(frameCount))) : 0
    }

    var positionSeconds: Double { Double(position) / sampleRate }

    var isTrimmed: Bool {
        track != nil && (trimStart > 0 || trimEnd < frameCount)
    }

    var selectionRange: Range<Int64> { trimStart..<max(trimStart, trimEnd) }
    var selectionSeconds: Double { Double(selectionRange.count) / sampleRate }

    /// 選取範圍在整個檔案裡的比例位置。
    var selectionFraction: ClosedRange<Double> {
        guard frameCount > 0 else { return 0...1 }
        let lower = Double(trimStart) / Double(frameCount)
        let upper = Double(trimEnd) / Double(frameCount)
        return lower...max(lower, upper)
    }

    /// 編輯面板用來算增益的響度：有裁切時用選取範圍的，否則用整個檔案的。
    var editLoudness: LoudnessResult? {
        isTrimmed ? (selectionLoudness ?? track?.loudness) : track?.loudness
    }

    var gainMode: GainMode {
        switch gainChoice {
        case .none: return .none
        case .loudness: return .loudness(target: targetLUFS)
        case .peak: return .peak(target: peakCeiling)
        case .manual: return .manual(db: manualGainDB)
        }
    }

    /// 編輯面板目前設定下要套用的增益。
    var gainPlan: GainPlan? {
        guard gainChoice != .none, let loudness = editLoudness else { return nil }
        return GainPlan.make(mode: gainMode, loudness: loudness, ceilingDB: peakCeiling)
    }

    /// 實際的輸出格式。選「與來源相同」而來源不是可輸出的格式時：影片存成 M4A，其餘存成 WAV。
    var resolvedFormat: OutputFormat {
        if let chosenFormat { return chosenFormat }
        guard let track else { return .wav }
        return OutputFormat.matching(url: track.url, info: track.info) ?? (track.info.hasVideo ? .m4a : .wav)
    }

    /// 匯出的目的地：有工作空間就存進去，否則存在來源旁邊。
    var exportDirectory: URL? {
        workspace.url ?? track?.url.deletingLastPathComponent()
    }

    /// 「上一個／下一個」所依據的清單：側邊面板顯示工作空間時用工作空間，否則用歷史。
    private var navigationList: [URL] {
        if showSide, sideTab == .workspace, workspace.url != nil {
            return workspace.files.map(\.url)
        }
        return history.entries.filter { !history.isMissing($0) }.map(\.url)
    }

    // MARK: - 開檔

    /// 開啟一批由外部來的檔案（Finder、拖入、貼上、開檔對話框）。全部加入歷史，播放第一個。
    func open(urls: [URL]) {
        // 拖入單一資料夾時，把它設為工作空間。
        if urls.count == 1, let folder = urls.first, folder.isDirectoryOnDisk {
            workspace.setCurrent(folder)
            showSidePanel(tab: .workspace)
            show(Toast(message: String(localized: "Workspace: \(folder.lastPathComponent)")))
            return
        }
        let files = urls.map(\.standardizedFileURL).filter { $0.existsOnDisk && !$0.isDirectoryOnDisk }
        guard let first = files.first else {
            show(Toast(message: String(localized: "No files to open"), isError: true))
            return
        }
        for url in files.dropFirst().reversed() {
            history.record(url, moveToTop: true)
        }
        load(first, reorderHistory: true)
        if files.count > 1 {
            show(Toast(message: String(localized: "Added \(files.count) files to history")))
        }
    }

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Open Audio File")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio, .mpeg4Movie, .quickTimeMovie]
        guard panel.runModal() == .OK else { return }
        open(urls: panel.urls)
    }

    /// 從剪貼簿開啟：Finder 複製的檔案，或是檔案路徑文字。
    func pasteFromClipboard(from pasteboard: NSPasteboard = .general) {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            open(urls: urls)
            return
        }
        if let text = pasteboard.string(forType: .string) {
            let urls = AppState.fileURLs(fromText: text)
            if !urls.isEmpty {
                open(urls: urls)
                return
            }
        }
        show(Toast(message: String(localized: "The clipboard has no audio files to open"), isError: true))
    }

    /// 從文字裡找出存在的檔案路徑。支援一行一個、`file://` 網址、`~`、引號與終端機的跳脫字元。
    static func fileURLs(fromText text: String) -> [URL] {
        text.split(whereSeparator: \.isNewline).compactMap { line -> URL? in
            var value = line.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty, value.count < 2048 else { return nil }
            if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            let url: URL?
            if value.hasPrefix("file://") {
                url = URL(string: value)
            } else if value.hasPrefix("/") || value.hasPrefix("~") {
                let unescaped = value.replacingOccurrences(of: "\\ ", with: " ")
                url = URL(fileURLWithPath: (unescaped as NSString).expandingTildeInPath)
            } else {
                url = nil
            }
            guard let url, url.isFileURL, url.existsOnDisk else { return nil }
            return url
        }
    }

    /// 載入並播放一個檔案。
    func load(_ requested: URL, reorderHistory: Bool, autoplay: Bool = true) {
        loadGeneration += 1
        let generation = loadGeneration
        analysisTask?.cancel()
        selectionTask?.cancel()
        isLoading = true

        var url = requested.standardizedFileURL
        if workspace.autoCopy, workspace.url != nil, !workspace.contains(url), url.existsOnDisk {
            do {
                url = try workspace.copyIn(url)
            } catch {
                show(Toast(message: String(localized: "Couldn’t copy to workspace: \(error.localizedDescription)"), isError: true))
            }
        }
        let target = url
        let shouldPlay = autoplay && autoplayOnLoad

        Task {
            do {
                let source = try await AudioSource.open(target)
                guard generation == loadGeneration else { return }
                let file = try source.openFile()
                // 輸入到一半的裁切時間屬於上一個檔案。
                pendingInput?.endEditing(commit: false)
                stopTimer()
                player.load(file)
                isPlaying = false
                position = 0
                track = Track(source: source)
                trimStart = 0
                trimEnd = source.info.frameCount
                trimZoom.reset(to: source)
                selectionLoudness = nil
                manualGainDB = 0
                isLoading = false
                applyPlaybackGain()
                history.record(target, moveToTop: reorderHistory)
                history.update(target, duration: source.info.duration)
                if AppEnvironment.isolatedRoot == nil {
                    // 讓檔案出現在 Dock 圖示的「最近使用過的項目」。
                    NSDocumentController.shared.noteNewRecentDocumentURL(target)
                }
                if shouldPlay { play() }
                startAnalysis()
            } catch {
                guard generation == loadGeneration else { return }
                isLoading = false
                if case AudioLoadError.notFound = error { history.markMissing(target) }
                show(Toast(message: error.localizedDescription, isError: true))
            }
        }
    }

    /// 在背景執行一段工作。外層的 Task 被取消時，背景的工作也跟著取消（換檔時不必等舊檔分析完）。
    nonisolated static func inBackground<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        let task = Task.detached(priority: .userInitiated, operation: work)
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func startAnalysis() {
        guard let track else { return }
        let id = track.id
        let readURL = track.source.readURL
        let url = track.url
        analysisTask = Task { [weak self] in
            let result = await AppState.inBackground {
                try? Analyzer.analyze(url: readURL, isCancelled: { Task.isCancelled })
            }
            guard let self, let result, !Task.isCancelled, self.track?.id == id else { return }
            self.track?.waveform = result.waveform
            self.track?.loudness = result.loudness
            self.history.update(url, lufs: result.loudness.effectiveLUFS)
            self.applyPlaybackGain()
        }
    }

    // MARK: - 播放

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard track != nil else { return }
        player.play()
        isPlaying = player.isPlaying
        if isPlaying { startTimer() }
    }

    func pause() {
        player.pause()
        isPlaying = false
        position = player.currentFrame
        stopTimer()
    }

    /// 從頭（有裁切且編輯面板開著時，從選取範圍的起點）播放。
    func restart() {
        guard track != nil else { return }
        player.seek(to: activeRange?.lowerBound ?? 0)
        position = player.currentFrame
        if !isPlaying { play() }
    }

    func seek(toFraction fraction: Double, scrubbing: Bool = false) {
        guard frameCount > 0 else { return }
        seek(toFrame: Int64(min(1, max(0, fraction)) * Double(frameCount)), scrubbing: scrubbing)
    }

    func seek(toFrame frame: Int64, scrubbing: Bool = false) {
        if scrubbing {
            // 拖曳時限制重新排程的頻率。
            let now = Date()
            guard now.timeIntervalSince(lastScrub) > 0.03 else { return }
            lastScrub = now
        }
        player.seek(to: frame)
        position = player.currentFrame
    }

    /// 前後跳轉。短音效一次跳得少，長檔案一次跳得多。
    func skip(direction: Int, fine: Bool = false) {
        guard track != nil else { return }
        let step: Double
        if fine {
            step = 0.1
        } else if duration < 10 {
            step = 0.5
        } else if duration < 120 {
            step = 2
        } else {
            step = 5
        }
        seek(toFrame: position + Int64(Double(direction) * step * sampleRate))
    }

    func setLoop(_ enabled: Bool) {
        loop = enabled
        defaults.set(enabled, forKey: Keys.loop)
        player.loop = enabled
        player.loopChanged()
    }

    func setVolume(_ value: Double) {
        volume = min(1, max(0, value))
        defaults.set(volume, forKey: Keys.volume)
        player.volume = Float(volume)
    }

    func setEqualLoudness(_ enabled: Bool) {
        equalLoudness = enabled
        defaults.set(enabled, forKey: Keys.equalLoudness)
        applyPlaybackGain()
    }

    func setTargetLUFS(_ value: Double) {
        targetLUFS = min(-5, max(-40, value))
        defaults.set(targetLUFS, forKey: Keys.targetLUFS)
        applyPlaybackGain()
    }

    func setPeakCeiling(_ value: Double) {
        peakCeiling = min(0, max(-12, value))
        defaults.set(peakCeiling, forKey: Keys.peakCeiling)
        applyPlaybackGain()
    }

    /// 等響度試聽的增益。短音效量不出整體響度時，用整段的響度估計值。
    var auditionGainDB: Double? {
        guard let loudness = track?.loudness, let lufs = loudness.effectiveLUFS else { return nil }
        let wanted = targetLUFS - lufs
        guard wanted > 0 else { return wanted }
        // 往上拉時不讓峰值超過峰值上限，和「套用並另存」的結果一致，也避免播放時爆音。
        return min(wanted, max(0, peakCeiling - loudness.truePeakDB))
    }

    /// 目前播放實際套用的增益（dB）。編輯面板開著且有設定音量調整時，播放的是調整後的結果。
    var playbackGainDB: Double {
        if showEdit, gainChoice != .none, let plan = gainPlan {
            return plan.appliedDB
        }
        if equalLoudness, let gain = auditionGainDB {
            return gain
        }
        return 0
    }

    private func applyPlaybackGain() {
        player.gainDB = Float(playbackGainDB)
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        player.poll()
        guard player.isPlaying else { return }
        let frame = player.currentFrame
        if frame != position { position = frame }
    }

    private func playbackFinished() {
        isPlaying = false
        position = player.currentFrame
        stopTimer()
    }

    // MARK: - 清單切換

    /// 切到清單裡的上一個（−1）或下一個（+1）檔案。
    func step(_ delta: Int) {
        let list = navigationList
        guard !list.isEmpty else { return }
        let currentIndex = track.flatMap { current in
            list.firstIndex { FileNaming.isSameFile($0, current.url) }
        }
        let next: Int
        if let currentIndex {
            next = currentIndex + delta
        } else {
            next = delta > 0 ? 0 : list.count - 1
        }
        guard list.indices.contains(next) else { return }
        load(list[next], reorderHistory: false)
    }

    func isCurrent(_ url: URL) -> Bool {
        guard let track else { return false }
        return FileNaming.isSameFile(track.url, url)
    }

    // MARK: - 面板

    func toggleEdit() {
        setPanels(edit: !showEdit, side: showSide)
    }

    func toggleSide() {
        setPanels(edit: showEdit, side: !showSide)
    }

    /// 顯示側邊面板的指定分頁；已經在那個分頁時則收起面板。
    func toggleSide(tab: SideTab) {
        if showSide, sideTab == tab {
            setPanels(edit: showEdit, side: false)
        } else {
            showSidePanel(tab: tab)
        }
    }

    func showSidePanel(tab: SideTab) {
        setSideTab(tab)
        if !showSide { setPanels(edit: showEdit, side: true) }
    }

    func setSideTab(_ tab: SideTab) {
        sideTab = tab
        defaults.set(tab.rawValue, forKey: Keys.sideTab)
        if tab == .workspace { workspace.refresh() } else { history.refreshMissing() }
    }

    private func setPanels(edit: Bool, side: Bool) {
        // 面板收起後欄位就看不見了，先套用並讓出焦點。
        if !edit { pendingInput?.endEditing(commit: true) }
        let growing = (edit && !showEdit) || (side && !showSide)
        // 要長大時先放大視窗再顯示面板，要縮小時先收起面板再縮小，畫面才不會擠壓。
        if growing { windowController.update(edit: edit, side: side) }
        showEdit = edit
        showSide = side
        defaults.set(edit, forKey: Keys.showEdit)
        defaults.set(side, forKey: Keys.showSide)
        if !growing { windowController.update(edit: edit, side: side) }
        if side { history.refreshMissing() }
        applyPlayRange()
        applyPlaybackGain()
    }

    func setAlwaysOnTop(_ enabled: Bool) {
        alwaysOnTop = enabled
        defaults.set(enabled, forKey: Keys.alwaysOnTop)
        windowController.setAlwaysOnTop(enabled)
    }

    func attach(window: NSWindow) {
        windowController.attach(window, edit: showEdit, side: showSide, alwaysOnTop: alwaysOnTop)
    }

    // MARK: - 裁切

    /// 編輯面板開著且有裁切時，播放限定在選取範圍內。
    private var activeRange: Range<Int64>? {
        showEdit && isTrimmed ? selectionRange : nil
    }

    private func applyPlayRange() {
        let range = activeRange
        guard player.playRange != range else { return }
        player.playRange = range
        player.rescheduleFromCurrentPosition()
        if !isPlaying { position = player.currentFrame }
    }

    /// 最短的選取長度：10 毫秒。
    private var minimumSelection: Int64 { max(1, Int64(sampleRate * 0.01)) }

    func setTrim(frame: Int64, isStart: Bool) {
        if isStart {
            setTrim(start: frame, end: trimEnd, movingStart: true)
        } else {
            setTrim(start: trimStart, end: frame, movingStart: false)
        }
    }

    /// 把起點或終點設在輸入的時間，超出範圍時夾在有效範圍內。
    func setTrim(seconds: Double, isStart: Bool) {
        // 無條件進位到取樣點，顯示時（無條件捨去）才會是輸入的值。減去的量用來抵銷浮點誤差。
        // 先夾住再轉成整數，極大的數值才不會溢位。
        let exact = (seconds * sampleRate - 1e-5).rounded(.up)
        setTrim(frame: Int64(min(max(0, exact), Double(frameCount))), isStart: isStart)
        revealTrimPoint(isStart: isStart)
    }

    /// 把起點或終點設在目前的播放位置。
    func setTrimStartAtPlayhead() {
        guard track != nil else { return }
        if !showEdit { toggleEdit() }
        setTrim(frame: position, isStart: true)
        revealTrimPoint(isStart: true)
    }

    func setTrimEndAtPlayhead() {
        guard track != nil else { return }
        if !showEdit { toggleEdit() }
        setTrim(frame: position, isStart: false)
        revealTrimPoint(isStart: false)
    }

    func resetTrim() {
        setTrim(start: 0, end: frameCount, movingStart: true)
    }

    private func setTrim(start: Int64, end: Int64, movingStart: Bool) {
        // 用按鈕、選單或把手改了裁切點時，輸入到一半的文字就作廢，不能事後蓋掉新的值。
        pendingInput?.endEditing(commit: false)
        guard track != nil, frameCount > 0 else { return }
        let gap = min(minimumSelection, frameCount)
        var newStart = min(max(0, start), frameCount)
        var newEnd = min(max(0, end), frameCount)
        if movingStart {
            newStart = min(newStart, newEnd - gap)
        } else {
            newEnd = max(newEnd, newStart + gap)
        }
        newStart = max(0, newStart)
        newEnd = min(frameCount, max(newEnd, newStart + gap))
        guard newStart != trimStart || newEnd != trimEnd else { return }
        trimStart = newStart
        trimEnd = newEnd
        selectionLoudness = nil
        schedulePlayRangeUpdate()
        scheduleSelectionAnalysis()
    }

    /// 播放中拖曳把手時，等把手停一下才重排播放範圍，避免聲音斷斷續續。
    private func schedulePlayRangeUpdate() {
        playRangeWork?.cancel()
        guard isPlaying else {
            applyPlayRange()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.applyPlayRange() }
        }
        playRangeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// 裁切範圍停止變動後，重算選取範圍的響度。
    private func scheduleSelectionAnalysis() {
        selectionTask?.cancel()
        guard let track, isTrimmed else {
            applyPlaybackGain()
            return
        }
        let id = track.id
        let readURL = track.source.readURL
        let range = selectionRange
        selectionTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            let result = await AppState.inBackground {
                try? Analyzer.analyze(url: readURL, range: range, bucketCount: 0, isCancelled: { Task.isCancelled })
            }
            guard let self, let result, !Task.isCancelled,
                  self.track?.id == id, self.selectionRange == range else { return }
            self.selectionLoudness = result.loudness
            self.applyPlaybackGain()
        }
    }

    // MARK: - 音量調整

    func setGainChoice(_ choice: GainChoice) {
        gainChoice = choice
        defaults.set(choice.rawValue, forKey: Keys.gainChoice)
        applyPlaybackGain()
    }

    func setManualGain(_ value: Double) {
        manualGainDB = min(24, max(-24, value))
        applyPlaybackGain()
    }

    // MARK: - 匯出

    /// 匯出檔的建議檔名（不含副檔名）。
    var suggestedExportName: String {
        guard let track else { return "QXfc" }
        var name = track.url.deletingPathExtension().lastPathComponent
        if isTrimmed { name += "_trim" }
        switch gainChoice {
        case .none: break
        case .manual: if manualGainDB != 0 { name += "_gain" }
        case .loudness, .peak: name += "_norm"
        }
        return name
    }

    /// 以建議的檔名直接匯出到工作空間（沒有工作空間時存在來源旁邊），同名時自動加序號。
    func exportQuick() {
        guard !isExporting else { return }
        pendingInput?.endEditing(commit: true)
        guard track != nil, let directory = exportDirectory else {
            show(Toast(message: String(localized: "Open an audio file first"), isError: true))
            return
        }
        let destination = FileNaming.uniqueURL(
            in: directory, baseName: suggestedExportName, fileExtension: resolvedFormat.fileExtension)
        runExport(to: destination)
    }

    /// 開啟存檔對話框，自己決定檔名與位置。
    func exportAs() {
        guard !isExporting else { return }
        pendingInput?.endEditing(commit: true)
        guard let track else {
            show(Toast(message: String(localized: "Open an audio file first"), isError: true))
            return
        }
        let format = resolvedFormat
        let panel = NSSavePanel()
        panel.title = String(localized: "Save As")
        panel.nameFieldStringValue = suggestedExportName + "." + format.fileExtension
        panel.directoryURL = exportDirectory
        if let type = UTType(filenameExtension: format.fileExtension) {
            panel.allowedContentTypes = [type]
        }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        // 永不覆寫原始檔。
        if FileNaming.isSameFile(destination, track.url) || FileNaming.isSameFile(destination, track.source.readURL) {
            show(Toast(message: String(localized: "The original file can’t be overwritten. Choose another name."), isError: true))
            return
        }
        runExport(to: destination)
    }

    private func runExport(to destination: URL) {
        guard let track, !isExporting else { return }
        let readURL = track.source.readURL
        let info = track.info
        let format = resolvedFormat
        let range = selectionRange
        let trimmed = isTrimmed
        let mode = gainMode
        let ceiling = peakCeiling
        let knownLoudness = trimmed ? nil : track.loudness
        let layout = Exporter.pcmLayout(for: format, info: info)
        let fade = fadeEnabled ? AppState.fadeMilliseconds : 0
        let baseOptions = ExportOptions(
            range: trimmed ? range : nil,
            fadeInMs: trimStart > 0 ? fade : 0,
            fadeOutMs: trimEnd < info.frameCount ? fade : 0,
            format: format,
            bitrateKbps: bitrate,
            pcmBitDepth: layout.bitDepth,
            pcmFloat: layout.isFloat)
        // 先寫到同資料夾的暫存檔，成功後才換成正式檔名。
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".qxfc-\(UUID().uuidString).\(format.fileExtension)")

        isExporting = true
        exportProgress = 0
        Task { [weak self] in
            let outcome: Result<Void, Error> = await Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    var options = baseOptions
                    if mode != .none {
                        // 以實際要輸出的範圍量響度，算出來的增益才準。
                        let loudness = try knownLoudness
                            ?? Analyzer.analyze(url: readURL, range: options.range, bucketCount: 0).loudness
                        options.gainDB = GainPlan.make(mode: mode, loudness: loudness, ceilingDB: ceiling).appliedDB
                    }
                    var lastReport = 0.0
                    try Exporter.export(from: readURL, to: temporary, options: options, progress: { value in
                        guard value - lastReport >= 0.02 || value >= 1 else { return }
                        lastReport = value
                        Task { @MainActor in self?.exportProgress = value }
                    })
                    let manager = FileManager.default
                    if manager.fileExists(atPath: destination.path) {
                        _ = try manager.replaceItemAt(destination, withItemAt: temporary)
                    } else {
                        try manager.moveItem(at: temporary, to: destination)
                    }
                    return .success(())
                } catch {
                    try? FileManager.default.removeItem(at: temporary)
                    return .failure(error)
                }
            }.value

            guard let self else { return }
            self.isExporting = false
            switch outcome {
            case .success:
                self.workspace.refresh()
                self.history.record(destination, moveToTop: true)
                let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
                self.show(Toast(message: String(localized: "Saved \(destination.lastPathComponent) (\(Format.fileSize(size)))"), fileURL: destination))
            case .failure(let error):
                self.show(Toast(message: String(localized: "Export failed: \(error.localizedDescription)"), isError: true))
            }
        }
    }

    // MARK: - 工作空間

    func copyCurrentToWorkspace() {
        guard let track else {
            show(Toast(message: String(localized: "Open an audio file first"), isError: true))
            return
        }
        copyToWorkspace(track.url)
    }

    func copyToWorkspace(_ url: URL) {
        if workspace.url == nil {
            workspace.choose()
            guard workspace.url != nil else { return }
        }
        if workspace.contains(url) {
            show(Toast(message: String(localized: "This file is already in the workspace")))
            return
        }
        do {
            let copy = try workspace.copyIn(url)
            show(Toast(message: String(localized: "Copied to workspace: \(copy.lastPathComponent)"), fileURL: copy))
        } catch {
            show(Toast(message: String(localized: "Couldn’t copy: \(error.localizedDescription)"), isError: true))
        }
    }

    func trash(_ file: WorkspaceFile) {
        if isCurrent(file.url) {
            unload()
        }
        do {
            try workspace.trash(file)
            history.refreshMissing()
        } catch {
            show(Toast(message: String(localized: "Couldn’t move to Trash: \(error.localizedDescription)"), isError: true))
        }
    }

    private func unload() {
        pendingInput?.endEditing(commit: false)
        loadGeneration += 1
        analysisTask?.cancel()
        selectionTask?.cancel()
        stopTimer()
        player.unload()
        track = nil
        trimZoom.reset(to: nil)
        isPlaying = false
        position = 0
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - 訊息

    func show(_ toast: Toast) {
        toastWork?.cancel()
        self.toast = toast
        let id = toast.id
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                if self?.toast?.id == id { self?.toast = nil }
            }
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (toast.fileURL != nil ? 6 : 3.5), execute: work)
    }

    func dismissToast() {
        toastWork?.cancel()
        toast = nil
    }

    /// 結束前把還沒寫入的資料存好。
    func prepareForTermination() {
        history.saveNow()
    }

    #if DEBUG
    /// 截圖測試用：關閉載入後的自動播放。
    func disableAutoplayForTesting() {
        autoplayOnLoad = false
    }

    /// 測試用：以整個檔案的比例設定裁切點。
    func setTrimStart(fraction: Double) {
        setTrim(frame: Int64(min(1, max(0, fraction)) * Double(frameCount)), isStart: true)
    }

    func setTrimEnd(fraction: Double) {
        setTrim(frame: Int64(min(1, max(0, fraction)) * Double(frameCount)), isStart: false)
    }
    #endif
}
