import AppKit
import SwiftUI

/// 裁切條：縮小的波形，加上可拖曳的起點與終點把手。可以放大與捲動，細看切點附近的波形。
struct TrimStrip: View {
    @Environment(AppState.self) private var app
    @GestureState private var isDraggingHandle = false
    /// 拖曳指示條時，按下的地方離滑塊左緣多遠。
    @State private var thumbGrab: Double?

    /// 把手的寬度。波形左右各留這麼寬，把手在兩端時才不會被切掉。
    private static let handleWidth: CGFloat = 10
    /// 放大時，波形下方讓給捲動指示條的高度。
    private static let scrollerHeight: CGFloat = 9

    private static let style: WaveformRenderer.Style = {
        var style = WaveformRenderer.Style()
        style.barWidth = 1.5
        style.gap = 1
        style.dimOutsideSelection = true
        return style
    }()

    var body: some View {
        GeometryReader { geometry in
            let inner = max(1, geometry.size.width - Self.handleWidth * 2)
            let height = geometry.size.height
            let isZoomed = !app.trimZoom.viewport.isWhole
            let waveHeight = height - 8 - (isZoomed ? Self.scrollerHeight - 2 : 0)

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                    .background(TrimStripEvents(app: app, inset: Self.handleWidth))

                waveform
                    .frame(width: inner, height: waveHeight)
                    .offset(x: Self.handleWidth, y: 4)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { app.seekInTrim(position: Double($0.location.x / inner), scrubbing: true) }
                            .onEnded { app.seekInTrim(position: Double($0.location.x / inner), scrubbing: false) }
                    )

                if isZoomed {
                    scroller(width: inner)
                        .offset(x: Self.handleWidth, y: height - Self.scrollerHeight)
                }

                outline(inner: inner, height: height)

                handle(isStart: true, inner: inner)
                    .help("Drag to adjust the start")
                    .accessibilityLabel("Trim Start")
                handle(isStart: false, inner: inner)
                    .help("Drag to adjust the end")
                    .accessibilityLabel("Trim End")
            }
            .onChange(of: inner, initial: true) {
                app.trimZoom.setBars(Double(inner / (Self.style.barWidth + Self.style.gap)))
            }
        }
        // 放開或手勢被系統中斷時都會走到這裡。
        .onChange(of: isDraggingHandle) { if !isDraggingHandle { app.endTrimDrag() } }
        .onDisappear { app.endTrimDrag() }
    }

    // MARK: 波形

    private var waveform: some View {
        let viewport = app.trimZoom.viewport
        let detail = app.trimZoom.detail
        return Canvas { context, size in
            if viewport.isWhole {
                WaveformRenderer.draw(&context, size: size, waveform: app.track?.waveform,
                                      progress: app.progress, selection: app.selectionFraction, style: Self.style)
            } else {
                let count = Double(size.width / (Self.style.barWidth + Self.style.gap))
                let overview = app.track?.waveform.map { WaveformTile(overview: $0, total: viewport.total) }
                let bars = WaveformBars.bars(viewport: viewport, count: count, overview: overview, detail: detail)
                WaveformRenderer.drawZoomed(&context, size: size, bars: bars, position: app.position,
                                            selection: app.selectionRange, style: Self.style)
            }
            guard viewport.contains(Double(app.position)) else { return }
            let x = CGFloat(viewport.position(of: Double(app.position))) * size.width
            context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)),
                         with: .color(.primary.opacity(0.8)))
        }
    }

    // MARK: 選取範圍與把手

    /// 裁切點在裁切條上的位置。
    private func x(_ frame: Int64, inner: CGFloat) -> CGFloat {
        Self.handleWidth + CGFloat(app.trimZoom.viewport.position(of: Double(frame))) * inner
    }

    /// 選取範圍的外框。跨出畫面的那一側畫到裁切條外面再切掉，看起來才不會像是終點。
    private func outline(inner: CGFloat, height: CGFloat) -> some View {
        let viewport = app.trimZoom.viewport
        let width = inner + Self.handleWidth * 2
        let left = viewport.contains(Double(app.trimStart)) ? x(app.trimStart, inner: inner) : -20
        let right = viewport.contains(Double(app.trimEnd)) ? x(app.trimEnd, inner: inner) : width + 20
        let isVisible = Double(app.trimStart) <= viewport.end && Double(app.trimEnd) >= viewport.start
        return Color.clear
            .frame(width: width, height: height)
            .overlay(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .frame(width: max(2, right - left), height: height)
                    .offset(x: left)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(false)
    }

    private func handle(isStart: Bool, inner: CGFloat) -> some View {
        let frame = isStart ? app.trimStart : app.trimEnd
        let isVisible = app.trimZoom.viewport.contains(Double(frame))
        let edge = isVisible ? x(frame, inner: inner) : 0
        return UnevenRoundedRectangle(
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
        .offset(x: isStart ? edge - Self.handleWidth : edge)
        .gesture(
            // 以按下時的位置加上位移來算，把手不會在按下的瞬間跳動。
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .updating($isDraggingHandle) { _, isDragging, _ in isDragging = true }
                .onChanged {
                    app.dragTrimHandle(isStart: isStart, translation: Double($0.translation.width), width: Double(inner))
                }
        )
        // 看不到時留在原處但不接受操作，拖曳途中才不會被中斷。
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(isVisible)
        .accessibilityHidden(!isVisible)
    }

    // MARK: 捲動指示條

    /// 標出目前看的是整個檔案的哪一段，可以拖曳；點滑塊以外的地方會把滑塊移過去。
    private func scroller(width: CGFloat) -> some View {
        let viewport = app.trimZoom.viewport
        let thumb = viewport.thumb(trackWidth: Double(width))
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.primary.opacity(0.08))
                .frame(width: width, height: 3)
            Capsule()
                .fill(Color.primary.opacity(0.45))
                .frame(width: CGFloat(thumb.width), height: 3)
                .offset(x: CGFloat(thumb.x))
        }
        .frame(width: width, height: Self.scrollerHeight)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let pressed = Double(value.startLocation.x)
                    let grab = thumbGrab ?? (pressed >= thumb.x && pressed <= thumb.x + thumb.width
                        ? pressed - thumb.x : thumb.width / 2)
                    if thumbGrab == nil { thumbGrab = grab }
                    app.trimZoom.scroll(toThumbX: Double(value.location.x) - grab, trackWidth: Double(width))
                }
                .onEnded { _ in thumbGrab = nil }
        )
        .help("Drag to move along the file")
        .accessibilityElement()
        .accessibilityLabel("Visible Part of the File")
        .accessibilityValue(Text(verbatim: Format.time(viewport.start / app.sampleRate) + " – "
                                 + Format.time(viewport.end / app.sampleRate)))
        .accessibilityAdjustableAction { app.scrollTrim(bySpans: $0 == .increment ? 0.5 : -0.5) }
    }
}

