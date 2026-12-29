import SwiftUI

/// 面板 B：裁切、音量調整、輸出格式與匯出。
struct EditPanel: View {
    @Environment(AppState.self) private var app

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 8) {
            trimHeader
            TrimStrip()
                .frame(height: 54)
            Toggle("Add a 5 ms fade in/out at cut points to avoid clicks", isOn: $app.fadeEnabled)
                .toggleStyle(.checkbox)
                .font(.callout)

            Divider()

            volumeRow
            Text(gainSummary.text)
                .font(.caption)
                .foregroundStyle(gainSummary.isWarning ? Color.orange : Color.secondary)
                .lineLimit(1)
                .modifier(RowIndent())

            Divider()

            outputRow
            Text(destinationHint)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(destinationHint)
                .opacity(app.isExporting ? 0 : 1)
                .overlay(alignment: .leading) {
                    // 進度條放在這一行而不是按鈕旁邊，匯出時按鈕才不會被擠開。
                    if app.isExporting {
                        ProgressView(value: app.exportProgress)
                            .progressViewStyle(.linear)
                            .frame(width: 160)
                    }
                }
                .modifier(RowIndent())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .disabled(app.track == nil)
    }

    // MARK: 裁切

    private var trimHeader: some View {
        HStack(spacing: 8) {
            RowLabel("Trim")
            Group {
                HStack(spacing: 4) {
                    Text("Start").accessibilityHidden(true)
                    TrimTimeField(isStart: true, label: String(localized: "Trim Start Time"),
                                  help: "Type a start time, such as 83.25 or 1:23.25. Return applies it, Esc cancels.")
                }
                HStack(spacing: 4) {
                    Text("End").accessibilityHidden(true)
                    TrimTimeField(isStart: false, label: String(localized: "Trim End Time"),
                                  help: "Type an end time, such as 83.25 or 1:23.25. Return applies it, Esc cancels.")
                }
                Text("Length \(timeText(app.selectionSeconds))")
            }
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()

            Spacer(minLength: 4)

            Button("Set Start") { app.setTrimStartAtPlayhead() }
                .help("Set the start to the current playback position (I)")
            Button("Set End") { app.setTrimEndAtPlayhead() }
                .help("Set the end to the current playback position (O)")
            Button("Reset") { app.resetTrim() }
                .disabled(!app.isTrimmed)
                .help("Clear the trim and use the full length")
        }
        .controlSize(.small)
    }

    private func timeText(_ seconds: Double) -> Text {
        Text(verbatim: Format.time(seconds)).foregroundColor(.primary)
    }

    // MARK: 音量

    private var volumeRow: some View {
        HStack(spacing: 8) {
            RowLabel("Volume")
            SegmentedPicker(label: String(localized: "Volume Adjustment"), options: GainChoice.allCases,
                            title: \.title, selection: app.gainChoice) { app.setGainChoice($0) }

            switch app.gainChoice {
            case .none:
                EmptyView()
            case .loudness:
                ValueStepper(label: "Target LUFS", value: app.targetLUFS, step: 0.5,
                             format: { Format.decibels($0) }) { app.setTargetLUFS($0) }
                ValueStepper(label: "Peak Limit dB", value: app.peakCeiling, step: 0.5,
                             format: { Format.decibels($0) }) { app.setPeakCeiling($0) }
            case .peak:
                ValueStepper(label: "Peak dB", value: app.peakCeiling, step: 0.5,
                             format: { Format.decibels($0) }) { app.setPeakCeiling($0) }
            case .manual:
                ValueStepper(label: "Gain dB", value: app.manualGainDB, step: 0.5,
                             format: { Format.decibels($0, showPlus: true) }) { app.setManualGain($0) }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .leading)
    }

    /// 用一句話說明音量調整的結果。每一種情況都是一個完整的句子，翻譯時才能自由調整語序。
    private var gainSummary: (text: String, isWarning: Bool) {
        guard app.track != nil else { return ("", false) }
        guard let loudness = app.editLoudness else { return (String(localized: "Analyzing…"), false) }

        guard let plan = app.gainPlan else {
            let level = loudness.integratedLUFS.map { Format.decibels($0) + " LUFS" }
                ?? loudness.ungatedLUFS.map { String(localized: "approx. \(Format.decibels($0)) LUFS") }
                ?? String(localized: "silent")
            let peak = Format.decibels(loudness.truePeakDB)
            return (app.isTrimmed
                ? String(localized: "Selection is \(level), peak \(peak) dB. Volume stays unchanged.")
                : String(localized: "Currently \(level), peak \(peak) dB. Volume stays unchanged."), false)
        }
        let gain = Format.decibels(plan.appliedDB, showPlus: true) + " dB"
        let peak = Format.decibels(plan.resultingPeakDB)
        let lufs = plan.resultingLUFS.map { Format.decibels($0) + " LUFS" }

        switch app.gainChoice {
        case .none:
            return ("", false)
        case .loudness:
            if plan.usedPeakFallback {
                let ceiling = Format.decibels(app.peakCeiling)
                return (String(localized: "Too short to measure LUFS; setting the peak to \(ceiling) dB instead (\(gain))."), true)
            }
            if plan.limitedByPeak {
                let wanted = Format.decibels(plan.requestedDB, showPlus: true)
                return (String(localized: "Target needs \(wanted) dB; the peak limit allows only \(gain) → \(lufs ?? "—")."), true)
            }
            return (String(localized: "\(gain) → \(lufs ?? "—"), peak \(peak) dB."), false)
        case .manual where plan.willClip:
            return (String(localized: "\(gain) → peak \(peak) dB. Above 0 dB the sound will clip."), true)
        case .peak, .manual:
            if let lufs {
                return (String(localized: "\(gain) → peak \(peak) dB, \(lufs)."), false)
            }
            return (String(localized: "\(gain) → peak \(peak) dB."), false)
        }
    }

    // MARK: 輸出

    private var outputRow: some View {
        @Bindable var app = app
        return HStack(spacing: 8) {
            RowLabel("Output")
            Picker("Output Format", selection: $app.chosenFormat) {
                Text("Same as Source (\(sourceFormatName))").tag(OutputFormat?.none)
                Divider()
                ForEach(OutputFormat.allCases) { format in
                    Text(format.displayName).tag(OutputFormat?.some(format))
                }
            }
            .labelsHidden()
            .fixedSize()

            if app.resolvedFormat.isLossy {
                Picker("Bitrate", selection: $app.bitrate) {
                    ForEach(AppState.bitrateOptions, id: \.self) { rate in
                        Text(verbatim: "\(rate) kbps").tag(rate)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }

            Spacer(minLength: 4)

            Button("Save As…") { app.exportAs() }
                .disabled(app.isExporting)
                .help("Choose the file name and location (⇧⌘S)")
            Button("Export") { app.exportQuick() }
                .buttonStyle(.borderedProminent)
                .disabled(app.isExporting)
                .help("Save with the suggested file name (⌘E)")
        }
    }

    /// 選「與來源相同」時實際會用的格式名稱。
    private var sourceFormatName: String {
        guard let track = app.track else { return "WAV" }
        let format = OutputFormat.matching(url: track.url, info: track.info) ?? (track.info.hasVideo ? .m4a : .wav)
        return format.fileExtension.uppercased()
    }

    private var destinationHint: String {
        guard app.track != nil, let directory = app.exportDirectory else { return "" }
        let name = app.suggestedExportName + "." + app.resolvedFormat.fileExtension
        let folder = directory.lastPathComponent
        return app.workspace.url != nil
            ? String(localized: "Exports to workspace “\(folder)”: \(name) (never overwrites; adds a number)")
            : String(localized: "Exports to folder “\(folder)”: \(name) (never overwrites; adds a number)")
    }
}

/// 編輯面板每一列開頭的標籤。
///
/// 寬度取三個標籤裡最寬的一個，換語言時各列仍然對齊。中文沿用原本的 30。
private struct RowLabel: View {
    private static let all: [LocalizedStringKey] = ["Trim", "Volume", "Output"]
    private let text: LocalizedStringKey?

    /// 不給文字時只佔位，用來讓說明文字對齊標籤後面的內容。
    init(_ text: LocalizedStringKey? = nil) {
        self.text = text
    }

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(Self.all.indices, id: \.self) { index in
                Text(Self.all[index]).hidden()
            }
            if let text { Text(text) }
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize()
        .frame(minWidth: 30, alignment: .leading)
    }
}

/// 把說明文字縮排到和列標籤後面的內容對齊。
private struct RowIndent: ViewModifier {
    func body(content: Content) -> some View {
        HStack(spacing: 8) {
            RowLabel().frame(height: 0)
            content
            Spacer(minLength: 0)
        }
    }
}

/// 裁切條：縮小的波形，加上可拖曳的起點與終點把手。
private struct TrimStrip: View {
    @Environment(AppState.self) private var app
    @State private var dragStartFraction: Double?

    /// 把手的寬度。波形左右各留這麼寬，把手在兩端時才不會被切掉。
    private static let handleWidth: CGFloat = 10

    var body: some View {
        GeometryReader { geometry in
            let inner = max(1, geometry.size.width - Self.handleWidth * 2)
            let height = geometry.size.height
            let selection = app.selectionFraction
            let startX = Self.handleWidth + CGFloat(selection.lowerBound) * inner
            let endX = Self.handleWidth + CGFloat(selection.upperBound) * inner

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.05))

                Canvas { context, size in
                    var style = WaveformRenderer.Style()
                    style.barWidth = 1.5
                    style.gap = 1
                    style.dimOutsideSelection = true
                    WaveformRenderer.draw(&context, size: size, waveform: app.track?.waveform,
                                          progress: app.progress, selection: selection, style: style)
                    let x = CGFloat(app.progress) * size.width
                    context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)),
                                 with: .color(.primary.opacity(0.8)))
                }
                .frame(width: inner, height: height - 8)
                .offset(x: Self.handleWidth, y: 4)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            app.seek(toFraction: Double(value.location.x / inner), scrubbing: true)
                        }
                        .onEnded { value in
                            app.seek(toFraction: Double(value.location.x / inner))
                        }
                )

                // 選取範圍的外框。
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .frame(width: max(2, endX - startX), height: height)
                    .offset(x: startX)
                    .allowsHitTesting(false)

                handle(isStart: true)
                    .offset(x: startX - Self.handleWidth)
                    .gesture(dragGesture(isStart: true, inner: inner))
                    .help("Drag to adjust the start")
                    .accessibilityLabel("Trim Start")
                handle(isStart: false)
                    .offset(x: endX)
                    .gesture(dragGesture(isStart: false, inner: inner))
                    .help("Drag to adjust the end")
                    .accessibilityLabel("Trim End")
            }
        }
    }

    private func handle(isStart: Bool) -> some View {
        UnevenRoundedRectangle(
            topLeadingRadius: isStart ? 5 : 0, bottomLeadingRadius: isStart ? 5 : 0,
            bottomTrailingRadius: isStart ? 0 : 5, topTrailingRadius: isStart ? 0 : 5,
            style: .continuous
        )
        .fill(Color.accentColor)
        .overlay(
            Capsule()
                .fill(Color.white.opacity(0.9))
                .frame(width: 2, height: 16)
        )
        .frame(width: Self.handleWidth)
        .contentShape(Rectangle().inset(by: -4))
    }

    private func dragGesture(isStart: Bool, inner: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                // 以拖曳起始時的位置加上位移來算，把手不會在按下的瞬間跳動。
                let origin = dragStartFraction ?? (isStart ? app.selectionFraction.lowerBound : app.selectionFraction.upperBound)
                if dragStartFraction == nil { dragStartFraction = origin }
                let fraction = origin + Double(value.translation.width / inner)
                if isStart {
                    app.setTrimStart(fraction: fraction)
                } else {
                    app.setTrimEnd(fraction: fraction)
                }
            }
            .onEnded { _ in
                dragStartFraction = nil
            }
    }
}
