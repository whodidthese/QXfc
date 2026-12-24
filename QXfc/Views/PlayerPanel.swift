import SwiftUI

/// 面板 A：波形與播放控制。
struct PlayerPanel: View {
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let track = app.track {
                    WaveformView(
                        waveform: track.waveform,
                        progress: app.progress,
                        duration: app.duration,
                        selection: app.showEdit && app.isTrimmed ? app.selectionFraction : nil
                    ) { fraction, scrubbing in
                        app.seek(toFraction: fraction, scrubbing: scrubbing)
                    }
                    .overlay(alignment: .topLeading) {
                        if track.info.hasVideo { VideoBadge() }
                    }
                } else {
                    EmptyState(isLoading: app.isLoading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 16)
            .padding(.top, 10)

            TransportBar()
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .frame(minHeight: Layout.compactHeight)
    }
}

private struct EmptyState: View {
    let isLoading: Bool

    var body: some View {
        VStack(spacing: 6) {
            if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "waveform")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("Drop an audio file here to start listening")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("Or press ⌘O to open, ⌘V to paste")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        )
    }
}

/// 影片檔的提示：只播放音軌，需要純聲音檔要另存。
private struct VideoBadge: View {
    @Environment(AppState.self) private var app
    @State private var showInfo = false

    var body: some View {
        Button {
            showInfo.toggle()
        } label: {
            Chip(systemImage: "film", text: String(localized: "Video"), tint: .orange)
        }
        .buttonStyle(.plain)
        .help("This is a video file. QXfc plays only its audio track. To get an audio-only file, use Save As.")
        .popover(isPresented: $showInfo, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Label("This is a video file", systemImage: "film")
                    .font(.headline)
                Text("QXfc plays only its audio track and doesn’t show the picture.\nTo get an audio-only file, save it in an audio format.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Save Audio Only…") {
                    showInfo = false
                    app.exportAs()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(14)
            .frame(width: 260, alignment: .leading)
        }
        #if DEBUG
        .onAppear { showInfo = AppEnvironment.value(after: "--badge-info") == "1" }
        #endif
    }
}

/// 播放列：播放鍵、循環、時間、響度、等響度試聽、音量。
private struct TransportBar: View {
    @Environment(AppState.self) private var app

    var body: some View {
        HStack(spacing: 10) {
            Button {
                app.togglePlay()
            } label: {
                Image(systemName: app.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(app.track == nil ? 0.4 : 1), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(app.track == nil)
            .help("Play/Pause (Space)")
            .accessibilityLabel(app.isPlaying ? "Pause" : "Play")

            IconToggle(systemImage: "repeat", help: "Loop (L)", isOn: app.loop) {
                app.setLoop(!app.loop)
            }

            HStack(spacing: 4) {
                Text(Format.time(app.positionSeconds))
                    .foregroundStyle(.primary)
                Text("/ " + Format.time(app.duration))
                    .foregroundStyle(.secondary)
            }
            .font(.system(.callout, design: .rounded).monospacedDigit())
            .lineLimit(1)
            .fixedSize()

            Spacer(minLength: 6)

            if app.track != nil {
                LoudnessChip(loudness: app.track?.loudness)
            }

            EqualLoudnessToggle()

            HStack(spacing: 5) {
                Image(systemName: volumeIcon)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Slider(value: Binding(get: { app.volume }, set: { app.setVolume($0) }), in: 0...1)
                    .controlSize(.small)
                    .frame(width: 72)
                    .accessibilityLabel("Volume")
            }
            .help("Volume")
        }
    }

    private var volumeIcon: String {
        switch app.volume {
        case 0: return "speaker.slash.fill"
        case ..<0.34: return "speaker.wave.1.fill"
        case ..<0.67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }
}

/// 顯示整個檔案的響度與峰值。
private struct LoudnessChip: View {
    let loudness: LoudnessResult?

    var body: some View {
        if let loudness {
            ViewThatFits(in: .horizontal) {
                Chip(text: String(localized: "\(lufsText(loudness)) · Peak \(Format.decibels(loudness.truePeakDB)) dB"))
                Chip(text: lufsText(loudness))
            }
            .help(detail(loudness))
        } else {
            Chip(text: String(localized: "Analyzing…"))
        }
    }

    private func lufsText(_ loudness: LoudnessResult) -> String {
        if let integrated = loudness.integratedLUFS {
            return Format.decibels(integrated) + " LUFS"
        }
        if let estimate = loudness.ungatedLUFS {
            return "≈ " + Format.decibels(estimate) + " LUFS"
        }
        return String(localized: "Silent")
    }

    private func detail(_ loudness: LoudnessResult) -> String {
        var lines: [String] = []
        if let integrated = loudness.integratedLUFS {
            lines.append(String(localized: "Integrated loudness: \(Format.decibels(integrated)) LUFS"))
        } else if let estimate = loudness.ungatedLUFS {
            lines.append(String(localized: "Shorter than 0.4 seconds, so standard integrated loudness can’t be measured."))
            lines.append(String(localized: "Estimated loudness of the whole file: \(Format.decibels(estimate)) LUFS"))
        } else {
            lines.append(String(localized: "This file is silent."))
        }
        lines.append(String(localized: "True peak: \(Format.decibels(loudness.truePeakDB, digits: 2)) dB"))
        lines.append(String(localized: "Sample peak: \(Format.decibels(loudness.samplePeakDB, digits: 2)) dB"))
        return lines.joined(separator: "\n")
    }
}

/// 等響度試聽的開關。開啟時顯示目前套用的增益。
private struct EqualLoudnessToggle: View {
    @Environment(AppState.self) private var app
    @State private var hovering = false

    var body: some View {
        Button {
            app.setEqualLoudness(!app.equalLoudness)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "ear")
                    .font(.system(size: 12, weight: .medium))
                if app.equalLoudness, let gain = app.auditionGainDB {
                    Text(Format.decibels(gain, showPlus: true) + " dB")
                        .font(.caption.monospacedDigit())
                }
            }
            .foregroundStyle(app.equalLoudness ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 7)
            .frame(minWidth: 28, minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(app.equalLoudness ? Color.accentColor.opacity(0.16) : Color.primary.opacity(hovering ? 0.08 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Loudness match (G): adjusts playback volume to \(Format.decibels(app.targetLUFS)) LUFS for a fair comparison. The file isn’t changed.")
        .accessibilityLabel("Loudness Match")
        .accessibilityAddTraits(app.equalLoudness ? .isSelected : [])
    }
}