/// 裁切條的縮放按鈕，讓沒有觸控板的人也能縮放。
struct TrimZoomButtons: View {
    @Environment(AppState.self) private var app

    private static let buttonWidth: CGFloat = 24
    static let width = buttonWidth * 4

    var body: some View {
        let viewport = app.trimZoom.viewport
        HStack(spacing: 0) {
            button("minus.magnifyingglass", label: "Zoom Out", help: "Zoom out of the trim waveform (⌘−)",
                   isEnabled: !viewport.isWhole) { app.zoomTrimOut() }
            button("plus.magnifyingglass", label: "Zoom In",
                   help: "Zoom in on the trim waveform (⌘+). You can also pinch, and scroll to move.",
                   isEnabled: !viewport.isAtMaximumZoom) { app.zoomTrimIn() }
            button("arrow.up.left.and.down.right.magnifyingglass", label: "Zoom to Selection",
                   help: "Zoom to the selected range", isEnabled: app.canZoomTrimToSelection) {
                // 點欄位以外的地方本來就會套用輸入的時間，先套用才會放大到新的範圍。
                app.pendingInput?.endEditing(commit: true)
                app.zoomTrimToSelection()
            }
            button("arrow.left.and.right", label: "Show Whole File", help: "Show the whole file (⌘0)",
                   isEnabled: !viewport.isWhole) { app.showWholeFileInTrim() }
        }
        .fixedSize()
    }

    private func button(_ systemImage: String, label: LocalizedStringKey, help: LocalizedStringKey,
                        isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isEnabled ? Color.secondary : Color.secondary.opacity(0.4))
                .frame(width: Self.buttonWidth, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(help)
        .accessibilityLabel(label)
    }
}

/// 接收裁切條上的捲動與捏合。
///
/// SwiftUI 沒有捲動事件的手勢，所以用事件監聽器，只處理游標在裁切條上的事件；其他地方（例如側邊面板的清單）照舊。
private struct TrimStripEvents: NSViewRepresentable {
    let app: AppState
    let inset: CGFloat

    func makeNSView(context: Context) -> TrimStripEventView { TrimStripEventView(app: app, inset: inset) }
    func updateNSView(_ view: TrimStripEventView, context: Context) {}
}

final class TrimStripEventView: NSView {
    private let app: AppState
    private let inset: CGFloat
    private var monitor: Any?
    /// 觸控板的手勢從哪裡開始就屬於哪裡，中途（包括放開後的慣性捲動）移到別處也不換人。
    private var ownsScroll = false
    private var ownsPinch = false

    init(app: AppState, inset: CGFloat) {
        self.app = app
        self.inset = inset
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return handled ? nil : event
        }
    }

    /// 回傳 true 表示已經處理，不要再往下送。
    func handle(_ event: NSEvent) -> Bool {
        guard event.window === window, app.track != nil else { return false }
        let point = convert(event.locationInWindow, from: nil)
        let isInside = bounds.contains(point)
        let width = max(1, bounds.width - inset * 2)

        if event.type == .magnify {
            if event.phase.contains(.began) { ownsPinch = isInside }
            guard ownsPinch else { return false }
            app.pinchTrim(magnification: Double(event.magnification), at: Double((point.x - inset) / width))
            return true
        }

        if event.phase.contains(.began) || event.phase.contains(.mayBegin) { ownsScroll = isInside }
        // 一般滑鼠的滾輪沒有階段，每一格都看游標在哪裡。
        let isWheel = event.phase.isEmpty && event.momentumPhase.isEmpty
        guard isWheel ? isInside : ownsScroll, !app.trimZoom.viewport.isWhole else { return false }
        // 直向也當成水平捲動。滾輪的單位是行，換算成點。
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        let points = event.hasPreciseScrollingDeltas ? delta : delta * 24
        if points != 0 { app.scrollTrim(bySpans: -Double(points / width)) }
        return true
    }
}
