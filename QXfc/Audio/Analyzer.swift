import AVFoundation
import Accelerate

/// 畫波形用的資料：把整個檔案切成固定數量的格子，每格記峰值與均方根。
struct WaveformData: Equatable {
    /// 每格的峰值（0…1，取各聲道最大者）。
    var peaks: [Float]
    /// 每格的均方根（0…1，各聲道平均）。
    var rms: [Float]
    var count: Int { peaks.count }

    static let empty = WaveformData(peaks: [], rms: [])
}

struct AnalysisResult {
    var waveform: WaveformData
    var loudness: LoudnessResult
}

enum Analyzer {
    /// 讀一遍檔案，同時算出波形與響度。
    ///
    /// - Parameters:
    ///   - range: 只分析這個範圍（以來源的取樣點計）；nil 表示整個檔案。
    ///   - bucketCount: 波形的格數；0 表示不需要波形。
    ///   - isCancelled: 回傳 true 時中止並丟出 `CancellationError`。
    static func analyze(
        url: URL,
        range: Range<AVAudioFramePosition>? = nil,
        bucketCount: Int = 2000,
        isCancelled: () -> Bool = { false }
    ) throws -> AnalysisResult {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        let whole: Range<AVAudioFramePosition> = 0..<file.length
        let span = (range ?? whole).clamped(to: whole)
        let total = Int64(span.count)

        let meter = LoudnessMeter(sampleRate: format.sampleRate, channels: channels)
        let buckets = total > 0 ? min(bucketCount, Int(min(total, Int64(Int.max)))) : 0
        var peaks = [Float](repeating: 0, count: buckets)
        var squares = [Double](repeating: 0, count: buckets)
        var counts = [Int](repeating: 0, count: buckets)

        let chunk: AVAudioFrameCount = 65536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
            throw AudioLoadError.unsupported(url)
        }
        file.framePosition = span.lowerBound
        var done: Int64 = 0

        while done < total {
            if isCancelled() { throw CancellationError() }
            let want = AVAudioFrameCount(min(Int64(chunk), total - done))
            try file.read(into: buffer, frameCount: want)
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            meter.process(buffer)

            if buckets > 0, let data = buffer.floatChannelData {
                // 這一段跨到哪些格子，就逐格算峰值與平方和。
                var index = 0
                while index < n {
                    let frame = done + Int64(index)
                    let bucket = Int(frame * Int64(buckets) / total)
                    let bucketEnd = (Int64(bucket + 1) * total + Int64(buckets) - 1) / Int64(buckets)
                    let length = max(1, min(n - index, Int(bucketEnd - frame)))
                    for c in 0..<channels {
                        var peak: Float = 0
                        vDSP_maxmgv(data[c] + index, 1, &peak, vDSP_Length(length))
                        if peak > peaks[bucket] { peaks[bucket] = peak }
                        var sum: Float = 0
                        vDSP_svesq(data[c] + index, 1, &sum, vDSP_Length(length))
                        squares[bucket] += Double(sum)
                    }
                    counts[bucket] += length * channels
                    index += length
                }
            }
            done += Int64(n)
        }

        let rms: [Float] = (0..<buckets).map { i in
            counts[i] > 0 ? Float((squares[i] / Double(counts[i])).squareRoot()) : 0
        }
        return AnalysisResult(
            waveform: WaveformData(peaks: peaks, rms: rms),
            loudness: meter.finish()
        )
    }

    /// 只算一段範圍的波形，不量響度。裁切條放大後重新取樣用。
    ///
    /// 第 n 格是範圍起點之後的第 n 個 `framesPerBucket`；最後一格可能比較短。
    /// - Parameter isCancelled: 回傳 true 時中止並丟出 `CancellationError`。
    static func waveform(
        url: URL,
        range: Range<AVAudioFramePosition>,
        framesPerBucket: Int64,
        isCancelled: () -> Bool = { false }
    ) throws -> WaveformData {
        if isCancelled() { throw CancellationError() }
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        let span = range.clamped(to: 0..<file.length)
        let total = Int64(span.count)
        let width = max(1, framesPerBucket)
        let buckets = Int((total + width - 1) / width)
        var peaks = [Float](repeating: 0, count: buckets)
        var squares = [Double](repeating: 0, count: buckets)
        var counts = [Int](repeating: 0, count: buckets)

        let chunk: AVAudioFrameCount = 65536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
            throw AudioLoadError.unsupported(url)
        }
        file.framePosition = span.lowerBound
        var done: Int64 = 0

        while done < total {
            if isCancelled() { throw CancellationError() }
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(Int64(chunk), total - done)))
            let n = Int(buffer.frameLength)
            guard n > 0, let data = buffer.floatChannelData else { break }
            var index = 0
            while index < n {
                let frame = done + Int64(index)
                let bucket = Int(frame / width)
                let length = min(n - index, Int(Int64(bucket + 1) * width - frame))
                for c in 0..<channels {
                    var peak: Float = 0
                    vDSP_maxmgv(data[c] + index, 1, &peak, vDSP_Length(length))
                    peaks[bucket] = max(peaks[bucket], peak)
                    var sum: Float = 0
                    vDSP_svesq(data[c] + index, 1, &sum, vDSP_Length(length))
                    squares[bucket] += Double(sum)
                }
                counts[bucket] += length * channels
                index += length
            }
            done += Int64(n)
        }
        let rms: [Float] = (0..<buckets).map { i in
            counts[i] > 0 ? Float((squares[i] / Double(counts[i])).squareRoot()) : 0
        }
        return WaveformData(peaks: peaks, rms: rms)
    }
}
