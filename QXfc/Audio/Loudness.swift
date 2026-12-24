import AVFoundation
import Accelerate

/// 響度與峰值的量測結果。
struct LoudnessResult: Equatable, Codable {
    /// 整體響度（ITU-R BS.1770 / EBU R128，含閘門）。聲音短於 0.4 秒或全是靜音時量不出來，為 nil。
    var integratedLUFS: Double?
    /// 不經閘門、對整段聲音量的響度。短音效用這個值做等響度試聽。
    var ungatedLUFS: Double?
    /// 取樣峰值（dBFS）。
    var samplePeakDB: Double
    /// 真實峰值（dBTP，4 倍超取樣估計）。
    var truePeakDB: Double
    var duration: Double

    /// 太短，量不出標準的整體響度。
    var isTooShortForLUFS: Bool { integratedLUFS == nil }
    /// 可用的響度值：優先用整體響度，量不出來時退回不經閘門的值。
    var effectiveLUFS: Double? { integratedLUFS ?? ungatedLUFS }
}

/// 串流式的響度與峰值量測器。把檔案分段餵進 `process`，最後呼叫 `finish`。
final class LoudnessMeter {
    private let sampleRate: Double
    private let channels: Int
    private let weights: [Double]
    private let biquad: vDSP_biquad_SetupD
    private var delays: [[Double]]

    private let hop: Int
    private var hopFill = 0
    private var hopSum = 0.0
    private var hops: [Double] = []
    private var totalSum = 0.0
    private var totalFrames: Int64 = 0

    private var samplePeak: Float = 0
    private var truePeak: Float = 0
    private var history: [[Float]]

    private var doubleScratch: [Double] = []
    private var filtered: [[Double]] = []
    private var floatScratch: [Float] = []
    private var convScratch: [Float] = []

