import AVFoundation
import XCTest

/// 裁切條的縮放、捲動計算，以及放大後重新取樣的波形。
final class WaveformViewportTests: XCTestCase {
    /// 一小時、48 kHz。
    private let hour = WaveformViewport(frameCount: 172_800_000, sampleRate: 48000)

    // MARK: 縮放

    func testZoomKeepsAnchorInPlace() {
        var view = hour
        view.zoom(by: 8, anchor: 60_000_000)
        for factor in [1.03, 2, 7, 0.6, 1.5, 0.9] {
            let anchor = view.frame(at: 0.37)
            view.zoom(by: factor, anchor: anchor)
            XCTAssertEqual(view.position(of: anchor), 0.37, accuracy: 1e-9, "\(factor) 倍")
        }
    }

    func testZoomStaysInsideFileAndLimits() {
        var view = hour
        XCTAssertTrue(view.isWhole)
        view.zoom(by: 0.5, anchor: 0)
        XCTAssertEqual(view, hour, "已經是整個檔案，不能再縮小")

        for anchor in [0, 172_800_000.0] {
            view = hour
            for _ in 0..<40 {
                view.zoom(by: 2, anchor: anchor)
                XCTAssertGreaterThanOrEqual(view.start, 0)
                XCTAssertLessThanOrEqual(view.end, view.total)
            }
            XCTAssertTrue(view.isAtMaximumZoom)
            XCTAssertEqual(view.span, 2400, "最窄是 50 毫秒")
            XCTAssertEqual(view.position(of: anchor), anchor == 0 ? 0 : 1, accuracy: 1e-9)
        }
        // 在靠近結尾的地方縮小，範圍要被推回檔案裡。
        view.zoom(by: 0.001, anchor: view.start)
        XCTAssertEqual(view.end, view.total, accuracy: 1e-6)
        view.zoom(by: 1e-9, anchor: 5)
        XCTAssertEqual(view, hour)

        let before = view
        view.zoom(by: 0, anchor: 5)
        view.zoom(by: .nan, anchor: 5)
        view.zoom(by: .infinity, anchor: 5)
        XCTAssertEqual(view, before)
    }

    func testShowSelectionIsCenteredWithMargins() {
        var view = hour
        view.show(100_000_000..<101_000_000)
        XCTAssertEqual(view.span, 1_200_000)
        XCTAssertEqual(view.position(of: 100_500_000), 0.5, accuracy: 1e-9)
        XCTAssertGreaterThan(view.position(of: 100_000_000), 0.05)
        XCTAssertLessThan(view.position(of: 101_000_000), 0.95)

        view.show(100_000_000..<100_000_480)
        XCTAssertEqual(view.span, 2400, "選取範圍很短時，最多放大到 50 毫秒")
        XCTAssertEqual(view.position(of: 100_000_240), 0.5, accuracy: 1e-9)

        view.show(0..<1_000_000)
        XCTAssertEqual(view.start, 0)
        view.show(1000..<172_799_000)
        XCTAssertTrue(view.isWhole)
    }

    // MARK: 捲動

    func testScrollIsClampedAndKeepsSpan() {
        var view = hour
        view.scroll(bySpans: 0.5)
        XCTAssertEqual(view, hour)
        view.zoom(by: 100, anchor: 86_400_000)
        let span = view.span
        let start = view.start
        view.scroll(bySpans: 0.25)
        XCTAssertEqual(view.start, start + span * 0.25, accuracy: 1e-6)
        view.scroll(bySpans: 1e9)
        XCTAssertEqual(view.end, view.total)
        view.scroll(bySpans: -1e9)
        XCTAssertEqual(view.start, 0)
        XCTAssertEqual(view.span, span)
    }

    func testRevealMovesOnlyWhenHidden() {
        var view = hour
        view.show(100_000_000..<101_000_000)
        let before = view
        view.reveal(100_900_000)
        XCTAssertEqual(view, before)
        view.reveal(5_000_000)
        XCTAssertEqual(view.position(of: 5_000_000), 0.5, accuracy: 1e-9)
        XCTAssertEqual(view.span, before.span)
        view.reveal(172_800_000)
        XCTAssertEqual(view.end, view.total)
    }

    func testThumbRoundTrip() {
        var view = hour
        XCTAssertEqual(view.thumb(trackWidth: 500).width, 500)
        view.zoom(by: 4, anchor: 0)
        XCTAssertEqual(view.thumb(trackWidth: 500).width, 125, accuracy: 1e-9)
        for factor in [1.0, 10_000] {
            view.zoom(by: factor, anchor: view.start)
            let room = 500 - view.thumb(trackWidth: 500).width
            for x in [0, 13, 250, room] {
                view.scroll(toThumbX: x, trackWidth: 500)
                XCTAssertEqual(view.thumb(trackWidth: 500).x, x, accuracy: 1e-6)
            }
            XCTAssertEqual(view.end, view.total, accuracy: 1e-6)
        }
        XCTAssertEqual(view.thumb(trackWidth: 500).width, 24, "放得很大時滑塊仍抓得到")
        view.scroll(toThumbX: -90, trackWidth: 500)
        XCTAssertEqual(view.start, 0)
    }

