import Foundation
import Observation

/// 裁切條的縮放狀態：看得到的範圍，以及放大後重新取樣的波形。
///
/// 只影響裁切條怎麼畫，不會改變裁切點。換檔時恢復成整個檔案，不儲存。
@MainActor
@Observable
final class TrimZoom {
    fileprivate(set) var viewport = WaveformViewport() {
        didSet { if viewport != oldValue { resample() } }
    }
    /// 放大後重新取樣的波形。還沒讀好時是 nil 或上一次的範圍，缺的部分由整個檔案的波形頂著。
    private(set) var detail: WaveformTile?

    @ObservationIgnored fileprivate var drag: HandleDrag?
    /// 拖曳途中換了檔案：剩下的拖曳動作屬於上一個檔案，直到放開為止都不理會。
    @ObservationIgnored fileprivate var ignoresDrag = false

    @ObservationIgnored private var readURL: URL?
    @ObservationIgnored private var bars = 200.0
    @ObservationIgnored private var detailRequest: WaveformRequest?
    @ObservationIgnored private var pending: (request: WaveformRequest, task: Task<Void, Never>)?

    /// 正在拖曳的把手。
    fileprivate struct HandleDrag {
        let isStart: Bool
        /// 按下時把手的位置（點）。
        let origin: Double
        var translation = 0.0
        var width = 1.0
        var timer: Timer?
        var lastTick = Date()
    }

    /// 換檔或卸載（nil）。
    func reset(to source: AudioSource?) {
        if drag != nil { ignoresDrag = true }
        stopDrag()
        pending?.task.cancel()
        pending = nil
        detail = nil
        detailRequest = nil
        readURL = source?.readURL
        viewport = WaveformViewport(frameCount: source?.info.frameCount ?? 0,
                                    sampleRate: source?.info.sampleRate ?? 44100)
    }

    /// 畫面上放得下幾條直條，決定重新取樣要多細。
    func setBars(_ count: Double) {
        guard count > 0, count != bars else { return }
        bars = count
        resample()
    }

    // MARK: 捲動

    func scroll(bySpans spans: Double) {
        viewport.scroll(bySpans: spans)
    }

    func scroll(toThumbX x: Double, trackWidth: Double) {
        viewport.scroll(toThumbX: x, trackWidth: trackWidth)
    }

    // MARK: 重新取樣

    /// 現有的資料不夠用時，等操作停一下再到背景讀需要的範圍。
    private func resample() {
        guard let readURL, let request = WaveformRequest(viewport: viewport, bars: bars) else {
            pending?.task.cancel()
            pending = nil
            return
        }
        if let detailRequest, detailRequest.isEnough(for: viewport, bars: bars) {
            pending?.task.cancel()
            pending = nil
            return
        }
        // 正在等或正在讀的那一份就夠用時不重來，連續捲動時才等得到結果。
        if let pending, pending.request.isEnough(for: viewport, bars: bars) { return }
        pending?.task.cancel()
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            let data = await AppState.inBackground {
                try? Analyzer.waveform(url: readURL, range: request.range, framesPerBucket: request.framesPerBucket,
                                       isCancelled: { Task.isCancelled })
            }
            // 換檔、換範圍時這個工作已經被取消，舊的結果不會套上。
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            guard let data else { return }
            self.detail = WaveformTile(data: data, request: request)
            self.detailRequest = request
        }
        pending = (request, task)
    }

    // MARK: 拖曳把手

    fileprivate func stopDrag() {
        drag?.timer?.invalidate()
        drag = nil
    }
}

// MARK: - 操作

extension AppState {
    /// 按一次按鈕或選單的縮放倍率。
    private static let trimZoomStep = 2.0

    /// 播放位置在畫面上時以它為準縮放，否則以畫面中央為準。
    private var trimZoomAnchor: Double {
        let viewport = trimZoom.viewport
        return viewport.contains(Double(position)) ? Double(position) : viewport.frame(at: 0.5)
    }

    /// 選單在編輯面板收起時也按得到。放大是要看裁切條，所以順便打開面板，和設起點、終點一樣。
    func zoomTrimIn() {
        guard track != nil else { return }
        if !showEdit { toggleEdit() }
        zoomTrim(by: Self.trimZoomStep, anchor: trimZoomAnchor)
    }

    func zoomTrimOut() {
        guard showEdit else { return }
        zoomTrim(by: 1 / Self.trimZoomStep, anchor: trimZoomAnchor)
    }