    init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = channels
        // BS.1770 的聲道權重：5.1 的環繞聲道 1.41、LFE 不計，其餘 1.0。
        if channels == 6 {
            weights = [1, 1, 1, 0, 1.41, 1.41]
        } else {
            weights = Array(repeating: 1, count: channels)
        }
        let coefficients = LoudnessMeter.kWeightingCoefficients(sampleRate: sampleRate)
        biquad = vDSP_biquad_CreateSetupD(coefficients, 2)!
        delays = Array(repeating: Array(repeating: 0, count: 2 * 2 + 2), count: channels)
        hop = max(1, Int((sampleRate * 0.1).rounded()))
        history = Array(repeating: Array(repeating: 0, count: LoudnessMeter.tapsPerPhase - 1), count: channels)
        filtered = Array(repeating: [], count: channels)
    }

    deinit {
        vDSP_biquad_DestroySetupD(biquad)
    }

    /// 餵入一段 32-bit 浮點、非交錯的音訊。
    func process(_ buffer: AVAudioPCMBuffer) {
        let n = Int(buffer.frameLength)
        guard n > 0, let data = buffer.floatChannelData else { return }
        let channelCount = min(channels, Int(buffer.format.channelCount))

        if doubleScratch.count < n { doubleScratch = Array(repeating: 0, count: n) }
        for c in 0..<channelCount where filtered[c].count < n {
            filtered[c] = Array(repeating: 0, count: n)
        }

        for c in 0..<channelCount {
            let samples = data[c]

            var peak: Float = 0
            vDSP_maxmgv(samples, 1, &peak, vDSP_Length(n))
            samplePeak = max(samplePeak, peak)
            measureTruePeak(samples, count: n, channel: c)

            // K 加權：先轉成 double 再過兩段 biquad，低頻的高通段在高取樣率下需要 double 的精度。
            vDSP_vspdp(samples, 1, &doubleScratch, 1, vDSP_Length(n))
            vDSP_biquadD(biquad, &delays[c], doubleScratch, 1, &filtered[c], 1, vDSP_Length(n))
        }

        // 以 100 ms 為單位累計能量，之後組成 400 ms、重疊 75% 的區塊。
        var offset = 0
        while offset < n {
            let piece = min(n - offset, hop - hopFill)
            var pieceSum = 0.0
            for c in 0..<channelCount where weights[c] > 0 {
                var sum = 0.0
                filtered[c].withUnsafeBufferPointer { pointer in
                    vDSP_svesqD(pointer.baseAddress! + offset, 1, &sum, vDSP_Length(piece))
                }
                pieceSum += sum * weights[c]
            }
            hopSum += pieceSum
            totalSum += pieceSum
            hopFill += piece
            offset += piece
            if hopFill == hop {
                hops.append(hopSum)
                hopSum = 0
                hopFill = 0
            }
        }
        totalFrames += Int64(n)
    }

    func finish() -> LoudnessResult {
        var integrated: Double?
        if hops.count >= 4 {
            let blockLength = Double(4 * hop)
            var blocks: [Double] = []
            blocks.reserveCapacity(hops.count - 3)
            for j in 0...(hops.count - 4) {
                blocks.append((hops[j] + hops[j + 1] + hops[j + 2] + hops[j + 3]) / blockLength)
            }
            // 絕對閘門 −70 LUFS，再以通過者的平均減 10 LU 作相對閘門。
            let absoluteGate = pow(10, (-70 + 0.691) / 10)
            let aboveAbsolute = blocks.filter { $0 > absoluteGate }
            if !aboveAbsolute.isEmpty {
                let mean = aboveAbsolute.reduce(0, +) / Double(aboveAbsolute.count)
                let relativeGate = mean * pow(10, -10.0 / 10)
                let gated = aboveAbsolute.filter { $0 > relativeGate }
                if !gated.isEmpty {
                    let gatedMean = gated.reduce(0, +) / Double(gated.count)
                    integrated = -0.691 + 10 * log10(gatedMean)
                }
            }
        }
        var ungated: Double?
        if totalFrames > 0, totalSum > 0 {
            let value = -0.691 + 10 * log10(totalSum / Double(totalFrames))
            if value > -70 { ungated = value }
        }
        return LoudnessResult(
            integratedLUFS: integrated,
            ungatedLUFS: ungated,
            samplePeakDB: LoudnessMeter.decibels(Double(samplePeak)),
            truePeakDB: LoudnessMeter.decibels(Double(max(truePeak, samplePeak))),
            duration: Double(totalFrames) / sampleRate
        )
    }

    static func decibels(_ linear: Double) -> Double {
        linear > 0 ? max(-120, 20 * log10(linear)) : -120
    }

    // MARK: - 真實峰值

    private static let oversampling = 4
    private static let tapsPerPhase = 12

    /// 4 倍超取樣用的多相濾波器（Kaiser 窗的 sinc）。每一相已反轉，可直接交給 `vDSP_conv` 做相關運算。
    private static let phaseFilters: [[Float]] = {
        let total = oversampling * tapsPerPhase
        let center = Double(total - 1) / 2
        let beta = 7.857

        func besselI0(_ x: Double) -> Double {
            var sum = 1.0
            var term = 1.0
            var k = 1.0
            while term > 1e-12 * sum {
                term *= (x / (2 * k)) * (x / (2 * k))
                sum += term
                k += 1
            }
            return sum
        }

        var prototype = [Double](repeating: 0, count: total)
        for n in 0..<total {
            let x = (Double(n) - center) / Double(oversampling)
            let sinc = abs(x) < 1e-12 ? 1 : sin(.pi * x) / (.pi * x)
            let r = (Double(n) - center) / center
            let window = besselI0(beta * (max(0, 1 - r * r)).squareRoot()) / besselI0(beta)
            prototype[n] = sinc * window
        }
        return (0..<oversampling).map { phase in
            var taps = (0..<tapsPerPhase).map { prototype[$0 * oversampling + phase] }
            let sum = taps.reduce(0, +)
            taps = taps.map { $0 / sum }
            return taps.reversed().map { Float($0) }
        }
    }()

    private func measureTruePeak(_ samples: UnsafePointer<Float>, count n: Int, channel c: Int) {
        let historyCount = LoudnessMeter.tapsPerPhase - 1
        let workCount = historyCount + n
        if floatScratch.count < workCount { floatScratch = Array(repeating: 0, count: workCount) }
        if convScratch.count < n { convScratch = Array(repeating: 0, count: n) }

        floatScratch.withUnsafeMutableBufferPointer { work in
            history[c].withUnsafeBufferPointer { past in
                work.baseAddress!.update(from: past.baseAddress!, count: historyCount)
            }
            (work.baseAddress! + historyCount).update(from: samples, count: n)

            convScratch.withUnsafeMutableBufferPointer { out in
                for filter in LoudnessMeter.phaseFilters {
                    vDSP_conv(work.baseAddress!, 1, filter, 1, out.baseAddress!, 1,
                              vDSP_Length(n), vDSP_Length(LoudnessMeter.tapsPerPhase))
                    var peak: Float = 0
                    vDSP_maxmgv(out.baseAddress!, 1, &peak, vDSP_Length(n))
                    truePeak = max(truePeak, peak)
                }
            }
            history[c].withUnsafeMutableBufferPointer { past in
                past.baseAddress!.update(from: work.baseAddress! + (workCount - historyCount), count: historyCount)
            }
        }
    }

    // MARK: - K 加權濾波器

    /// 依取樣率計算 K 加權的兩段 biquad 係數（高架濾波 + 高通），格式為 vDSP 的 b0 b1 b2 a1 a2。
    static func kWeightingCoefficients(sampleRate fs: Double) -> [Double] {
        // 第一段：高架濾波，模擬頭部對高頻的增益。
        var f0 = 1681.974450955533
        let gain = 3.999843853973347
        var q = 0.7071752369554196
        var k = tan(.pi * f0 / fs)
        let vh = pow(10, gain / 20)
        let vb = pow(vh, 0.4996667741545416)
        var a0 = 1 + k / q + k * k
        let shelf = [
            (vh + vb * k / q + k * k) / a0,
            2 * (k * k - vh) / a0,
            (vh - vb * k / q + k * k) / a0,
            2 * (k * k - 1) / a0,
            (1 - k / q + k * k) / a0,
        ]
        // 第二段：高通，濾掉極低頻。
        f0 = 38.13547087602444
        q = 0.5003270373238773
        k = tan(.pi * f0 / fs)
        a0 = 1 + k / q + k * k
        let highpass = [
            1.0, -2.0, 1.0,
            2 * (k * k - 1) / a0,
            (1 - k / q + k * k) / a0,
        ]
        return shelf + highpass
    }
}