    func testEdgeScrollOnlyTowardsTheEdgeBeingDraggedTo() {
        func speed(_ x: Double, _ translation: Double) -> Double {
            WaveformViewport.edgeScrollSpeed(x: x, translation: translation, width: 500)
        }
        XCTAssertEqual(speed(250, 100), 0)
        XCTAssertEqual(speed(2, 0), 0, "剛按下時不捲動")
        XCTAssertEqual(speed(2, 5), 0)
        XCTAssertLessThan(speed(2, -5), 0)
        XCTAssertGreaterThan(speed(499, 5), 0)
        XCTAssertLessThan(speed(-60, -80), speed(2, -5), "拖得越遠越快")
    }

    // MARK: 極端長度

    func testVeryShortFiles() {
        for frames in [Int64(0), 1, 2, 441, 2204] {
            var view = WaveformViewport(frameCount: frames, sampleRate: 44100)
            let whole = view
            XCTAssertTrue(view.isWhole && view.isAtMaximumZoom)
            view.zoom(by: 2, anchor: 1)
            view.scroll(bySpans: 3)
            view.show(0..<frames)
            view.reveal(9999)
            view.scroll(toThumbX: 30, trackWidth: 100)
            XCTAssertEqual(view, whole, "\(frames) 個取樣點")
            XCTAssertNil(WaveformRequest(viewport: view, bars: 200))
            XCTAssertTrue(view.position(of: 0).isFinite)
        }
    }

    /// 一百小時、192 kHz，放到最大時位置仍精確到取樣點以下。
    func testPrecisionInVeryLongFiles() {
        let frames: Int64 = 69_120_000_000
        var view = WaveformViewport(frameCount: frames, sampleRate: 192_000)
        let target = Double(frames - 54_321)
        for _ in 0..<60 { view.zoom(by: 2, anchor: target) }
        XCTAssertEqual(view.span, 9600)
        for offset in 0..<200 {
            let frame = (view.start + Double(offset)).rounded(.up)
            XCTAssertEqual(view.frame(at: view.position(of: frame)).rounded(), frame)
        }
        XCTAssertTrue(view.contains(target))
        for _ in 0..<1000 { view.scroll(bySpans: -0.013) }
        for _ in 0..<1000 { view.scroll(bySpans: 0.013) }
        XCTAssertTrue(view.contains(target))
        XCTAssertEqual(view.span, 9600)
    }

    // MARK: 重新取樣的範圍

    func testRequestIsAlignedAndCoversTheView() throws {
        XCTAssertNil(WaveformRequest(viewport: hour, bars: 211), "整個檔案用現有的波形")
        var view = hour
        view.zoom(by: 2, anchor: 0)
        XCTAssertNil(WaveformRequest(viewport: view, bars: 211), "現有的波形還夠細")
        for zoom in [6.0, 30, 700, 72_000] {
            for anchor in [0, 0.313, 1] {
                view = hour
                view.zoom(by: zoom, anchor: anchor * view.total)
                let request = try XCTUnwrap(WaveformRequest(viewport: view, bars: 211))
                XCTAssertEqual(request.range.lowerBound % request.framesPerBucket, 0)
                XCTAssertTrue(request.isEnough(for: view, bars: 211))
                XCTAssertLessThan(Int64(request.range.count) / request.framesPerBucket, 5000)
                XCTAssertGreaterThanOrEqual(request.range.lowerBound, 0)
                XCTAssertLessThanOrEqual(Double(request.range.upperBound), view.total)
            }
        }
        // 小幅捲動不必重讀，捲遠了或放更大就要。
        view = hour
        view.zoom(by: 700, anchor: 90_000_000)
        let request = try XCTUnwrap(WaveformRequest(viewport: view, bars: 211))
        var moved = view
        moved.scroll(bySpans: 0.2)
        XCTAssertTrue(request.isEnough(for: moved, bars: 211))
        moved.scroll(bySpans: 0.3)
        XCTAssertFalse(request.isEnough(for: moved, bars: 211))
        view.zoom(by: 5, anchor: 90_000_000)
        XCTAssertFalse(request.isEnough(for: view, bars: 211))
    }

