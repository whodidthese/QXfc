import AVFoundation

/// 播放引擎。以 `AVAudioEngine` 直接從檔案排程播放，支援跳轉、區段播放與無縫循環。
///
/// 所有方法都要在主執行緒呼叫。
final class PlayerEngine {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    /// 沒有頻段的等化器，只用它的整體增益來放大或衰減（可超過 0 dB）。
    private let gainUnit = AVAudioUnitEQ(numberOfBands: 0)

    private var file: AVAudioFile?
    private var connectedFormat: AVAudioFormat?

    /// 已排程的區段：在播放節點時間軸上的起點，對應到檔案裡的位置與長度。
    private struct Segment {
        var playerStart: Int64
        var fileStart: Int64
        var length: Int64
    }
    private var segments: [Segment] = []
    /// 尚未被播放節點讀完的區段數。
    private var pending = 0
    /// 每次停止或跳轉就加一，讓過期的回呼失效。
    private var generation = 0
    /// 暫停或停止時的位置。
    private var restFrame: Int64 = 0
    /// 播放中最後一次算出來的位置；引擎被系統停掉、暫時算不出位置時用它。
    private var lastKnownFrame: Int64 = 0

    private(set) var isPlaying = false
    private(set) var length: Int64 = 0
    private(set) var sampleRate: Double = 44100

    /// 循環播放。
    var loop = false
    /// 限定播放範圍（裁切選取）；nil 表示整個檔案。
    var playRange: Range<Int64>?
    /// 播放到結尾（非循環）時呼叫。
    var onFinished: (() -> Void)?

    var volume: Float = 1 {
        didSet { engine.mainMixerNode.outputVolume = volume }
    }

    /// 播放增益（dB），用於等響度試聽與預覽音量調整。
    var gainDB: Float = 0 {
        didSet { gainUnit.globalGain = max(-96, min(24, gainDB)) }
    }

    init() {
        engine.attach(node)
        engine.attach(gainUnit)
        NotificationCenter.default.addObserver(
            self, selector: #selector(configurationChanged),
            name: .AVAudioEngineConfigurationChange, object: engine)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - 載入

    func load(_ newFile: AVAudioFile) {
        stop()
        file = newFile
        length = newFile.length
        sampleRate = newFile.processingFormat.sampleRate
        playRange = nil
        restFrame = 0
        connect(format: newFile.processingFormat)
    }

    func unload() {
        stop()
        file = nil
        length = 0
        restFrame = 0
    }

    private func connect(format: AVAudioFormat) {
        if let connectedFormat, connectedFormat == format { return }
        engine.stop()
        engine.disconnectNodeOutput(node)
        engine.disconnectNodeOutput(gainUnit)
        engine.connect(node, to: gainUnit, format: format)
        engine.connect(gainUnit, to: engine.mainMixerNode, format: format)
        connectedFormat = format
        engine.mainMixerNode.outputVolume = volume
    }

    @objc private func configurationChanged() {
        // 輸出裝置改變（例如插拔耳機）時引擎會停下來，從目前位置接著播。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isPlaying else { return }
            let frame = self.lastKnownFrame
            self.haltNode()
            self.restFrame = frame
            self.play()
        }
    }

    // MARK: - 播放控制

    /// 目前的播放位置（檔案裡的取樣點）。
    var currentFrame: Int64 {
        guard isPlaying else { return restFrame }
        guard let renderTime = node.lastRenderTime,
              let playerTime = node.playerTime(forNodeTime: renderTime),
              let first = segments.first
        else { return lastKnownFrame }
        let t = playerTime.sampleTime
        var frame = first.fileStart
        for segment in segments.reversed() where t >= segment.playerStart {
            frame = segment.fileStart + min(t - segment.playerStart, segment.length)
            break
        }
        lastKnownFrame = frame
        return frame
    }

    /// 已經播完所有排程的區段。
    private var reachedEnd: Bool {
        guard isPlaying, let last = segments.last,
              let renderTime = node.lastRenderTime,
              let playerTime = node.playerTime(forNodeTime: renderTime)
        else { return false }
        return pending == 0 && playerTime.sampleTime >= last.playerStart + last.length
    }

