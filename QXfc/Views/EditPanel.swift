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
            Toggle("切點加 5 毫秒淡入淡出，避免爆音", isOn: $app.fadeEnabled)
                .toggleStyle(.checkbox)
                .font(.callout)

            Divider()

            volumeRow
            Text(gainSummary.text)
                .font(.caption)
                .foregroundStyle(gainSummary.isWarning ? Color.orange : Color.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Self.labelWidth + 8)

            Divider()

            outputRow
            Text(destinationHint)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Self.labelWidth + 8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .disabled(app.track == nil)
    }

    private static let labelWidth: CGFloat = 30

    private func rowLabel(_ text: String) -> some View {
        Text(text)
            .font(.callout.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(width: Self.labelWidth, alignment: .leading)
    }

    // MARK: 裁切

    private var trimHeader: some View {
        HStack(spacing: 8) {
            rowLabel("裁切")
            Group {
                Text("起 ") + Text(Format.time(Double(app.trimStart) / app.sampleRate)).foregroundColor(.primary)
                Text("迄 ") + Text(Format.time(Double(app.trimEnd) / app.sampleRate)).foregroundColor(.primary)
                Text("長度 ") + Text(Format.time(app.selectionSeconds)).foregroundColor(.primary)
            }
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()

            Spacer(minLength: 4)

            Button("起點") { app.setTrimStartAtPlayhead() }
                .help("把起點設在目前的播放位置（I）")
            Button("終點") { app.setTrimEndAtPlayhead() }
                .help("把終點設在目前的播放位置（O）")
            Button("重設") { app.resetTrim() }
                .disabled(!app.isTrimmed)
                .help("取消裁切，回到完整長度")
        }
        .controlSize(.small)
    }

    // MARK: 音量

    private var volumeRow: some View {
        HStack(spacing: 8) {
            rowLabel("音量")
            Picker("音量調整方式", selection: Binding(get: { app.gainChoice }, set: { app.setGainChoice($0) })) {
                ForEach(GainChoice.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 214)

            switch app.gainChoice {
            case .none:
                EmptyView()
            case .loudness:
                ValueStepper(label: "目標 LUFS", value: app.targetLUFS, step: 0.5,
                             format: { Format.decibels($0) }) { app.setTargetLUFS($0) }
                ValueStepper(label: "峰值上限 dB", value: app.peakCeiling, step: 0.5,
                             format: { Format.decibels($0) }) { app.setPeakCeiling($0) }
            case .peak:
                ValueStepper(label: "峰值 dB", value: app.peakCeiling, step: 0.5,
                             format: { Format.decibels($0) }) { app.setPeakCeiling($0) }
            case .manual:
                ValueStepper(label: "增益 dB", value: app.manualGainDB, step: 0.5,
                             format: { Format.decibels($0, showPlus: true) }) { app.setManualGain($0) }
            }
            Spacer(minLength: 0)
        }
        .frame(height: 30)
    }

    /// 用一句話說明音量調整的結果。
    private var gainSummary: (text: String, isWarning: Bool) {
        guard app.track != nil else { return ("", false) }
        guard let loudness = app.editLoudness else { return ("分析中…", false) }
        let scope = app.isTrimmed ? "選取範圍" : "目前"

        guard let plan = app.gainPlan else {
            let level = loudness.integratedLUFS.map { Format.decibels($0) + " LUFS" }
                ?? loudness.ungatedLUFS.map { "約 " + Format.decibels($0) + " LUFS" }
                ?? "靜音"
            return ("\(scope) \(level)，峰值 \(Format.decibels(loudness.truePeakDB)) dB。保持原本的音量。", false)
        }
        let gain = Format.decibels(plan.appliedDB, showPlus: true) + " dB"
        let peak = "峰值 " + Format.decibels(plan.resultingPeakDB) + " dB"
        let lufs = plan.resultingLUFS.map { Format.decibels($0) + " LUFS" }

        switch app.gainChoice {
        case .none:
            return ("", false)
        case .loudness:
            if plan.usedPeakFallback {
                return ("聲音太短量不出 LUFS，改把峰值拉到 \(Format.decibels(app.peakCeiling)) dB（\(gain)）。", true)
            }
            if plan.limitedByPeak {
                let wanted = Format.decibels(plan.requestedDB, showPlus: true)
                return ("要 \(wanted) dB 才到目標，但會超過峰值上限，只加 \(gain) → \(lufs ?? "—")。", true)
            }
            return ("\(gain) → \(lufs ?? "—")，\(peak)。", false)
        case .peak:
            return ("\(gain) → \(peak)" + (lufs.map { "，\($0)。" } ?? "。"), false)
        case .manual:
            if plan.willClip {
                return ("\(gain) → \(peak)，超過 0 dB 會爆音。", true)
            }
            return ("\(gain) → \(peak)" + (lufs.map { "，\($0)。" } ?? "。"), false)
        }
    }

    // MARK: 輸出

    private var outputRow: some View {
        @Bindable var app = app
        return HStack(spacing: 8) {
            rowLabel("輸出")
            Picker("輸出格式", selection: $app.chosenFormat) {
                Text("與來源相同（\(sourceFormatName)）").tag(OutputFormat?.none)
                Divider()
                ForEach(OutputFormat.allCases) { format in
                    Text(format.displayName).tag(OutputFormat?.some(format))
                }
            }
            .labelsHidden()
            .frame(width: 176)

            if app.resolvedFormat.isLossy {
                Picker("位元率", selection: $app.bitrate) {
                    ForEach(AppState.bitrateOptions, id: \.self) { rate in
                        Text("\(rate) kbps").tag(rate)
                    }
                }
                .labelsHidden()
                .frame(width: 104)
            }

            Spacer(minLength: 4)

            if app.isExporting {
                ProgressView(value: app.exportProgress)
                    .progressViewStyle(.linear)
                    .frame(width: 56)
            }
            Button("另存新檔…") { app.exportAs() }
                .disabled(app.isExporting)
                .help("自己決定檔名與位置（⇧⌘S）")
            Button("匯出") { app.exportQuick() }
                .buttonStyle(.borderedProminent)
                .disabled(app.isExporting)
                .help("用建議的檔名直接存檔（⌘E）")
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
        let place = app.workspace.url != nil ? "工作空間「\(directory.lastPathComponent)」" : "來源資料夾「\(directory.lastPathComponent)」"
        return "匯出到\(place)：\(name)（同名時自動加序號，不會覆寫）"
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
                    .help("拖曳調整起點")
                    .accessibilityLabel("裁切起點")
                handle(isStart: false)
                    .offset(x: endX)
                    .gesture(dragGesture(isStart: false, inner: inner))
                    .help("拖曳調整終點")
                    .accessibilityLabel("裁切終點")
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
