import AppKit

/// 主視窗的單鍵快捷鍵（不必按 ⌘ 的那些）：空白鍵、Return、方向鍵、L、G、I、O。
///
/// 不做成選單的快捷鍵，而是在按鍵送出前自己判斷，原因有三個：
/// - 只在主視窗作用。存檔對話框、彈出視窗裡打字不受影響。
/// - 以按鍵的位置（keyCode）判斷，切到注音等中文輸入法時一樣有效。
/// - 不受選單項目啟用狀態的影響。
@MainActor
enum KeyShortcuts {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated { handle(event) }
            return handled ? nil : event
        }
    }

    /// 處理一個按鍵事件。回傳 true 表示已經處理，不要再往下送。
    static func handle(_ event: NSEvent) -> Bool {
        let app = AppState.shared
        guard event.type == .keyDown,
              let window = event.window, window === app.windowController.window,
              window.attachedSheet == nil
        else { return false }
        // 選單上的放大是 ⌘+，但多數鍵盤的加號要按 Shift；和其他 App 一樣，⌘= 也算。
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers == "=" {
            app.zoomTrimIn()
            return true
        }
        // 正在輸入文字時不攔截。
        if window.firstResponder is NSText { return false }

        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let shift = modifiers == .shift
        guard modifiers.isEmpty || shift else { return false }

        switch (event.keyCode, shift) {
        case (Key.space, false): app.togglePlay()
        case (Key.return, false), (Key.keypadEnter, false): app.restart()
        case (Key.left, _): app.skip(direction: -1, fine: shift)
        case (Key.right, _): app.skip(direction: 1, fine: shift)
        case (Key.up, false): app.step(-1)
        case (Key.down, false): app.step(1)
        case (Key.l, false): app.setLoop(!app.loop)
        case (Key.g, false): app.setEqualLoudness(!app.equalLoudness)
        case (Key.i, false): app.setTrimStartAtPlayhead()
        case (Key.o, false): app.setTrimEndAtPlayhead()
        default: return false
        }
        return true
    }

    /// 按鍵位置的代碼（美式鍵盤的排列）。
    enum Key {
        static let space: UInt16 = 49
        static let `return`: UInt16 = 36
        static let keypadEnter: UInt16 = 76
        static let left: UInt16 = 123
        static let right: UInt16 = 124
        static let down: UInt16 = 125
        static let up: UInt16 = 126
        static let l: UInt16 = 37
        static let g: UInt16 = 5
        static let i: UInt16 = 34
        static let o: UInt16 = 31
    }
}
