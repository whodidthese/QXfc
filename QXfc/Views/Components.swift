import SwiftUI

/// 工具列與播放列上的圖示開關。開啟時以強調色顯示。
struct IconToggle: View {
    let systemImage: String
    let help: LocalizedStringKey
    let isOn: Bool
    var size: CGFloat = 28
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.5, weight: .medium))
                .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isOn ? Color.accentColor.opacity(0.16) : Color.primary.opacity(hovering ? 0.08 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// 分段選擇器，寬度由每一段的文字決定。
///
/// 不用 SwiftUI 的 `.pickerStyle(.segmented)`：它把每一段做成一樣寬，需要的寬度是「最寬的一段 × 段數」。
/// 外框給得比這個窄時，剛開面板的那次排版可能沿用需要的寬度，往左右溢出，蓋到旁邊的標籤。
struct SegmentedPicker<Option: Equatable>: NSViewRepresentable {
    let label: String
    let options: [Option]
    let title: (Option) -> String
    let selection: Option
    let onSelect: (Option) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: options.map(title), trackingMode: .selectOne,
            target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        control.segmentDistribution = .fit
        control.setAccessibilityLabel(label)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.onChange = { index in
            if options.indices.contains(index) { onSelect(options[index]) }
        }
        control.selectedSegment = options.firstIndex(of: selection) ?? -1
        control.isEnabled = context.environment.isEnabled
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    @MainActor
    final class Coordinator: NSObject {
        var onChange: ((Int) -> Void)?

        @objc func changed(_ sender: NSSegmentedControl) {
            onChange?(sender.selectedSegment)
        }
    }
}

/// 用加減鈕調整的數值，不需要鍵盤輸入，焦點不會被文字欄位搶走。
struct ValueStepper: View {
    let label: LocalizedStringKey
    let value: Double
    let step: Double
    let format: (Double) -> String
    let onChange: (Double) -> Void

    var body: some View {
        HStack(spacing: 0) {
            stepButton("minus", delta: -step)
            VStack(spacing: 0) {
                Text(format(value))
                    .font(.callout.monospacedDigit().weight(.medium))
                Text(label)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(minWidth: 62)
            stepButton("plus", delta: step)
        }
        .padding(.horizontal, 2)
        .frame(height: 30)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(format(value))
        .accessibilityAdjustableAction { direction in
            onChange(value + (direction == .increment ? step : -step))
        }
    }

    private func stepButton(_ systemImage: String, delta: Double) -> some View {
        Button {
            onChange(value + delta)
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
    }
}

/// 小標籤：圖示加一段短文字。
struct Chip: View {
    var systemImage: String?
    let text: String
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.caption.monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(tint.opacity(0.12), in: Capsule())
        .fixedSize()
    }
}

/// 視窗上方的短暫訊息。
struct ToastView: View {
    let toast: Toast
    let onReveal: (URL) -> Void
    let onPlay: (URL) -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(toast.isError ? Color.orange : Color.green)
            Text(toast.message)
                .font(.callout)
                .lineLimit(2)
            if let url = toast.fileURL {
                Button("Play") { onPlay(url) }
                    .buttonStyle(.link)
                Button("Show in Finder") { onReveal(url) }
                    .buttonStyle(.link)
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss Message")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        .padding(.horizontal, 16)
    }
}
