import AVFoundation
import XCTest

final class LoudnessTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = TestAudio.temporaryDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// 1 kHz、−20 dBFS 的立體聲正弦波，依 BS.1770 應量到 −20 LUFS。
    func testStereoSineMeasuresItsPeakLevel() throws {
        let url = directory.appendingPathComponent("stereo.wav")
        try TestAudio.writeWAV(to: url, seconds: 5, bitDepth: 24,
                               generator: TestAudio.sine(frequency: 1000, amplitude: 0.1, sampleRate: 48000))
        let result = try Analyzer.analyze(url: url).loudness
        XCTAssertEqual(try XCTUnwrap(result.integratedLUFS), -20.0, accuracy: 0.1)
        XCTAssertEqual(result.samplePeakDB, -20.0, accuracy: 0.05)
        XCTAssertEqual(result.truePeakDB, -20.0, accuracy: 0.1)
        XCTAssertEqual(result.duration, 5.0, accuracy: 0.001)
    }

    /// 單聲道檔只算一個聲道，比同樣音量的立體聲低 3.01 LU。
    func testMonoSineIsThreeLUBelowStereo() throws {
        let url = directory.appendingPathComponent("mono.wav")
        try TestAudio.writeWAV(to: url, channels: 1, seconds: 5, bitDepth: 24,
                               generator: TestAudio.sine(frequency: 1000, amplitude: 0.1, sampleRate: 48000))
        let result = try Analyzer.analyze(url: url).loudness
        XCTAssertEqual(try XCTUnwrap(result.integratedLUFS), -23.01, accuracy: 0.1)
    }

    /// K 加權濾波器的係數要隨取樣率調整，44.1 kHz 與 96 kHz 都應量到相同的值。
    func testLoudnessIsIndependentOfSampleRate() throws {
        for rate in [44100.0, 96000.0] {
            let url = directory.appendingPathComponent("rate-\(Int(rate)).wav")
            try TestAudio.writeWAV(to: url, sampleRate: rate, seconds: 4, bitDepth: 24,
                                   generator: TestAudio.sine(frequency: 1000, amplitude: 0.1, sampleRate: rate))
            let result = try Analyzer.analyze(url: url).loudness
            XCTAssertEqual(try XCTUnwrap(result.integratedLUFS), -20.0, accuracy: 0.1, "取樣率 \(rate)")
        }
    }

    /// 短於 0.4 秒量不出整體響度，但仍有不經閘門的估計值。
    func testShortClipHasNoIntegratedLoudness() throws {
        let url = directory.appendingPathComponent("short.wav")
        try TestAudio.writeWAV(to: url, seconds: 0.25, bitDepth: 24,
                               generator: TestAudio.sine(frequency: 1000, amplitude: 0.1, sampleRate: 48000))
        let result = try Analyzer.analyze(url: url).loudness
        XCTAssertNil(result.integratedLUFS)
        XCTAssertTrue(result.isTooShortForLUFS)
        XCTAssertEqual(try XCTUnwrap(result.ungatedLUFS), -20.0, accuracy: 0.3)
    }

    /// 相對閘門：一半時間靜音時，整體響度仍應接近有聲音那一半的響度。
    func testGatingIgnoresSilence() throws {
        let url = directory.appendingPathComponent("gated.wav")
        let rate = 48000.0
        try TestAudio.writeWAV(to: url, seconds: 10, bitDepth: 24) { _, i in
            i < Int(rate * 5) ? Float(0.1 * sin(2 * .pi * 1000 * Double(i) / rate)) : 0
        }
        let result = try Analyzer.analyze(url: url).loudness
        XCTAssertEqual(try XCTUnwrap(result.integratedLUFS), -20.0, accuracy: 0.2)
        // 不經閘門的值會被靜音拉低約 3 dB。
        XCTAssertEqual(try XCTUnwrap(result.ungatedLUFS), -23.0, accuracy: 0.2)
    }

    /// 取樣率四分之一的正弦波，取樣點剛好落在峰值兩側，取樣峰值比真實峰值低 3 dB。
    func testTruePeakFindsInterSamplePeak() throws {
        let url = directory.appendingPathComponent("intersample.wav")
        let rate = 48000.0
        try TestAudio.writeWAV(to: url, seconds: 1, bitDepth: 32, isFloat: true,
                               generator: TestAudio.sine(frequency: rate / 4, amplitude: 0.5, sampleRate: rate, phase: .pi / 4))
        let result = try Analyzer.analyze(url: url).loudness
        XCTAssertEqual(result.samplePeakDB, 20 * log10(0.5 * 0.7071), accuracy: 0.05)
        XCTAssertEqual(result.truePeakDB, 20 * log10(0.5), accuracy: 0.3)
    }

    func testSilenceHasNoLoudness() throws {
        let url = directory.appendingPathComponent("silence.wav")
        try TestAudio.writeWAV(to: url, seconds: 2) { _, _ in 0 }
        let result = try Analyzer.analyze(url: url).loudness
        XCTAssertNil(result.integratedLUFS)
        XCTAssertNil(result.ungatedLUFS)
        XCTAssertEqual(result.samplePeakDB, -120)
    }

    /// 只分析指定範圍時，結果應等於那一段的響度。
    func testAnalyzingARange() throws {
        let url = directory.appendingPathComponent("range.wav")
        let rate = 48000.0
        // 前 3 秒 −20 dBFS，後 3 秒 −30 dBFS。
        try TestAudio.writeWAV(to: url, seconds: 6, bitDepth: 24) { _, i in
            let amplitude = i < Int(rate * 3) ? 0.1 : 0.0316228
            return Float(amplitude * sin(2 * .pi * 1000 * Double(i) / rate))
        }
        let tail = try Analyzer.analyze(url: url, range: Int64(rate * 3.5)..<Int64(rate * 6), bucketCount: 0)
        XCTAssertEqual(try XCTUnwrap(tail.loudness.integratedLUFS), -30.0, accuracy: 0.15)
        XCTAssertEqual(tail.loudness.duration, 2.5, accuracy: 0.001)
        XCTAssertEqual(tail.waveform.count, 0)
    }

    // MARK: - 波形

    func testWaveformBuckets() throws {
        let url = directory.appendingPathComponent("wave.wav")
        let rate = 48000.0
        // 前半段振幅 0.5，後半段振幅 0.25。
        try TestAudio.writeWAV(to: url, seconds: 2, bitDepth: 24) { _, i in
            let amplitude = i < Int(rate) ? 0.5 : 0.25
            return Float(amplitude * sin(2 * .pi * 440 * Double(i) / rate))
        }
        let waveform = try Analyzer.analyze(url: url, bucketCount: 100).waveform
        XCTAssertEqual(waveform.count, 100)
        XCTAssertEqual(waveform.peaks[10], 0.5, accuracy: 0.01)
        XCTAssertEqual(waveform.peaks[90], 0.25, accuracy: 0.01)
        XCTAssertEqual(waveform.rms[10], 0.5 / Float(2).squareRoot(), accuracy: 0.01)
    }

    func testWaveformNeverHasMoreBucketsThanFrames() throws {
        let url = directory.appendingPathComponent("tiny.wav")
        try TestAudio.writeWAV(to: url, seconds: 0.001) { _, _ in 0.3 }
        let frames = Int(try AVAudioFile(forReading: url).length)
        XCTAssertLessThan(frames, 100)
        let waveform = try Analyzer.analyze(url: url, bucketCount: 2000).waveform
        XCTAssertEqual(waveform.count, frames)
        XCTAssertTrue(waveform.peaks.allSatisfy { abs($0 - 0.3) < 0.01 })
    }

    // MARK: - 增益規劃

    private func loudness(lufs: Double?, peak: Double) -> LoudnessResult {
        LoudnessResult(integratedLUFS: lufs, ungatedLUFS: lufs ?? -18, samplePeakDB: peak, truePeakDB: peak, duration: 3)
    }

    func testLoudnessGainWithinHeadroom() {
        let plan = GainPlan.make(mode: .loudness(target: -14), loudness: loudness(lufs: -20, peak: -10))
        XCTAssertEqual(plan.appliedDB, 6, accuracy: 0.001)
        XCTAssertFalse(plan.limitedByPeak)
        XCTAssertEqual(try XCTUnwrap(plan.resultingLUFS), -14, accuracy: 0.001)
        XCTAssertEqual(plan.resultingPeakDB, -4, accuracy: 0.001)
    }

    func testLoudnessGainIsCappedByPeakCeiling() {
        let plan = GainPlan.make(mode: .loudness(target: -14), loudness: loudness(lufs: -20, peak: -3))
        XCTAssertEqual(plan.requestedDB, 6, accuracy: 0.001)
        XCTAssertEqual(plan.appliedDB, 2, accuracy: 0.001)
        XCTAssertTrue(plan.limitedByPeak)
        XCTAssertEqual(try XCTUnwrap(plan.resultingLUFS), -18, accuracy: 0.001)
        XCTAssertEqual(plan.resultingPeakDB, -1, accuracy: 0.001)
    }

    func testLoudnessGainNeverBoostsWhenPeakIsAlreadyAboveCeiling() {
        let plan = GainPlan.make(mode: .loudness(target: -14), loudness: loudness(lufs: -20, peak: -0.2))
        XCTAssertEqual(plan.appliedDB, 0, accuracy: 0.001)
        XCTAssertTrue(plan.limitedByPeak)
    }

    func testLoudnessAttenuationIsNotLimited() {
        let plan = GainPlan.make(mode: .loudness(target: -23), loudness: loudness(lufs: -10, peak: -0.1))
        XCTAssertEqual(plan.appliedDB, -13, accuracy: 0.001)
        XCTAssertFalse(plan.limitedByPeak)
    }

    func testShortClipFallsBackToPeak() {
        let plan = GainPlan.make(mode: .loudness(target: -14), loudness: loudness(lufs: nil, peak: -9))
        XCTAssertTrue(plan.usedPeakFallback)
        XCTAssertEqual(plan.appliedDB, 8, accuracy: 0.001)
        XCTAssertEqual(plan.resultingPeakDB, -1, accuracy: 0.001)
    }

    func testPeakAndManualModes() {
        let peak = GainPlan.make(mode: .peak(target: -1), loudness: loudness(lufs: -20, peak: -6))
        XCTAssertEqual(peak.appliedDB, 5, accuracy: 0.001)
        XCTAssertFalse(peak.willClip)

        let manual = GainPlan.make(mode: .manual(db: 9), loudness: loudness(lufs: -20, peak: -6))
        XCTAssertEqual(manual.appliedDB, 9, accuracy: 0.001)
        XCTAssertTrue(manual.willClip)

        let none = GainPlan.make(mode: .none, loudness: loudness(lufs: -20, peak: -6))
        XCTAssertEqual(none.appliedDB, 0)
    }
}