// MARK: - 增益規劃

/// 音量調整的方式。
enum GainMode: Equatable {
    case none
    /// 對齊到指定的響度（LUFS）。
    case loudness(target: Double)
    /// 把峰值拉到指定的高度（dB）。
    case peak(target: Double)
    /// 直接加減指定的 dB。
    case manual(db: Double)
}

/// 依量測結果算出來、實際要套用的增益。
struct GainPlan: Equatable {
    /// 達到目標所需的增益。
    var requestedDB: Double
    /// 實際套用的增益。為了不爆音，可能比 `requestedDB` 小。
    var appliedDB: Double
    /// 因為峰值上限而沒有拉滿。
    var limitedByPeak: Bool
    /// 原本要對齊響度，但聲音太短量不出 LUFS，改用峰值對齊。
    var usedPeakFallback: Bool
    /// 套用後預估的響度。
    var resultingLUFS: Double?
    /// 套用後預估的真實峰值。
    var resultingPeakDB: Double
    /// 套用後峰值會超過 0 dB（只有手動增益會發生）。
    var willClip: Bool { resultingPeakDB > 0.0001 }

    static func make(mode: GainMode, loudness: LoudnessResult, ceilingDB: Double = -1) -> GainPlan {
        let headroom = ceilingDB - loudness.truePeakDB
        var requested = 0.0
        var applied = 0.0
        var limited = false
        var fallback = false

        /// 往上拉時不超過峰值上限；往下調不受限制。
        func capped(_ gain: Double) -> Double {
            guard gain > 0 else { return gain }
            let cap = max(0, headroom)
            if gain > cap + 0.005 { limited = true }
            return min(gain, cap)
        }

        switch mode {
        case .none:
            break
        case .loudness(let target):
            if let lufs = loudness.integratedLUFS {
                requested = target - lufs
                applied = capped(requested)
            } else {
                fallback = true
                requested = headroom
                applied = headroom
            }
        case .peak(let target):
            requested = target - loudness.truePeakDB
            applied = requested
        case .manual(let db):
            requested = db
            applied = db
        }
        return GainPlan(
            requestedDB: requested,
            appliedDB: applied,
            limitedByPeak: limited,
            usedPeakFallback: fallback,
            resultingLUFS: loudness.effectiveLUFS.map { $0 + applied },
            resultingPeakDB: loudness.truePeakDB + applied
        )
    }
}
