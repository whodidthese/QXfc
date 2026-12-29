import Foundation

/// 裁切條目前看得到的範圍，單位是來源的取樣點。
///
/// 只有計算，不碰畫面與檔案。範圍永遠夾在檔案內，最窄到 `minimumSeconds`（檔案更短時就是整個檔案）。
/// 用 `Double` 存：2^53 以內的取樣點都能精確表示，捲動的量小於一個取樣點時也不會被捨去。
struct WaveformViewport: Equatable {
    static let minimumSeconds = 0.05

    /// 整個檔案的長度。
    let total: Double
    /// 可見範圍最窄的長度。
    let minimumSpan: Double
    private(set) var start: Double
    private(set) var span: Double

    init(frameCount: Int64 = 0, sampleRate: Double = 44100) {
        total = max(0, Double(frameCount))
        minimumSpan = min(total, max(1, (sampleRate * Self.minimumSeconds).rounded()))
        start = 0
        span = total
    }

    var end: Double { start + span }
    /// 沒有放大，看到的是整個檔案。
    var isWhole: Bool { span >= total }
    var isAtMaximumZoom: Bool { span <= minimumSpan }

    /// 取樣點在畫面上的比例位置：0 是左緣、1 是右緣，看不到的會超出這個範圍。
    func position(of frame: Double) -> Double {
        span > 0 ? (frame - start) / span : 0
    }

    /// 畫面上的比例位置對應的取樣點。
    func frame(at position: Double) -> Double {
        start + position * span
    }

    /// 取樣點看不看得到。邊緣容許半個取樣點，不受浮點誤差影響。
    func contains(_ frame: Double) -> Bool {
        frame >= start - 0.5 && frame <= end + 0.5
    }

    // MARK: 縮放

    /// 放大 `factor` 倍（小於 1 是縮小），`anchor` 這個取樣點在畫面上的位置不動。
    mutating func zoom(by factor: Double, anchor: Double) {
        guard factor > 0, factor.isFinite, total > 0 else { return }
        let fixed = min(max(0, position(of: anchor)), 1)
        let target = min(max(start, anchor), end)
        setSpan(span / factor, start: { target - fixed * $0 })
    }

    /// 把一段範圍放在正中央，兩側各留一點空白。
    mutating func show(_ range: Range<Int64>) {
        let length = Double(range.upperBound - range.lowerBound)
        let middle = Double(range.lowerBound) + length / 2
        setSpan(length * 1.2, start: { middle - $0 / 2 })
    }

    mutating func showWhole() {
        start = 0
        span = total
    }

    private mutating func setSpan(_ wanted: Double, start newStart: (Double) -> Double) {
        span = min(max(minimumSpan, wanted), total)
        scroll(toStart: newStart(span))
    }

    // MARK: 捲動

    mutating func scroll(toStart newStart: Double) {
        start = min(max(0, newStart), total - span)
    }

    /// 捲動的量以可見範圍的寬度為單位，正的往後。
    mutating func scroll(bySpans spans: Double) {
        scroll(toStart: start + spans * span)
    }

    /// 取樣點不在畫面上時，不改縮放倍率，把它捲到中央。
    mutating func reveal(_ frame: Double) {
        guard !contains(frame) else { return }
        scroll(toStart: frame - span / 2)
    }

    // MARK: 捲動指示條

    /// 指示條上滑塊的位置與寬度。放得很大時滑塊仍保有 `minimumWidth`，才抓得到。
    func thumb(trackWidth: Double, minimumWidth: Double = 24) -> (x: Double, width: Double) {
        guard total > 0, !isWhole else { return (0, trackWidth) }
        let width = min(trackWidth, max(minimumWidth, trackWidth * span / total))
        return ((trackWidth - width) * start / (total - span), width)
    }

    /// 把滑塊的左緣拖到 `x`。
    mutating func scroll(toThumbX x: Double, trackWidth: Double) {
        let room = trackWidth - thumb(trackWidth: trackWidth).width
        guard room > 0 else { return }
        scroll(toStart: x / room * (total - span))
    }

    // MARK: 拖曳把手時的自動捲動

    /// 把手被拖到邊緣時的捲動速度（每秒幾個可見範圍，負的往前）。拖出邊緣越遠越快。
    ///
    /// 只在往那一側拖的時候捲動，本來就停在邊緣的把手不會一按下就跑。
    static func edgeScrollSpeed(x: Double, translation: Double, width: Double) -> Double {
        let zone = 6.0
        func speed(_ overshoot: Double) -> Double { 0.3 + 2 * min(1, overshoot / 60) }
        if x < zone, translation < 0 { return -speed(zone - x) }
        if x > width - zone, translation > 0 { return speed(x - (width - zone)) }
        return 0
    }
}