    func zoomTrimToSelection() {
        guard isTrimmed else { return }
        if !showEdit { toggleEdit() }
        trimZoom.viewport.show(selectionRange)
        applyHandleDrag()
    }

    func showWholeFileInTrim() {
        guard showEdit else { return }
        trimZoom.viewport.showWhole()
        applyHandleDrag()
    }

    /// 「放大到選取範圍」有沒有作用。
    var canZoomTrimToSelection: Bool {
        guard isTrimmed else { return false }
        var target = trimZoom.viewport
        target.show(selectionRange)
        return target != trimZoom.viewport
    }

    /// 捏合：以游標所在的時間點為準。`position` 是游標在裁切條上的比例位置。
    func pinchTrim(magnification: Double, at position: Double) {
        zoomTrim(by: max(0.1, 1 + magnification), anchor: trimZoom.viewport.frame(at: min(1, max(0, position))))
    }

    private func zoomTrim(by factor: Double, anchor: Double) {
        guard track != nil else { return }
        trimZoom.viewport.zoom(by: factor, anchor: anchor)
        applyHandleDrag()
    }

    /// 觸控板或滾輪捲動，單位是可見範圍的寬度。
    func scrollTrim(bySpans spans: Double) {
        trimZoom.scroll(bySpans: spans)
        applyHandleDrag()
    }

    /// 點擊或拖曳裁切條上的播放位置。
    func seekInTrim(position: Double, scrubbing: Bool) {
        guard frameCount > 0 else { return }
        seek(toFrame: Int64(trimZoom.viewport.frame(at: min(1, max(0, position)))), scrubbing: scrubbing)
    }

    /// 裁切點改到畫面外時，保持縮放倍率把它捲進來。
    func revealTrimPoint(isStart: Bool) {
        trimZoom.viewport.reveal(Double(isStart ? trimStart : trimEnd))
    }

    // MARK: 拖曳把手

    /// `translation` 是從按下的地方算起的水平位移，`width` 是波形的寬度，單位都是點。
    func dragTrimHandle(isStart: Bool, translation: Double, width: Double) {
        guard track != nil, !trimZoom.ignoresDrag, width > 0 else { return }
        if trimZoom.drag == nil {
            let frame = Double(isStart ? trimStart : trimEnd)
            trimZoom.drag = .init(isStart: isStart, origin: trimZoom.viewport.position(of: frame) * width)
        }
        trimZoom.drag?.translation = translation
        trimZoom.drag?.width = width
        applyHandleDrag()
        updateEdgeScrolling()
    }

    func endTrimDrag() {
        trimZoom.stopDrag()
        trimZoom.ignoresDrag = false
    }

    /// 把裁切點移到把手現在的位置。回傳 false 表示被夾住，沒有跟到。
    @discardableResult
    private func applyHandleDrag() -> Bool {
        guard let drag = trimZoom.drag else { return true }
        // 把手不離開畫面，拖得再遠也是停在邊緣。
        let x = min(max(0, drag.origin + drag.translation), drag.width)
        let frame = Int64(trimZoom.viewport.frame(at: x / drag.width).rounded())
        setTrim(frame: frame, isStart: drag.isStart)
        return (drag.isStart ? trimStart : trimEnd) == frame
    }

    private var edgeScrollSpeed: Double {
        guard let drag = trimZoom.drag, !trimZoom.viewport.isWhole else { return 0 }
        return WaveformViewport.edgeScrollSpeed(x: drag.origin + drag.translation, translation: drag.translation,
                                                width: drag.width)
    }

    /// 把手停在邊緣時，手不動也要繼續捲，所以用計時器。
    private func updateEdgeScrolling() {
        guard edgeScrollSpeed != 0 else {
            trimZoom.drag?.timer?.invalidate()
            trimZoom.drag?.timer = nil
            return
        }
        guard trimZoom.drag?.timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.edgeScrollTick() }
        }
        trimZoom.drag?.lastTick = Date()
        trimZoom.drag?.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func edgeScrollTick() {
        guard let drag = trimZoom.drag else { return }
        let now = Date()
        let elapsed = min(0.1, now.timeIntervalSince(drag.lastTick))
        trimZoom.drag?.lastTick = now
        let before = trimZoom.viewport
        trimZoom.viewport.scroll(bySpans: edgeScrollSpeed * elapsed)
        // 碰到另一個把手就不再捲，否則把手會被留在後面。
        if !applyHandleDrag() { trimZoom.viewport = before }
    }
}
