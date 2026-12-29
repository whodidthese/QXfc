import SwiftUI

/// 把波形資料畫成一排直條。主面板與裁切條共用。
enum WaveformRenderer {
    struct Style {
        var barWidth: CGFloat = 2
        var gap: CGFloat = 1.5
        var played: Color = .accentColor
        var unplayed: Color = .primary
        /// 選取範圍以外的部分要不要畫得更淡。
        var dimOutsideSelection = false
    }

    /// 每一條直條的峰值與均方根。
    static func bars(_ waveform: WaveformData, count: Int) -> [(peak: Float, rms: Float)] {
        let n = waveform.count
        guard n > 0, count > 0 else { return [] }
        return (0..<count).map { i in
            let lower = min(n - 1, i * n / count)
            let upper = min(n, max(lower + 1, (i + 1) * n / count))
            var peak: Float = 0
            var squares: Float = 0
            for index in lower..<upper {
                peak = max(peak, waveform.peaks[index])
                squares += waveform.rms[index] * waveform.rms[index]
            }
            return (peak, (squares / Float(upper - lower)).squareRoot())
        }
    }

    /// 振幅到顯示高度的對應。用略為壓縮的曲線，小聲的檔案也看得出輪廓，大小聲的差別仍然分得出來。
    static func displayHeight(_ amplitude: Float) -> CGFloat {
        CGFloat(pow(Double(min(1, max(0, amplitude))), 0.6))
    }

    static func draw(
        _ context: inout GraphicsContext,
        size: CGSize,
        waveform: WaveformData?,
        progress: Double,
        selection: ClosedRange<Double>?,
        style: Style
    ) {
        let step = style.barWidth + style.gap
        let count = max(1, Int((size.width + style.gap) / step))
        let middle = size.height / 2

        guard let waveform, waveform.count > 0 else {
            // 還沒有波形時畫一條細線當底。
            var baseline = Path()
            for i in 0..<count {
                baseline.addRoundedRect(
                    in: CGRect(x: CGFloat(i) * step, y: middle - 0.75, width: style.barWidth, height: 1.5),
                    cornerSize: CGSize(width: 0.75, height: 0.75))
            }
            context.fill(baseline, with: .color(style.unplayed.opacity(0.16)))
            return
        }

        let shapes = bars(waveform, count: count).enumerated().map { i, bar in
            let fraction = (Double(i) + 0.5) / Double(count)
            return Shape(x: CGFloat(i) * step, peak: bar.peak, rms: bar.rms, played: fraction <= progress,
                         outside: style.dimOutsideSelection && selection.map { !$0.contains(fraction) } == true)
        }
        fill(&context, size: size, shapes: shapes, style: style)
    }

    /// 裁切條放大時的波形。畫哪些直條由 `WaveformBars` 決定。
    static func drawZoomed(
        _ context: inout GraphicsContext,
        size: CGSize,
        bars: [WaveformBars.Bar],
        position: Int64,
        selection: Range<Int64>,
        style: Style
    ) {
        let selected = Double(selection.lowerBound)...Double(selection.upperBound)
        let shapes = bars.map { bar in
            Shape(x: CGFloat(bar.position) * size.width, peak: bar.peak, rms: bar.rms,
                  played: bar.middle <= Double(position), outside: !selected.contains(bar.middle))
        }
        // 兩端的直條可能只露出一部分。
        context.clip(to: Path(CGRect(origin: .zero, size: size)))
        fill(&context, size: size, shapes: shapes, style: style)
    }

    private struct Shape {
        let x: CGFloat
        let peak: Float
        let rms: Float
        let played: Bool
        let outside: Bool
    }

    private static func fill(_ context: inout GraphicsContext, size: CGSize, shapes: [Shape], style: Style) {
        let middle = size.height / 2
        let usable = max(2, size.height - 2)
        var playedPeak = Path(), playedBody = Path()
        var restPeak = Path(), restBody = Path()
        var dimPeak = Path(), dimBody = Path()
        let radius = CGSize(width: style.barWidth / 2, height: style.barWidth / 2)

        for bar in shapes {
            let x = bar.x
            let peakHeight = max(1.5, displayHeight(bar.peak) * usable)
            let bodyHeight = max(1.5, displayHeight(bar.rms) * usable)
            let peakRect = CGRect(x: x, y: middle - peakHeight / 2, width: style.barWidth, height: peakHeight)
            let bodyRect = CGRect(x: x, y: middle - bodyHeight / 2, width: style.barWidth, height: bodyHeight)

            if bar.outside {
                dimPeak.addRoundedRect(in: peakRect, cornerSize: radius)
                dimBody.addRoundedRect(in: bodyRect, cornerSize: radius)
            } else if bar.played {
                playedPeak.addRoundedRect(in: peakRect, cornerSize: radius)
                playedBody.addRoundedRect(in: bodyRect, cornerSize: radius)
            } else {
                restPeak.addRoundedRect(in: peakRect, cornerSize: radius)
                restBody.addRoundedRect(in: bodyRect, cornerSize: radius)
            }
        }
        // 外層淡色是峰值，內層實色是均方根，一眼看得出動態範圍。
        context.fill(dimPeak, with: .color(style.unplayed.opacity(0.07)))
        context.fill(dimBody, with: .color(style.unplayed.opacity(0.12)))
        context.fill(restPeak, with: .color(style.unplayed.opacity(0.20)))
        context.fill(restBody, with: .color(style.unplayed.opacity(0.42)))
        context.fill(playedPeak, with: .color(style.played.opacity(0.45)))
        context.fill(playedBody, with: .color(style.played))
    }
}

/// 主面板的波形：顯示播放進度，點擊或拖曳可跳轉。
struct WaveformView: View {
    let waveform: WaveformData?
    let progress: Double
    let duration: Double
    /// 編輯面板開著且有裁切時，選取範圍以外的部分會畫得較淡。
    var selection: ClosedRange<Double>?
    var onSeek: (Double, Bool) -> Void

    @State private var hoverX: CGFloat?

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            Canvas { context, size in
                var style = WaveformRenderer.Style()
                style.dimOutsideSelection = selection != nil
                WaveformRenderer.draw(&context, size: size, waveform: waveform, progress: progress,
                                      selection: selection, style: style)

                // 播放位置。
                let x = CGFloat(progress) * size.width
                let line = CGRect(x: min(max(0, x - 0.75), size.width - 1.5), y: 0, width: 1.5, height: size.height)
                context.fill(Path(roundedRect: line, cornerRadius: 0.75), with: .color(.primary.opacity(0.85)))

                // 滑鼠所在位置。
                if let hoverX {
                    let hover = CGRect(x: hoverX - 0.5, y: 0, width: 1, height: size.height)
                    context.fill(Path(hover), with: .color(.primary.opacity(0.25)))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        hoverX = min(max(0, value.location.x), width)
                        onSeek(Double(value.location.x / width), true)
                    }
                    .onEnded { value in
                        onSeek(Double(value.location.x / width), false)
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hoverX = min(max(0, point.x), width)
                case .ended: hoverX = nil
                }
            }
            .overlay(alignment: .topLeading) {
                if let hoverX, duration > 0 {
                    Text(Format.time(Double(hoverX / width) * duration))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.regularMaterial, in: Capsule())
                        .fixedSize()
                        .offset(x: min(max(0, hoverX - 26), width - 56), y: -2)
                        .allowsHitTesting(false)
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Waveform")
        .accessibilityValue(Format.time(progress * duration))
    }
}