    /// 捲動時，同一條直條的內容不變，只是位置平移。
    func testBarsMoveWithTheContentWhenScrolling() throws {
        let total = 1_000_003.0
        func tile(_ request: WaveformRequest) -> WaveformTile {
            let buckets = Int((Int64(request.range.count) + request.framesPerBucket - 1) / request.framesPerBucket)
            let first = request.range.lowerBound / request.framesPerBucket
            let peaks = (0..<buckets).map { Float(((first + Int64($0)) * 7919) % 1000) / 1000 }
            return WaveformTile(data: WaveformData(peaks: peaks, rms: peaks), request: request)
        }
        var view = WaveformViewport(frameCount: Int64(total), sampleRate: 8000)
        view.zoom(by: 33.3, anchor: 400_000)
        let before = WaveformBars.bars(viewport: view, count: 211, overview: nil,
                                       detail: tile(try XCTUnwrap(WaveformRequest(viewport: view, bars: 211))))
        XCTAssertGreaterThan(before.filter { $0.peak > 0 }.count, 200)
        view.scroll(bySpans: 0.0137)
        let after = WaveformBars.bars(viewport: view, count: 211, overview: nil,
                                      detail: tile(try XCTUnwrap(WaveformRequest(viewport: view, bars: 211))))
        let later = Dictionary(uniqueKeysWithValues: after.map { ($0.middle, $0) })
        var shared = 0
        for bar in before {
            guard let same = later[bar.middle] else { continue }
            shared += 1
            XCTAssertEqual(same.peak, bar.peak)
            XCTAssertEqual(same.rms, bar.rms)
            XCTAssertEqual(bar.position - same.position, 0.0137, accuracy: 1e-9)
        }
        XCTAssertGreaterThan(shared, 200)
    }

    func testBarsFallBackToOverview() {
        var view = WaveformViewport(frameCount: 1_000_000, sampleRate: 8000)
        view.zoom(by: 50, anchor: 500_000)
        let overview = WaveformTile(overview: WaveformData(peaks: .init(repeating: 0.5, count: 2000),
                                                           rms: .init(repeating: 0.25, count: 2000)), total: 1_000_000)
        var nearby = view
        nearby.scroll(bySpans: 1)
        let request = WaveformRequest(viewport: nearby, bars: 200)!
        let buckets = request.range.count / Int(request.framesPerBucket)
        let detail = WaveformTile(data: WaveformData(peaks: .init(repeating: 1, count: buckets),
                                                     rms: .init(repeating: 1, count: buckets)), request: request)
        let bars = WaveformBars.bars(viewport: view, count: 200, overview: overview, detail: detail)
        XCTAssertEqual(Set(bars.map(\.peak)), [0.5, 1], "還沒讀到的地方用整個檔案的波形，沒有空白")
        XCTAssertTrue(WaveformBars.bars(viewport: view, count: 200, overview: nil, detail: nil).allSatisfy { $0.peak == 0 })
    }

    // MARK: 只算波形

    private func noise(_ channel: Int, _ frame: Int) -> Float {
        Float((frame &* 7919 &+ channel &* 104_729) % 2003) / 2003 * (frame % 9000 < 4000 ? 0.8 : 0.1)
    }

    func testWaveformMatchesAnalyze() throws {
        let directory = TestAudio.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let wav = directory.appendingPathComponent("noise.wav")
        try TestAudio.writeWAV(to: wav, seconds: 5, bitDepth: 24, generator: noise)
        let m4a = directory.appendingPathComponent("noise.m4a")
        try Exporter.export(from: wav, to: m4a, options: ExportOptions(
            range: nil, fadeInMs: 0, fadeOutMs: 0, format: .m4a, bitrateKbps: 192, pcmBitDepth: 16, pcmFloat: false),
            progress: { _ in })

        for url in [wav, m4a] {
            // 240 000 格取樣點分成 2000 格，每格剛好 120。
            for range: Range<Int64> in [0..<240_000, 96_120..<156_120] {
                let buckets = range.count / 120
                let expected = try Analyzer.analyze(url: url, range: range, bucketCount: buckets).waveform
                let actual = try Analyzer.waveform(url: url, range: range, framesPerBucket: 120)
                XCTAssertEqual(actual.count, buckets)
                // vDSP 加總的順序會隨記憶體對齊改變，容許浮點數最後一位的差別。
                let difference = zip(actual.peaks + actual.rms, expected.peaks + expected.rms).map { abs($0 - $1) }.max()
                XCTAssertLessThan(try XCTUnwrap(difference), 1e-6, "\(url.lastPathComponent) \(range)")
                XCTAssertGreaterThan(actual.peaks.max() ?? 0, 0.5)
            }
        }

        // 子範圍和整個檔案裡相同位置的格子一致。
        let whole = try Analyzer.waveform(url: wav, range: 0..<240_000, framesPerBucket: 64)
        let part = try Analyzer.waveform(url: wav, range: 64_000..<128_000, framesPerBucket: 64)
        XCTAssertEqual(part.peaks, Array(whole.peaks[1000..<2000]))
        XCTAssertEqual(part.rms, Array(whole.rms[1000..<2000]))

        // 超出檔案的範圍會被夾住，最後一格可以比較短。
        XCTAssertEqual(try Analyzer.waveform(url: wav, range: 239_900..<999_999, framesPerBucket: 64).count, 2)
        XCTAssertEqual(try Analyzer.waveform(url: wav, range: 999_998..<999_999, framesPerBucket: 64).count, 0)
    }

    func testWaveformCanBeCancelled() throws {
        let directory = TestAudio.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("noise.wav")
        try TestAudio.writeWAV(to: url, seconds: 6, generator: noise)
        var checks = 0
        XCTAssertThrowsError(try Analyzer.waveform(url: url, range: 0..<288_000, framesPerBucket: 64, isCancelled: {
            checks += 1
            return checks > 3
        })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(checks, 4, "讀到一半就停下來")
    }
}
