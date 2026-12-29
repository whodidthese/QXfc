import AppKit
import SwiftUI

/// 編輯面板裡可以直接輸入時間的欄位（裁切的起點或終點）。
///
/// 不用 SwiftUI 的 `TextField`：這裡要精確決定何時可以取得焦點（單鍵快捷鍵才不會失效）、
/// 何時套用、何時捨棄，而且要在匯出之前同步套用。
struct TrimTimeField: View {
    @Environment(AppState.self) private var app
    @State private var isEditing = false

    let isStart: Bool
    let label: String
    let help: LocalizedStringKey

    var body: some View {
        FieldRepresentable(
            isStart: isStart, label: label,
            text: Self.text(app, isStart: isStart),
            // 寬度照這個檔案最長的時間算，輸入或拖曳時欄位不會忽寬忽窄。
            widest: [Format.time(app.duration)] + (app.duration >= 3600 ? ["00:00.00"] : []),
            isEditing: $isEditing)
            .fixedSize()
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(isEditing ? Color.accentColor : Color.primary.opacity(0.12),
                                  lineWidth: isEditing ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
            .help(help)
    }

    fileprivate static func text(_ app: AppState, isStart: Bool) -> String {
        Format.time(Double(isStart ? app.trimStart : app.trimEnd) / app.sampleRate)
    }

    private struct FieldRepresentable: NSViewRepresentable {
        @Environment(AppState.self) private var app
        let isStart: Bool
        let label: String
        let text: String
        let widest: [String]
        @Binding var isEditing: Bool

        func makeNSView(context: Context) -> TrimTimeNSField {
            let field = TrimTimeNSField(app: app, isStart: isStart)
            field.setAccessibilityLabel(label)
            return field
        }

        func updateNSView(_ field: TrimTimeNSField, context: Context) {
            field.onEditingChanged = { isEditing = $0 }
            field.isEnabled = context.environment.isEnabled
            field.textColor = context.environment.isEnabled ? .labelColor : .disabledControlTextColor
            field.showCurrentValue()
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: TrimTimeNSField, context: Context) -> CGSize? {
            nsView.size(fitting: widest + [text])
        }

        static func dismantleNSView(_ field: TrimTimeNSField, coordinator: ()) {
            field.endEditing(commit: false)
        }
    }
}

/// 時間欄位本體。套用與捨棄都由 `endEditing(commit:)` 處理，結束後焦點還給視窗。
final class TrimTimeNSField: NSTextField, NSTextFieldDelegate, PendingInput {
    let isStart: Bool
    var onEditingChanged: ((Bool) -> Void)?
    private(set) var isEditingTime = false

    private let app: AppState
    private var originalText = ""
    private var allowsFocus = false
    /// 編輯中在欄位外按下了滑鼠，等那次點擊處理完就套用並離開。
    private var clickedOutside = false
    private var mouseMonitor: Any?