/// 要重新取樣的範圍與每格的長度。
///
/// 每格的長度是 2 的次方，範圍的起點是它的倍數，所以不論捲到哪裡，分格的邊界都落在檔案的固定位置，
/// 換上新資料時直條不會變形。
struct WaveformRequest: Equatable {
    /// 載入檔案時，整個檔案的波形有這麼多格。
    static let overviewBuckets = 2000

    let range: Range<Int64>
    let framesPerBucket: Int64

    /// 整個檔案的波形已經夠細時回傳 nil。
    init?(viewport: WaveformViewport, bars: Double) {
        guard viewport.span > 0, bars > 0, !viewport.isWhole else { return nil }
        let framesPerBar = viewport.span / bars
        let overview = max(1, viewport.total / Double(Self.overviewBuckets))
        guard overview > 1, framesPerBar < overview * 2 else { return nil }

        let exponent = max(0, Int(log2(framesPerBar / 4).rounded(.down)))
        let bucket = Int64(1) << Int64(exponent)
        // 左右各多讀半個畫面，小幅捲動時不必重讀。
        let lower = Int64(max(0, viewport.start - viewport.span / 2)) / bucket * bucket
        let upper = Int64(min(viewport.total, viewport.end + viewport.span / 2).rounded(.up))
        framesPerBucket = bucket
        range = lower..<min(Int64(viewport.total), (upper + bucket - 1) / bucket * bucket)
    }

    /// 這份資料夠不夠畫目前的畫面：每條至少兩格，而且離資料的邊緣還有一點距離。
    func isEnough(for viewport: WaveformViewport, bars: Double) -> Bool {
        let margin = viewport.span * 0.15
        return Double(range.lowerBound) <= max(0, viewport.start - margin)
            && Double(range.upperBound) >= min(viewport.total, viewport.end + margin)
            && (framesPerBucket == 1 || Double(framesPerBucket) * 2 <= viewport.span / bars)
    }
}

/// 一段波形資料與它在檔案裡的位置。
struct WaveformTile: Equatable {
    let data: WaveformData
    let start: Double
    let framesPerBucket: Double

    /// 整個檔案的波形。
    init(overview: WaveformData, total: Double) {
        data = overview
        start = 0
        framesPerBucket = total / Double(max(1, overview.count))
    }

    init(data: WaveformData, request: WaveformRequest) {
        self.data = data
        start = Double(request.range.lowerBound)
        framesPerBucket = Double(request.framesPerBucket)
    }

    /// 一段範圍的峰值與均方根。範圍沒有完全落在這份資料裡時回傳 nil。
    func level(from lower: Double, to upper: Double) -> (peak: Float, rms: Float)? {
        let first = Int(((lower - start) / framesPerBucket).rounded(.down))
        let last = max(first + 1, Int(((upper - start) / framesPerBucket).rounded(.down)))
        guard first >= 0, last <= data.count else { return nil }
        var peak: Float = 0
        var squares: Float = 0
        for index in first..<last {
            peak = max(peak, data.peaks[index])
            squares += data.rms[index] * data.rms[index]
        }
        return (peak, (squares / Float(last - first)).squareRoot())
    }
}

/// 放大時的直條。每一條對應檔案裡固定的一段，捲動時跟著內容移動，不會因為重新分格而抖動。
struct WaveformBars {
    struct Bar: Equatable {
        /// 左緣在畫面上的比例位置。最左邊的一條可能只露出一部分，會是負的。
        let position: Double
        /// 中央對應的取樣點。
        let middle: Double
        let peak: Float
        let rms: Float
    }

    /// 優先用細的資料，細的還沒讀到的地方用整個檔案的波形頂著。
    static func bars(viewport: WaveformViewport, count: Double, overview: WaveformTile?, detail: WaveformTile?) -> [Bar] {
        guard viewport.span > 0, count > 0 else { return [] }
        let framesPerBar = viewport.span / count
        let first = Int64((viewport.start / framesPerBar).rounded(.down))
        let last = Int64((min(viewport.end, viewport.total) / framesPerBar).rounded(.up))
        return (first..<max(first, last)).map { index in
            let lower = Double(index) * framesPerBar
            let upper = min(lower + framesPerBar, viewport.total)
            let level = detail?.level(from: lower, to: upper) ?? overview?.level(from: lower, to: upper) ?? (0, 0)
            return Bar(position: viewport.position(of: lower), middle: (lower + upper) / 2, peak: level.peak, rms: level.rms)
        }
    }
}
