#if DEBUG
import AppKit

/// 除錯版專用：依命令列參數把 App 擺成指定的狀態，截一張視窗圖後結束。用來在沒有人操作的情況下檢查畫面。
///
/// 參數：
/// - `--snapshot <png>`：截圖存檔位置（有這個參數才會啟動）
/// - `--isolated <資料夾>`：設定與歷史寫到這個資料夾，不動到正式的使用紀錄（截圖與自我測試都必須加）
/// - `--open <檔案>`（可重複）、`--workspace <資料夾>`、`--panels edit,side`、`--tab history|workspace`
/// - `--seek 0.4`、`--trim 0.2,0.8`、`--gain none|loudness|peak|manual`、`--equal 1`
///
/// 每個參數都要帶值。落單的參數會被 AppKit 當成要開啟的文件。
/// - `--appearance dark|light`、`--delay 2.0`
/// - `--late-panels edit,side`：檔案載入完成後，才依序按 ⌘1、⌘2 打開面板，和使用者啟動 App 之後的操作相同
/// - `--settings 1`：打開設定視窗，截設定視窗的圖；`--choose-language en|zh-Hant|zh-Hans|ja` 另外選一個語言（只寫進隔離的設定）
/// - `--badge-info 1`：打開影片標籤的說明，截那個彈出視窗的圖
/// - `--zoom selection|<倍率>`：放大裁切條到選取範圍，或以播放位置為準放大指定的倍數
/// - `--type-start <文字>`：點進裁切的起點欄位並輸入文字，不套用，用來看輸入中的樣子
/// - `--export 1`：截圖前匯出一次（存進工作空間），畫面上會有儲存完成的訊息
/// - `--menu <txt>`：把選單的文字寫成文字檔
/// - `--restart-to <png>`：截圖後走一次「立即重新啟動」，由重新啟動的 App 截第二張圖
///
/// 介面語言用系統的啟動參數指定，不寫進設定：`-AppleLanguages "(ja)"`。
/// 其他設定也可以這樣帶，例如視窗左欄寬度 `-window.leftWidth 580`。
/// - `--selftest <樣本資料夾> --selftest-work <暫存資料夾>`：靜音跑一遍 `SelfTest`，結果印到標準錯誤
@MainActor
enum DebugHarness {
    /// 在 App 開始處理開檔要求之前呼叫：截圖模式不自動播放，自我測試則靜音。
    static func prepare() {
        if AppEnvironment.value(after: "--snapshot") != nil {
            AppState.shared.disableAutoplayForTesting()
        }
        if AppEnvironment.value(after: "--selftest") != nil {
            AppState.shared.setVolume(0)
        }
    }

    static func runIfRequested() {
        if let samples = AppEnvironment.value(after: "--selftest"),
           let work = AppEnvironment.value(after: "--selftest-work") {
            guard AppEnvironment.isolatedRoot != nil else {
                FileHandle.standardError.write(Data("自我測試必須搭配 --isolated\n".utf8))
                NSApp.terminate(nil)
                return
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 600_000_000)
                await SelfTest.run(samples: URL(fileURLWithPath: samples, isDirectory: true),
                                   work: URL(fileURLWithPath: work, isDirectory: true))
                NSApp.terminate(nil)
            }
            return
        }
        guard let output = AppEnvironment.value(after: "--snapshot") else { return }
        guard AppEnvironment.isolatedRoot != nil else {
            // 沒有隔離就會讀寫正式的歷史紀錄與設定。
            FileHandle.standardError.write(Data("截圖必須搭配 --isolated\n".utf8))
            NSApp.terminate(nil)
            return
        }
        let arguments = AppEnvironment.arguments
        let app = AppState.shared

        if let appearance = AppEnvironment.value(after: "--appearance") {
            NSApp.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
        }
        if let workspace = AppEnvironment.value(after: "--workspace") {
            app.workspace.setCurrent(URL(fileURLWithPath: workspace, isDirectory: true))
        }
        let files = arguments.indices
            .filter { arguments[$0] == "--open" && $0 + 1 < arguments.count }
            .map { URL(fileURLWithPath: arguments[$0 + 1]) }
        let panels = Set((AppEnvironment.value(after: "--panels") ?? "").split(separator: ",").map(String.init))
        let delay = Double(AppEnvironment.value(after: "--delay") ?? "") ?? 2.0

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !files.isEmpty { app.open(urls: files) }
            if panels.contains("edit") != app.showEdit { app.toggleEdit() }
            if let tab = AppEnvironment.value(after: "--tab").flatMap(SideTab.init(rawValue:)) {
                app.setSideTab(tab)
            }
            if panels.contains("side") != app.showSide { app.toggleSide() }
            if AppEnvironment.value(after: "--equal") == "1" { app.setEqualLoudness(true) }
            if let gain = AppEnvironment.value(after: "--gain").flatMap(GainChoice.init(rawValue:)) {
                app.setGainChoice(gain)
            }

