import AVFoundation
import XCTest

final class ExporterTests: XCTestCase {
    private var directory: URL!
    private var source: URL!
    private let rate = 48000.0

    override func setUpWithError() throws {
        directory = TestAudio.temporaryDirectory()
        source = directory.appendingPathComponent("source.wav")
        // 4 秒、440 Hz、振幅 0.25 的立體聲。
        try TestAudio.writeWAV(to: source, seconds: 4, bitDepth: 24,
                               generator: TestAudio.sine(frequency: 440, amplitude: 0.25, sampleRate: rate))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func peak(_ samples: [Float]) -> Float {
        samples.map { abs($0) }.max() ?? 0
    }

    func testTrimmedWAVHasExactLength() throws {
        let out = directory.appendingPathComponent("trim.wav")
        let range = Int64(rate * 1)..<Int64(rate * 2.5)
        let summary = try Exporter.export(from: source, to: out,
                                          options: ExportOptions(range: range, format: .wav, pcmBitDepth: 24))
        XCTAssertEqual(summary.frames, 72000)
        let (samples, outRate) = try TestAudio.readAll(out)
        XCTAssertEqual(outRate, rate)
        XCTAssertEqual(samples.count, 2)
        XCTAssertEqual(samples[0].count, 72000)
        // 沒有淡入時，第一個取樣點就是來源在 1 秒處的值。
        let original = try TestAudio.readAll(source).samples[0]
        XCTAssertEqual(samples[0][0], original[48000], accuracy: 0.0001)
        XCTAssertEqual(samples[0][71999], original[48000 + 71999], accuracy: 0.0001)
    }

    func testFadesStartAndEndAtSilence() throws {
        let out = directory.appendingPathComponent("fade.wav")
        // 從 0.25 個週期處切入，沒有淡入的話第一個取樣點會是峰值。
        let start = Int64(rate * 1) + Int64(rate / 440 / 4)
        let range = start..<(start + 48000)
        try Exporter.export(from: source, to: out,
                            options: ExportOptions(range: range, fadeInMs: 5, fadeOutMs: 5, format: .wav, pcmBitDepth: 24))
        let samples = try TestAudio.readAll(out).samples[0]
        XCTAssertEqual(samples.count, 48000)
        XCTAssertEqual(samples[0], 0, accuracy: 0.0005)
        XCTAssertEqual(samples[47999], 0, accuracy: 0.0005)
        // 淡變只有 5 ms（240 個取樣點），中段不受影響。
        XCTAssertEqual(peak(Array(samples[1000..<47000])), 0.25, accuracy: 0.002)
        XCTAssertLessThan(peak(Array(samples[0..<24])), 0.02)
    }

    func testGainIsApplied() throws {
        let out = directory.appendingPathComponent("gain.wav")
        try Exporter.export(from: source, to: out,
                            options: ExportOptions(gainDB: 6.0206, format: .wav, pcmBitDepth: 24))
        let samples = try TestAudio.readAll(out).samples[0]
        XCTAssertEqual(peak(samples), 0.5, accuracy: 0.002)
    }

    func testExportedLoudnessMatchesPlan() throws {
        let analysis = try Analyzer.analyze(url: source, bucketCount: 0).loudness
        let plan = GainPlan.make(mode: .loudness(target: -16), loudness: analysis)
        let out = directory.appendingPathComponent("normalized.wav")
        try Exporter.export(from: source, to: out,
                            options: ExportOptions(gainDB: plan.appliedDB, format: .wav, pcmBitDepth: 24))
        let result = try Analyzer.analyze(url: out, bucketCount: 0).loudness
        XCTAssertEqual(try XCTUnwrap(result.integratedLUFS), try XCTUnwrap(plan.resultingLUFS), accuracy: 0.1)
    }

    func testBitDepthAndFloatOutput() throws {
        for (depth, isFloat) in [(16, false), (24, false), (32, true)] {
            let out = directory.appendingPathComponent("depth-\(depth).wav")
            try Exporter.export(from: source, to: out,
                                options: ExportOptions(format: .wav, pcmBitDepth: depth, pcmFloat: isFloat))
            let description = try TestAudio.fileDescription(out)
            XCTAssertEqual(Int(description.mBitsPerChannel), depth)
            XCTAssertEqual(description.mFormatFlags & kAudioFormatFlagIsFloat != 0, isFloat)
        }
    }

    func testLosslessFormatsRoundTrip() throws {
        for format in [OutputFormat.aiff, .flac] {
            let out = directory.appendingPathComponent("lossless." + format.fileExtension)
            let summary = try Exporter.export(from: source, to: out,
                                              options: ExportOptions(format: format, pcmBitDepth: 24))
            XCTAssertEqual(summary.frames, 192000)
            let samples = try TestAudio.readAll(out).samples[0]
            XCTAssertEqual(samples.count, 192000, "\(format)")
            XCTAssertEqual(peak(samples), 0.25, accuracy: 0.001, "\(format)")
        }
    }

    func testMP3Export() throws {
        let out = directory.appendingPathComponent("out.mp3")
        try Exporter.export(from: source, to: out, options: ExportOptions(format: .mp3, bitrateKbps: 192))
        let file = try AVAudioFile(forReading: out)
        XCTAssertEqual(try TestAudio.fileDescription(out).mFormatID, kAudioFormatMPEGLayer3)
        XCTAssertEqual(file.processingFormat.sampleRate, rate)
        XCTAssertEqual(file.processingFormat.channelCount, 2)
        XCTAssertEqual(Double(file.length) / rate, 4.0, accuracy: 0.06)
        // 192 kbps、4 秒，大小約 96 KB。
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: out.path)[.size] as? NSNumber).intValue
        XCTAssertEqual(Double(size), 96000, accuracy: 6000)
        let samples = try TestAudio.readAll(out).samples[0]
        XCTAssertEqual(peak(Array(samples[10000..<180000])), 0.25, accuracy: 0.02)
    }

    func testMonoMP3Export() throws {
        let mono = directory.appendingPathComponent("mono.wav")
        try TestAudio.writeWAV(to: mono, sampleRate: 44100, channels: 1, seconds: 2,
                               generator: TestAudio.sine(frequency: 440, amplitude: 0.25, sampleRate: 44100))
        let out = directory.appendingPathComponent("mono.mp3")
        try Exporter.export(from: mono, to: out, options: ExportOptions(format: .mp3, bitrateKbps: 128))
        let file = try AVAudioFile(forReading: out)
        XCTAssertEqual(file.processingFormat.channelCount, 1)
        XCTAssertEqual(file.processingFormat.sampleRate, 44100)
    }

    func testM4AExport() throws {
        let out = directory.appendingPathComponent("out.m4a")
        try Exporter.export(from: source, to: out, options: ExportOptions(format: .m4a, bitrateKbps: 160))
        let file = try AVAudioFile(forReading: out)
        XCTAssertEqual(try TestAudio.fileDescription(out).mFormatID, kAudioFormatMPEG4AAC)
        XCTAssertEqual(Double(file.length) / rate, 4.0, accuracy: 0.06)
        let samples = try TestAudio.readAll(out).samples[0]
        XCTAssertEqual(peak(Array(samples[10000..<180000])), 0.25, accuracy: 0.02)
    }

    /// 96 kHz 的來源轉成有損格式時要先降到 48 kHz，長度不變。
    func testHighSampleRateIsConvertedForLossyFormats() throws {
        let high = directory.appendingPathComponent("high.wav")
        try TestAudio.writeWAV(to: high, sampleRate: 96000, seconds: 2, bitDepth: 32, isFloat: true,
                               generator: TestAudio.sine(frequency: 440, amplitude: 0.25, sampleRate: 96000))
        XCTAssertEqual(Exporter.encoderSampleRate(for: .mp3, source: 96000), 48000)
        XCTAssertEqual(Exporter.encoderSampleRate(for: .m4a, source: 88200), 44100)
        XCTAssertEqual(Exporter.encoderSampleRate(for: .wav, source: 96000), 96000)

        for format in [OutputFormat.mp3, .m4a] {
            let out = directory.appendingPathComponent("high." + format.fileExtension)
            let summary = try Exporter.export(from: high, to: out, options: ExportOptions(format: format))
            XCTAssertEqual(summary.sampleRate, 48000)
            let file = try AVAudioFile(forReading: out)
            XCTAssertEqual(file.processingFormat.sampleRate, 48000, "\(format)")
            XCTAssertEqual(Double(file.length) / 48000, 2.0, accuracy: 0.06, "\(format)")
        }
        // 無損格式保留原本的取樣率。
        let wav = directory.appendingPathComponent("high-copy.wav")
        let summary = try Exporter.export(from: high, to: wav, options: ExportOptions(format: .wav, pcmBitDepth: 24))
        XCTAssertEqual(summary.sampleRate, 96000)
    }

    func testEmptyRangeThrows() {
        let out = directory.appendingPathComponent("empty.wav")
        XCTAssertThrowsError(try Exporter.export(from: source, to: out,
                                                 options: ExportOptions(range: 100..<100, format: .wav)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    func testCancellationLeavesNoFile() {
        let out = directory.appendingPathComponent("cancelled.mp3")
        XCTAssertThrowsError(try Exporter.export(from: source, to: out, options: ExportOptions(format: .mp3),
                                                 isCancelled: { true }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    func testPCMLayoutFollowsSource() {
        func info(depth: Int?, isFloat: Bool, lossy: Bool) -> TrackInfo {
            TrackInfo(duration: 1, sampleRate: 48000, channels: 2, frameCount: 48000, bitDepth: depth,
                      isFloat: isFloat, codec: "PCM", isLossy: lossy, fileSize: 0, hasVideo: false)
        }
        XCTAssertEqual(Exporter.pcmLayout(for: .wav, info: info(depth: 24, isFloat: false, lossy: false)).bitDepth, 24)
        XCTAssertTrue(Exporter.pcmLayout(for: .wav, info: info(depth: 32, isFloat: true, lossy: false)).isFloat)
        XCTAssertEqual(Exporter.pcmLayout(for: .flac, info: info(depth: 32, isFloat: true, lossy: false)).bitDepth, 24)
        XCTAssertFalse(Exporter.pcmLayout(for: .flac, info: info(depth: 32, isFloat: true, lossy: false)).isFloat)
        XCTAssertEqual(Exporter.pcmLayout(for: .wav, info: info(depth: nil, isFloat: false, lossy: true)).bitDepth, 16)
    }

    // MARK: - 載入

    func testOpeningDescribesTheFile() async throws {
        let opened = try await AudioSource.open(source)
        XCTAssertEqual(opened.info.codec, "PCM")
        XCTAssertEqual(opened.info.bitDepth, 24)
        XCTAssertFalse(opened.info.isLossy)
        XCTAssertFalse(opened.info.hasVideo)
        XCTAssertEqual(opened.info.channels, 2)
        XCTAssertEqual(opened.info.duration, 4.0, accuracy: 0.001)
        XCTAssertEqual(opened.readURL, source)
        XCTAssertEqual(OutputFormat.matching(url: source, info: opened.info), .wav)
    }

    func testOpeningMissingOrInvalidFilesFails() async throws {
        do {
            _ = try await AudioSource.open(directory.appendingPathComponent("nope.wav"))
            XCTFail("應該丟出錯誤")
        } catch AudioLoadError.notFound {}

        let bogus = directory.appendingPathComponent("bogus.wav")
        try Data("這不是音訊".utf8).write(to: bogus)
        do {
            _ = try await AudioSource.open(bogus)
            XCTFail("應該丟出錯誤")
        } catch let error as AudioLoadError {
            XCTAssertNotNil(error.errorDescription)
        }
    }

    /// 備援解碼路徑：直接對一般音訊檔執行，確認解出來的暫存檔內容一致。
    func testAssetDecoderFallback() async throws {
        let decoded = try await AssetDecoder.decodeToCache(source)
        defer { try? FileManager.default.removeItem(at: decoded) }
        let file = try AVAudioFile(forReading: decoded)
        XCTAssertEqual(file.length, 192000)
        XCTAssertEqual(file.processingFormat.sampleRate, rate)
        let samples = try TestAudio.readAll(decoded).samples[0]
        XCTAssertEqual(peak(samples), 0.25, accuracy: 0.001)
    }
}