    init(app: AppState, isStart: Bool) {
        self.app = app
        self.isStart = isStart
        super.init(frame: .zero)
        let size = NSFont.preferredFont(forTextStyle: .callout).pointSize
        font = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        isEditable = true
        isSelectable = true
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        usesSingleLineMode = true
        cell?.isScrollable = true
        cell?.wraps = false
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 編輯中不覆寫使用者正在輸入的文字。
    func showCurrentValue() {
        guard !isEditingTime else { return }
        let text = TrimTimeField.text(app, isStart: isStart)
        if stringValue != text { stringValue = text }
    }

    func size(fitting texts: [String]) -> CGSize {
        let attributes: [NSAttributedString.Key: Any] = [.font: font as Any]
        let width = texts.map { ($0 as NSString).size(withAttributes: attributes).width }.max() ?? 0
        // 文字欄位的左右各有 2 點內距，再留 1 點給游標。
        return CGSize(width: ceil(width) + 5, height: intrinsicContentSize.height)
    }

    // MARK: 取得焦點

    // 視窗出現或版面改變時，系統會自動把焦點交給第一個文字欄位，單鍵快捷鍵就全部失效。
    // 所以只在使用者點了欄位、按 Tab，或輔助使用功能要求時才接受焦點。
    override var acceptsFirstResponder: Bool {
        super.acceptsFirstResponder && (isEditingTime || allowsFocus || isTabPressed)
    }

    private var isTabPressed: Bool {
        guard let event = NSApp.currentEvent, event.type == .keyDown else { return false }
        return event.window === window && event.keyCode == 48
    }

    override func becomeFirstResponder() -> Bool {
        guard acceptsFirstResponder else { return false }
        showCurrentValue()
        let text = stringValue
        guard super.becomeFirstResponder() else { return false }
        originalText = text
        isEditingTime = true
        clickedOutside = false
        app.pendingInput = self
        watchMouse()
        onEditingChanged?(true)
        return true
    }

    func beginEditing() {
        guard isEnabled, !isEditingTime, let window else { return }
        allowsFocus = true
        defer { allowsFocus = false }
        if window.makeFirstResponder(self) { currentEditor()?.selectAll(nil) }
    }

    override func mouseDown(with event: NSEvent) {
        if isEditingTime {
            super.mouseDown(with: event)
        } else {
            beginEditing()
        }
    }

    override func setAccessibilityFocused(_ accessibilityFocused: Bool) {
        if accessibilityFocused { beginEditing() } else { endEditing(commit: true) }
    }

    // MARK: 結束編輯

    func endEditing(commit: Bool) {
        guard isEditingTime else { return }
        let typed = currentEditor()?.string ?? stringValue
        finish(typed: commit ? typed : nil) { window?.makeFirstResponder(nil) }
    }

    /// 焦點被別的東西拿走時會走到這裡；自己結束的編輯已經處理過，不會重複套用。
    override func textDidEndEditing(_ notification: Notification) {
        let typed = currentEditor()?.string ?? stringValue
        finish(typed: typed) { super.textDidEndEditing(notification) }
    }

    /// `typed` 為 nil 表示捨棄。`release` 是真正讓出焦點的動作。
    private func finish(typed: String?, release: () -> Void) {
        let wasEditing = isEditingTime
        isEditingTime = false
        if wasEditing {
            if app.pendingInput === self { app.pendingInput = nil }
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
            mouseMonitor = nil
            clickedOutside = false
        }
        release()
        // 顯示的時間比實際的取樣點粗，沒改過文字就不能套用，否則裁切點會被移動。
        if wasEditing, let typed, typed != originalText, let seconds = Format.parseTime(typed) {
            app.setTrim(seconds: seconds, isStart: isStart)
        }
        showCurrentValue()
        if wasEditing { onEditingChanged?(false) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            endEditing(commit: true)
        case #selector(NSResponder.cancelOperation(_:)):
            endEditing(commit: false)
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            // 只有起、迄兩欄，往前往後都是另一欄。
            let other = window?.contentView.flatMap { Self.find(isStart: !isStart, in: $0) }
            endEditing(commit: true)
            other?.beginEditing()
        default:
            return false
        }
        return true
    }

    static func find(isStart: Bool, in view: NSView) -> TrimTimeNSField? {
        if let field = view as? TrimTimeNSField, field.isStart == isStart { return field }
        return view.subviews.lazy.compactMap { find(isStart: isStart, in: $0) }.first
    }

    // MARK: 點擊欄位以外的地方

    // macOS 點到空白處或波形時不會收回文字欄位的焦點，快捷鍵會一直失效，所以自己處理。
    // 要等那次點擊的動作做完才套用：按「重設」、設起點終點、拖曳把手時，輸入中的文字必須捨棄，
    // 那些動作會先呼叫 `endEditing(commit: false)`。
    private func watchMouse() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated { self?.mouseEvent(event) }
            return event
        }
    }

    private func mouseEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            clickedOutside = event.window === window && !bounds.contains(convert(event.locationInWindow, from: nil))
            // 有些控制項（例如彈出選單）會自己收走放開滑鼠的事件，用這個補上。
            if clickedOutside { leaveIfMouseUpWasConsumed() }
        } else if clickedOutside {
            DispatchQueue.main.async { [weak self] in self?.leaveAfterClick() }
        }
    }

    private func leaveIfMouseUpWasConsumed() {
        // 預設模式要等控制項自己的追蹤迴圈結束後才會執行。
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                let stillComing = NSEvent.pressedMouseButtons & 1 != 0
                    || NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: false) != nil
                if !stillComing { self?.leaveAfterClick() }
            }
        }
    }

    private func leaveAfterClick() {
        if clickedOutside { endEditing(commit: true) }
    }
}