            try? await Task.sleep(nanoseconds: 800_000_000)
            if let trim = AppEnvironment.value(after: "--trim") {
                let parts = trim.split(separator: ",").compactMap { Double($0) }
                if parts.count == 2 {
                    app.setTrimStart(fraction: parts[0])
                    app.setTrimEnd(fraction: parts[1])
                }
            }
            if let seek = AppEnvironment.value(after: "--seek").flatMap(Double.init) {
                app.seek(toFraction: seek)
            }

            if let zoom = AppEnvironment.value(after: "--zoom") {
                if let factor = Double(zoom) {
                    app.pinchTrim(magnification: factor - 1, at: app.progress)
                } else {
                    app.zoomTrimToSelection()
                }
            }

            if let late = AppEnvironment.value(after: "--late-panels") {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                for panel in late.split(separator: ",") {
                    _ = panel == "edit"
                        ? pressCommand("1", keyCode: 18)
                        : pressCommand("2", keyCode: 19)
                }
            }
            let showsSettings = AppEnvironment.value(after: "--settings") == "1"
            if showsSettings {
                if let code = AppEnvironment.value(after: "--choose-language"), AppEnvironment.isolatedRoot != nil {
                    LanguageSetting.current = AppLanguage(rawValue: code)
                }
                _ = pressCommand(",", keyCode: 43)
            }
            if let text = AppEnvironment.value(after: "--type-start"),
               let field = app.windowController.window?.contentView.flatMap({ TrimTimeNSField.find(isStart: true, in: $0) }) {
                field.beginEditing()
                field.currentEditor()?.string = text
            }
            if AppEnvironment.value(after: "--export") == "1" { app.exportQuick() }

            try? await Task.sleep(nanoseconds: UInt64(max(0.1, delay - 1.2) * 1_000_000_000))
            if let menu = AppEnvironment.value(after: "--menu") { dumpMenu(to: URL(fileURLWithPath: menu)) }
            let window: NSWindow?
            if showsSettings {
                window = settingsWindow
            } else if AppEnvironment.value(after: "--badge-info") == "1" {
                window = NSApp.windows.first { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
            } else {
                window = app.windowController.window
            }
            capture(window, to: URL(fileURLWithPath: output))

            if let second = AppEnvironment.value(after: "--restart-to"), let root = AppEnvironment.isolatedRoot {
                var openArguments = ["-g", "-n", Bundle.main.bundlePath, "--args",
                                     "--isolated", root.path, "--snapshot", second]
                if let language = AppEnvironment.value(after: "-AppleLanguages") {
                    openArguments += ["-AppleLanguages", language]
                }
                AppRestart.restart(openArguments: openArguments)
                return
            }
            NSApp.terminate(nil)
        }
    }

    /// 設定視窗。沒有打開時為 nil。
    static var settingsWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }
    }

    static func keyEvent(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags,
                         window: NSWindow?) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode)
    }

    /// 按下選單的 ⌘ 快捷鍵，和使用者操作走同一條路。
    private static func pressCommand(_ key: String, keyCode: UInt16) -> Bool {
        guard let event = keyEvent(key, keyCode: keyCode, modifiers: .command,
                                   window: AppState.shared.windowController.window) else { return false }
        return NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
    }

    /// 列出選單的文字。選單不會出現在視窗截圖裡，用這份清單檢查翻譯。
    private static func dumpMenu(to url: URL) {
        var lines: [String] = []
        func walk(_ menu: NSMenu, depth: Int) {
            for item in menu.items {
                lines.append(String(repeating: "  ", count: depth) + (item.isSeparatorItem ? "---" : item.title))
                if let submenu = item.submenu { walk(submenu, depth: depth + 1) }
            }
        }
        NSApp.mainMenu.map { walk($0, depth: 0) }
        try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
    }

    private static func log(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    private static func capture(_ window: NSWindow?, to url: URL) {
        guard let window, window.isVisible, let content = window.contentView
        else {
            let listing = NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) frame=\($0.frame)" }
            log("找不到可截圖的視窗：\(listing)")
            return
        }
        // 取視窗最外層的檢視，把標題列與工具列一起截進來。
        let view = content.superview ?? content
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: url)
        let size = window.contentLayoutRect.size
        log("snapshot \(Int(view.bounds.width))x\(Int(view.bounds.height)) content \(Int(size.width))x\(Int(size.height))")
    }
}
#endif