    /// 起點與終點的邊界。從選取範圍之後開始播放時，播到檔案結尾為止。
    private func bounds(startingAt frame: Int64) -> (start: Int64, end: Int64) {
        guard let range = playRange, !range.isEmpty else { return (0, length) }
        let lower = max(0, range.lowerBound)
        let upper = min(length, range.upperBound)
        if frame >= upper { return (lower, length) }
        return (lower, upper)
    }

    func play() {
        guard let file, length > 0, !isPlaying else { return }
        var start = max(0, min(restFrame, length))
        var limits = bounds(startingAt: start)
        if start >= limits.end {
            // 停在結尾時，從頭（或選取範圍的起點）重新播放。
            start = limits.start
            limits = bounds(startingAt: start)
        }
        guard limits.end > start else { return }

        do {
            if !engine.isRunning { try engine.start() }
        } catch {
            return
        }
        generation += 1
        segments = []
        pending = 0
        schedule(file: file, from: start, to: limits.end)
        if loop { scheduleLoopIterations(file: file) }
        lastKnownFrame = start
        node.play()
        isPlaying = true
    }

    /// 播放中切換循環。開啟時直接補排下一輪；關閉時要取消已排好的下一輪，所以從目前位置重排。
    func loopChanged() {
        guard isPlaying, let file else { return }
        if loop {
            scheduleLoopIterations(file: file)
        } else {
            rescheduleFromCurrentPosition()
        }
    }

    func pause() {
        guard isPlaying else { return }
        let frame = currentFrame
        haltNode()
        restFrame = frame
    }

    func stop() {
        haltNode()
        restFrame = playRange?.lowerBound ?? 0
    }

    func toggle() {
        isPlaying ? pause() : play()
    }

    func seek(to frame: Int64) {
        let target = max(0, min(frame, length))
        let wasPlaying = isPlaying
        haltNode()
        restFrame = target
        if wasPlaying { play() }
    }

    /// 循環設定或播放範圍在播放中改變時，從目前位置重新排程。
    func rescheduleFromCurrentPosition() {
        guard isPlaying else { return }
        let frame = currentFrame
        haltNode()
        let limits = bounds(startingAt: frame)
        restFrame = (frame < limits.start || frame >= limits.end) ? limits.start : frame
        play()
    }

    /// 定時呼叫（播放中）。播完時收尾並通知。
    func poll() {
        guard reachedEnd else { return }
        let end = segments.last.map { $0.fileStart + $0.length } ?? length
        haltNode()
        restFrame = end
        onFinished?()
    }

    private func haltNode() {
        generation += 1
        node.stop()
        segments = []
        pending = 0
        isPlaying = false
    }

    // MARK: - 排程

    private func schedule(file: AVAudioFile, from start: Int64, to end: Int64) {
        let frames = end - start
        guard frames > 0 else { return }
        let playerStart = segments.last.map { $0.playerStart + $0.length } ?? 0
        segments.append(Segment(playerStart: playerStart, fileStart: start, length: frames))
        pending += 1
        let token = generation
        node.scheduleSegment(
            file, startingFrame: start, frameCount: AVAudioFrameCount(frames), at: nil,
            completionCallbackType: .dataConsumed
        ) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                self.pending -= 1
                if self.loop, let file = self.file {
                    self.scheduleLoopIterations(file: file)
                }
                // 位置對照只需要最近的幾段，避免長時間循環時無限累積。
                if self.segments.count > 64 {
                    self.segments.removeFirst(self.segments.count - 64)
                }
            }
        }
    }

    /// 循環時預先多排兩輪，讓接點沒有空隙。
    private func scheduleLoopIterations(file: AVAudioFile) {
        let lower = max(0, playRange?.lowerBound ?? 0)
        let upper = min(length, playRange?.upperBound ?? length)
        guard upper > lower else { return }
        while pending < 3 {
            schedule(file: file, from: lower, to: upper)
        }
    }
}
