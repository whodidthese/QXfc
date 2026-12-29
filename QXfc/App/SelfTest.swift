#if DEBUG
import AppKit
import AVFoundation

/// 除錯版專用的自我測試：在真正的 App 裡，用程式把主要流程跑一遍並檢查結果。
///
/// 全程靜音，設定與歷史寫在 `--isolated` 指定的資料夾，匯出的檔案寫在 `--selftest-work` 指定的資料夾。
/// 樣本資料夾需要這些檔案：`pink_44k_24bit.wav`、`pluck_96k_f32.wav`、`sfx_short_250ms.wav`、
/// `tone_-20dBFS_stereo.wav`、`video.mp4`、`pink_opus.webm`。
@MainActor
enum SelfTest {
    private static var passed = 0
    private static var failures: [String] = []

    private static func log(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    private static func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        if condition {
            passed += 1
            log("PASS  \(name)")
        } else {
            let line = "FAIL  \(name)  \(detail())"
            failures.append(line)
            log(line)
        }
    }

    private static func wait(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func waitUntil(timeout: Double = 6, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            await wait(0.04)
        }
        return condition()
    }

    private static func keyEvent(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags,
                                 window: NSWindow?) -> NSEvent? {
        DebugHarness.keyEvent(characters, keyCode: keyCode, modifiers: modifiers, window: window)
    }

    /// 編輯面板裡音量列的分段選擇器。編輯面板沒開時為 nil。
    private static func volumePicker() -> NSSegmentedControl? {
        func find(_ view: NSView) -> NSSegmentedControl? {
            if let control = view as? NSSegmentedControl, control.segmentCount == GainChoice.allCases.count {
                return control
            }
            return view.subviews.lazy.compactMap(find).first
        }
        return AppState.shared.windowController.window?.contentView.flatMap(find)
    }

    private static func volumePickerFrame() -> CGRect? {
        volumePicker().map { $0.convert($0.bounds, to: nil) }
    }

    /// 送一個按鍵給主視窗。⌘ 組合鍵交給主選單，單鍵交給 `KeyShortcuts`，和使用者按鍵時走的是同一段程式。
    /// 回傳有沒有被處理。
    private static func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [],
                              in otherWindow: NSWindow? = nil) -> Bool {
        let window = otherWindow ?? AppState.shared.windowController.window
        guard let event = keyEvent(characters, keyCode: keyCode, modifiers: modifiers, window: window) else { return false }
        if modifiers.contains(.command) {
            return NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
        }
        return KeyShortcuts.handle(event)
    }

    private static func arrow(_ key: Int, keyCode: UInt16, shift: Bool = false) -> Bool {
        var modifiers: NSEvent.ModifierFlags = [.numericPad, .function]
        if shift { modifiers.insert(.shift) }
        return press(String(UnicodeScalar(UInt16(key))!), keyCode: keyCode, modifiers: modifiers)
    }

    private static func contentSize() -> CGSize {
        AppState.shared.windowController.window?.contentLayoutRect.size ?? .zero
    }

    private static func same(_ a: URL?, _ b: URL?) -> Bool {
        guard let a, let b else { return false }
        return a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path
    }

    private static func fileStamp(_ url: URL) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
        return "\(size)@\(modified)"
    }

    /// 載入一個檔案，等到它成為目前的檔案而且分析完成。
    private static func load(_ url: URL) async -> Bool {
        let app = AppState.shared
        let previous = app.track?.id
        app.load(url, reorderHistory: false)
        return await waitUntil { app.isCurrent(url) && app.track?.id != previous && app.track?.loudness != nil }
    }

    /// 按「匯出」，等它做完，回傳存好的檔案。
    private static func export() async -> URL? {
        let app = AppState.shared
        app.dismissToast()
        app.exportQuick()
        _ = await waitUntil(timeout: 20) { !app.isExporting && app.toast != nil }
        return app.toast?.fileURL
    }

    // MARK: 裁切時間欄位

    private static func trimField(start: Bool) -> TrimTimeNSField? {
        AppState.shared.windowController.window?.contentView.flatMap { TrimTimeNSField.find(isStart: start, in: $0) }
    }

    /// 送一個按鍵給 App，走完整的路徑：單鍵快捷鍵的監聽器、視窗、取得焦點的欄位。
    private static func type(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        guard let event = keyEvent(characters, keyCode: keyCode, modifiers: modifiers,
                                   window: AppState.shared.windowController.window) else { return }
        NSApp.sendEvent(event)
    }

    private static func pressReturn() { type("\r", keyCode: 36) }
    private static func pressEscape() { type("\u{1B}", keyCode: 53) }
    private static func pressTab() { type("\t", keyCode: 48) }

    private static func mouse(_ kind: NSEvent.EventType, at point: CGPoint, queued: Bool = false) {
        guard let window = AppState.shared.windowController.window,
              let event = NSEvent.mouseEvent(
                with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: kind == .leftMouseUp ? 0 : 1)
        else { return }
        if queued { NSApp.postEvent(event, atStart: false) } else { NSApp.sendEvent(event) }
    }

    private static func click(at point: CGPoint) async {
        // 放開的事件先排進佇列：有些控制項在按下時就進入自己的迴圈等它，等不到會停在那裡。
        mouse(.leftMouseUp, at: point, queued: true)
        mouse(.leftMouseDown, at: point)
        await wait(0.15)
    }

    /// 欄位中心在視窗裡的位置。
    private static func center(_ field: NSView?) -> CGPoint {
        guard let field else { return .zero }
        let frame = field.convert(field.bounds, to: nil)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// 用滑鼠點進欄位，把內容換成指定的文字。不用按鍵打字，才不受使用者目前的輸入法影響。
    private static func edit(start: Bool, _ text: String?) async {
        let field = trimField(start: start)
        await click(at: center(field))
        if let text, let editor = field?.currentEditor() as? NSTextView {
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
        }
    }

    private static func isTyping() -> Bool {
        AppState.shared.windowController.window?.firstResponder is NSText
    }

    private static func trimState() -> String {
        let app = AppState.shared
        return "trim=\(app.trimStart)..<\(app.trimEnd) 起=\(trimField(start: true)?.stringValue ?? "nil") "
            + "迄=\(trimField(start: false)?.stringValue ?? "nil") typing=\(isTyping())"
    }

    /// 開始時要已經載入 8 秒、44.1 kHz 的 `pink`，編輯面板是關著的。
    private static func runTrimInput(pink: URL, pluck: URL, tone: URL, work: URL, workspace: URL) async {
        let app = AppState.shared

        let valid: [(String, Double)] = [
            ("83.25", 83.25), ("1:23.25", 83.25), ("1:02:03.5", 3723.5), ("83", 83), ("0", 0), (" 1:05 ", 65),
            ("90:00", 5400), (".5", 0.5), ("5.", 5), ("１：２３．５", 83.5), ("\u{3000}１２。５", 12.5),
        ]
        for (text, seconds) in valid {
            check("時間解析：「\(text)」", Format.parseTime(text) == seconds, "\(String(describing: Format.parseTime(text)))")
        }
        let invalid = ["", "  ", "abc", "-1", "\u{2212}1", "1:60", "1:60:00", "1:2:3:4", "1:", ":5", "1::2", "1.2.3", "1.5:20",
                       "nan", "inf", "1e3", "0x10", "1 2", "+5"]
        check("時間解析：看不懂的都不接受", invalid.allSatisfy { Format.parseTime($0) == nil },
              "\(invalid.filter { Format.parseTime($0) != nil })")
        let huge = String(repeating: "9", count: 400)
        check("時間解析：極大的數值仍是有限的數字", Format.parseTime(huge)?.isFinite == true
              && Format.parseTime("\(huge):59:59")?.isFinite == true)

        // 焦點：打開面板、載入檔案都不能自動進入欄位。
        app.toggleEdit()
        await wait(0.3)
        check("欄位：打開編輯面板後沒有取得焦點", trimField(start: true) != nil && !isTyping())
        app.windowController.window?.recalculateKeyViewLoop()
        app.windowController.window?.selectNextKeyView(nil)
        check("欄位：系統自動選取時不接受焦點", !isTyping())
        check("欄位：載入檔案", await load(pink))
        app.pause()
        await wait(0.1)
        check("欄位：載入檔案後沒有取得焦點", !isTyping())
        let end = app.frameCount

        // Return 套用，快捷鍵恢復。
        await edit(start: true, "1.10")
        check("欄位：點一下就能輸入", isTyping() && trimField(start: true)?.isEditingTime == true, trimState())
        check("欄位：輸入時單鍵快捷鍵不攔截", !press(" ", keyCode: 49) && !press("l", keyCode: 37))
        pressReturn()
        check("Return：套用，1.10 就是 1.10", app.trimStart == 48_510 && app.trimEnd == end
              && trimField(start: true)?.stringValue == "0:01.10" && !isTyping(), trimState())
        check("Return：不會順便從頭播放", !app.isPlaying)
        type(" ", keyCode: 49)
        check("Return 之後：空白鍵播放", app.isPlaying)
        type(" ", keyCode: 49)
        check("Return 之後：空白鍵暫停", !app.isPlaying)
        app.seek(toFraction: 0.5)
        type("i", keyCode: 34)
        check("Return 之後：I 設起點，欄位跟著變", app.trimStart == app.position && app.trimStart > 100_000, trimState())
        await wait(0.1)
        check("I 之後：欄位顯示新的起點", trimField(start: true)?.stringValue == "0:04.00", trimState())
        await edit(start: false, "０：０６．５")
        pressReturn()
        check("Return：全形數字", app.trimEnd == 286_650 && trimField(start: false)?.stringValue == "0:06.50", trimState())

        // Esc 放棄。
        var before = app.selectionRange
        await edit(start: true, "2")
        pressEscape()
        check("Esc：放棄修改並離開", app.selectionRange == before && trimField(start: true)?.stringValue == "0:04.00"
              && !isTyping(), trimState())

        // 看不懂的輸入。
        var rejected = true
        for text in ["", "abc", "-1", "1:75", "inf"] {
            await edit(start: true, text)
            pressReturn()
            rejected = rejected && app.selectionRange == before && trimField(start: true)?.stringValue == "0:04.00" && !isTyping()
        }
        check("無效的輸入：裁切點不變，恢復原本的顯示", rejected, trimState())

        // 沒改文字就離開，一個取樣都不能動。
        app.resetTrim()
        app.setTrimStart(fraction: 0.123457)
        app.setTrimEnd(fraction: 0.876543)
        await wait(0.1)
        before = app.selectionRange
        await edit(start: true, nil)
        let entered = isTyping()
        pressReturn()
        await edit(start: false, nil)
        pressTab()
        pressTab()
        await click(at: CGPoint(x: center(trimField(start: true)).x, y: 8))
        check("沒改文字就離開：裁切點一個取樣都沒動", entered && app.selectionRange == before && !isTyping(), trimState())

        // Tab 與失去焦點。
        app.resetTrim()
        await edit(start: true, "1.5")
        pressTab()
        check("Tab：套用起點並移到終點", app.trimStart == 66_150 && trimField(start: false)?.isEditingTime == true
              && isTyping(), trimState())
        await edit(start: false, "5")
        await click(at: center(trimField(start: true)))
        check("點另一欄：套用終點並移到起點", app.trimEnd == 220_500 && trimField(start: true)?.isEditingTime == true, trimState())
        pressEscape()
        await edit(start: true, "2")
        await click(at: CGPoint(x: center(trimField(start: true)).x, y: 8))
        check("點欄位以外的地方：套用並離開", app.trimStart == 88_200 && !isTyping(), trimState())

        // 夾住範圍。
        await edit(start: true, "7")
        pressReturn()
        check("夾住：起點晚於終點時，起點停在終點前 10 毫秒", app.trimStart == 220_500 - 441 && app.trimEnd == 220_500
              && trimField(start: true)?.stringValue == "0:04.99", trimState())
        await edit(start: true, "3")
        pressReturn()
        await edit(start: false, "1")
        pressReturn()
        check("夾住：終點早於起點時，終點停在起點後 10 毫秒", app.trimStart == 132_300 && app.trimEnd == 132_741
              && trimField(start: false)?.stringValue == "0:03.01", trimState())
        await edit(start: false, huge)
        pressReturn()
        check("夾住：極大的終點就是檔案結尾", app.trimEnd == end && trimField(start: false)?.stringValue == "0:08.00", trimState())
        await edit(start: true, "99999999999999:59:59")
        pressReturn()
        check("夾住：極大的起點", app.trimStart == end - 441 && app.trimEnd == end, trimState())
        await edit(start: true, "0")
        pressReturn()
        check("夾住：起點 0", app.trimStart == 0 && !app.isTrimmed, trimState())

        // 編輯中按按鈕、拖曳把手。
        app.setTrimStart(fraction: 0.25)
        await wait(0.1)
        await edit(start: false, "3")
        let row = center(trimField(start: true)).y
        let width = app.windowController.window?.contentView?.bounds.width ?? 0
        await click(at: CGPoint(x: width - 30, y: row))
        check("編輯中按「重設」：捨棄輸入的文字", !app.isTrimmed && !isTyping()
              && trimField(start: false)?.stringValue == "0:08.00", trimState())
        await edit(start: false, "3")
        // App 在背景時，SwiftUI 的手勢收不到程式送的滑鼠事件，所以直接呼叫把手手勢呼叫的方法。
        app.dragTrimHandle(isStart: true, translation: 50, width: 500)
        app.endTrimDrag()
        await wait(0.1)
        check("編輯中移動把手：捨棄輸入的文字", app.trimStart > 0 && app.trimEnd == end && !isTyping()
              && trimField(start: false)?.stringValue == "0:08.00", trimState())
        app.seek(toFraction: 0.75)
        await edit(start: false, "3")
        app.setTrimStartAtPlayhead()
        await wait(0.1)
        check("編輯中設起點：捨棄輸入的文字，顯示新的值", app.trimStart == app.position && app.trimEnd == end
              && !isTyping() && trimField(start: true)?.stringValue == "0:06.00", trimState())

        // 編輯中匯出。
        app.workspace.setCurrent(workspace)
        app.chosenFormat = nil
        app.setGainChoice(.none)
        app.resetTrim()
        await edit(start: false, "2.5")
        app.dismissToast()
        type("e", keyCode: 14, modifiers: .command)
        _ = await waitUntil(timeout: 20) { !app.isExporting && app.toast != nil }
        if let url = app.toast?.fileURL, let source = try? await AudioSource.open(url) {
            check("編輯中按 ⌘E：匯出的是輸入的長度", source.info.frameCount == 110_250 && app.trimEnd == 110_250 && !isTyping()
                  && url.lastPathComponent == "pink_44k_24bit_trim.wav",
                  "\(source.info.frameCount) \(url.lastPathComponent) \(trimState())")
            try? FileManager.default.removeItem(at: url)
        } else {
            check("編輯中按 ⌘E：匯出的檔案可以開啟", false, app.toast?.message ?? "")
        }
        app.workspace.setCurrent(nil)

        // 編輯中換檔。
        app.resetTrim()
        await edit(start: false, "2")
        check("編輯中換檔：載入", await load(tone))
        app.pause()
        await wait(0.1)
        check("編輯中換檔：輸入的文字沒有套到新檔案", !app.isTrimmed && !isTyping()
              && trimField(start: false)?.stringValue == "0:05.00", trimState())

        // 編輯中收起面板。
        await edit(start: true, "1")
        app.toggleEdit()
        await wait(0.2)
        check("編輯中收起面板：套用，沒有留下焦點", app.trimStart == 48_000 && app.pendingInput == nil && !isTyping(), trimState())
        type("l", keyCode: 37)
        check("收起面板後：單鍵快捷鍵有效", app.loop)
        app.setLoop(false)
        app.toggleEdit()
        await wait(0.2)
        check("重新打開面板：沒有取得焦點", !isTyping() && trimField(start: true)?.stringValue == "0:01.00", trimState())

        // 輸入的值和顯示的值一致：44.1、48、96 kHz 的每一個百分之一秒。
        for url in [pink, tone, pluck] {
            _ = await load(url)
            app.pause()
            app.resetTrim()
            var wrong: [String] = []
            for hundredths in 0..<Int(app.duration * 100) - 1 {
                let text = String(format: "%d.%02d", hundredths / 100, hundredths % 100)
                guard let seconds = Format.parseTime(text) else { wrong.append(text); continue }
                app.setTrim(seconds: seconds, isStart: true)
                let shown = Format.time(Double(app.trimStart) / app.sampleRate)
                if shown != "0:0" + text { wrong.append("\(text)→\(shown)") }
            }
            check("往返：\(Format.sampleRate(app.sampleRate)) 每個百分之一秒都一致", wrong.isEmpty, "\(wrong.prefix(5))")
            await edit(start: true, "1.15")
            pressReturn()
            check("往返：\(Format.sampleRate(app.sampleRate)) 欄位輸入 1.15", trimField(start: true)?.stringValue == "0:01.15", trimState())
        }

        // 一小時以上不顯示小數。
        let long = work.appendingPathComponent("long.wav")
        writeSilence(to: long, seconds: 3700)
        app.load(long, reorderHistory: false)
        check("長檔案：載入", await waitUntil { app.isCurrent(long) })
        app.pause()
        await wait(0.1)
        await edit(start: true, "1:01:01.5")
        pressReturn()
        check("長檔案：時:分:秒", app.trimStart == 29_292_000 && trimField(start: true)?.stringValue == "1:01:01", trimState())
        await wait(0.1)
        let startFrame = trimField(start: true).map { $0.convert($0.bounds, to: nil) } ?? .zero
        let endFrame = trimField(start: false).map { $0.convert($0.bounds, to: nil) } ?? .zero
        check("長檔案：欄位放得下文字，兩欄沒有重疊",
              startFrame.width >= (trimField(start: true)?.intrinsicContentSize.width ?? .infinity)
              && startFrame.maxX < endFrame.minX, "\(startFrame) \(endFrame)")
        await edit(start: true, nil)
        pressReturn()
        check("長檔案：沒改文字就離開，小數沒有被捨去", app.trimStart == 29_292_000, trimState())

        app.toggleEdit()
        _ = await load(pink)
        app.pause()
    }

    // MARK: 裁切條的縮放與捲動

    /// 裁切條上接收捲動與捏合的檢視，大小和裁切條相同。
    private static func stripView() -> TrimStripEventView? {
        func find(_ view: NSView) -> TrimStripEventView? {
            (view as? TrimStripEventView) ?? view.subviews.lazy.compactMap(find).first
        }
        return AppState.shared.windowController.window?.contentView.flatMap(find)
    }

    /// 裁切條上某個比例位置在視窗裡的座標。
    private static func stripPoint(_ position: Double) -> CGPoint {
        guard let strip = stripView() else { return .zero }
        let frame = strip.convert(strip.bounds, to: nil)
        return CGPoint(x: frame.minX + 10 + position * (frame.width - 20), y: frame.midY)
    }

    /// 縮放按鈕（由左到右：縮小、放大、放大到選取範圍、顯示整個檔案）。位置由裁切條往下推算。
    private static func clickZoomButton(_ index: Int) async {
        guard let strip = stripView() else { return }
        let frame = strip.convert(strip.bounds, to: nil)
        await click(at: CGPoint(x: frame.maxX - 24 * (3.5 - Double(index)), y: frame.minY - 16))
    }

    /// 送一個捲動事件給 App，走事件監聽器的路徑。回傳事件有沒有帶到視窗（沒有的話就不算測到）。
    private static func scroll(at point: CGPoint, dx: Int32 = 0, dy: Int32 = 0, wheel: Bool = false,
                               phase: CGScrollPhase? = nil) -> Bool {
        // 視窗與視窗內的座標沒有公開的寫法，用系統內部的欄位與函式；只有除錯版編入這段。
        typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
        guard let window = AppState.shared.windowController.window,
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation"),
              let cgEvent = CGEvent(scrollWheelEvent2Source: nil, units: wheel ? .line : .pixel, wheelCount: 2,
                                    wheel1: dy, wheel2: dx, wheel3: 0)
        else { return false }
        cgEvent.setIntegerValueField(CGEventField(rawValue: 51)!, value: Int64(window.windowNumber))
        unsafeBitCast(symbol, to: SetWindowLocation.self)(cgEvent, CGPoint(x: point.x, y: window.frame.height - point.y))
        cgEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
        guard let event = NSEvent(cgEvent: cgEvent), event.window === window,
              abs(event.locationInWindow.x - point.x) < 2, abs(event.locationInWindow.y - point.y) < 2
        else { return false }
        NSApp.sendEvent(event)
        return true
    }

    /// 送一個捏合事件給 App。事件的欄位沒有公開的寫法，和 `scroll` 一樣用系統內部的欄位。
    private static func pinch(at point: CGPoint, by magnification: Double, phase: CGGesturePhase) -> Bool {
        typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
        guard let window = AppState.shared.windowController.window,
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation"),
              let cgEvent = CGEvent(source: nil)
        else { return false }
        cgEvent.type = CGEventType(rawValue: 29)!
        cgEvent.setIntegerValueField(CGEventField(rawValue: 51)!, value: Int64(window.windowNumber))
        cgEvent.setIntegerValueField(CGEventField(rawValue: 110)!, value: 8)
        cgEvent.setDoubleValueField(CGEventField(rawValue: 113)!, value: magnification)
        cgEvent.setIntegerValueField(CGEventField(rawValue: 132)!, value: Int64(phase.rawValue))
        unsafeBitCast(symbol, to: SetWindowLocation.self)(cgEvent, CGPoint(x: point.x, y: window.frame.height - point.y))
        guard let event = NSEvent(cgEvent: cgEvent), event.type == .magnify, event.window === window,
              abs(event.magnification - magnification) < 1e-4,
              abs(event.locationInWindow.x - point.x) < 2, abs(event.locationInWindow.y - point.y) < 2
        else { return false }
        NSApp.sendEvent(event)
        return true
    }

    private static func zoomState() -> String {
        let app = AppState.shared
        let view = app.trimZoom.viewport
        return "view=\(view.start)+\(view.span)/\(view.total) pos=\(app.position) \(trimState())"
    }

    /// 等重新取樣完成：資料涵蓋整個畫面，而且夠細。
    private static func waitForDetail() async -> Bool {
        let zoom = AppState.shared.trimZoom
        return await waitUntil {
            guard let detail = zoom.detail else { return false }
            return detail.start <= zoom.viewport.start
                && detail.start + detail.framesPerBucket * Double(detail.data.count) >= zoom.viewport.end
                && detail.framesPerBucket <= max(1, zoom.viewport.span / 400)
        }
    }

    private static func runTrimZoom(pink: URL, pluck: URL, sfx: URL, work: URL) async {
        let app = AppState.shared
        let zoom = app.trimZoom
        if !app.showEdit { app.toggleEdit() }
        check("縮放：載入檔案", await load(pink))
        app.pause()
        await wait(0.3)
        let end = app.frameCount
        let rate = app.sampleRate
        check("縮放：一開始顯示整個檔案", zoom.viewport.isWhole && zoom.viewport.total == Double(end) && zoom.detail == nil)

        // 按鈕。
        app.seek(toFraction: 0.25)
        await wait(0.1)
        await clickZoomButton(0)
        await clickZoomButton(2)
        await clickZoomButton(3)
        check("按鈕：不能動作時沒有反應", zoom.viewport.isWhole, zoomState())
        await clickZoomButton(1)
        check("放大按鈕：放大兩倍，播放位置在畫面上不動", abs(zoom.viewport.span - Double(end) / 2) < 1
              && abs(zoom.viewport.position(of: Double(app.position)) - 0.25) < 1e-6, zoomState())
        check("縮放：不改變裁切點、不搶焦點", !app.isTrimmed && !isTyping(), zoomState())
        app.seek(toFraction: 0.99)
        await wait(0.1)
        await clickZoomButton(1)
        check("放大按鈕：播放位置不在畫面上時以中央為準", abs(zoom.viewport.span - Double(end) / 4) < 1
              && abs(zoom.viewport.frame(at: 0.5) - Double(end) * 0.375) < 2, zoomState())
        await clickZoomButton(0)
        check("縮小按鈕", abs(zoom.viewport.span - Double(end) / 2) < 1, zoomState())
        await clickZoomButton(3)
        check("顯示整個檔案按鈕", zoom.viewport.isWhole, zoomState())
        app.setTrim(frame: 88_200, isStart: true)
        app.setTrim(frame: 132_300, isStart: false)
        await wait(0.1)
        await clickZoomButton(2)
        let selection = zoom.viewport
        check("放大到選取範圍按鈕：置中，兩側留白", abs(selection.position(of: 110_250) - 0.5) < 1e-6
              && selection.position(of: 88_200) > 0.04 && selection.position(of: 132_300) < 0.96
              && selection.span < 60_000, zoomState())
        check("縮放：裁切點沒有動", app.trimStart == 88_200 && app.trimEnd == 132_300)
        check("放大後：重新取樣", await waitForDetail(), "\(String(describing: zoom.detail?.framesPerBucket))")

        // 選單與快捷鍵。
        _ = press("0", keyCode: 29, modifiers: .command)
        check("⌘0：顯示整個檔案", zoom.viewport.isWhole)
        app.seek(toFraction: 0.3)
        check("⌘+：放大", press("+", keyCode: 24, modifiers: [.command, .shift])
              && abs(zoom.viewport.span - Double(end) / 2) < 1, zoomState())
        type("=", keyCode: 24, modifiers: .command)
        check("⌘=：不按 Shift 也能放大", abs(zoom.viewport.span - Double(end) / 4) < 1, zoomState())
        check("⌘−：縮小", press("-", keyCode: 27, modifiers: .command)
              && abs(zoom.viewport.span - Double(end) / 2) < 1, zoomState())
        var shortcuts: [String] = []
        func collect(_ menu: NSMenu) {
            for item in menu.items {
                if !item.keyEquivalent.isEmpty, !item.isAlternate, !item.isHidden {
                    shortcuts.append("\(item.keyEquivalentModifierMask.rawValue)-\(item.keyEquivalent)")
                }
                if let submenu = item.submenu { collect(submenu) }
            }
        }
        NSApp.mainMenu.map(collect)
        check("選單：快捷鍵沒有重複", Set(shortcuts).count == shortcuts.count, "\(shortcuts.sorted())")
        type(" ", keyCode: 49)
        check("放大後：空白鍵播放", app.isPlaying)
        app.showWholeFileInTrim()
        app.seek(toFraction: 0)
        app.setTrim(frame: 0, isStart: true)
        app.setTrim(frame: end, isStart: false)
        app.pinchTrim(magnification: 9, at: 0)
        let playing = zoom.viewport
        app.seek(toFrame: Int64(playing.end) - 4000)
        if !app.isPlaying { app.play() }
        await wait(0.6)
        check("播放：播放位置跑出畫面時不會跟著捲動", app.isPlaying && Double(app.position) > playing.end
              && zoom.viewport == playing, zoomState())
        type(" ", keyCode: 49)
        type("l", keyCode: 37)
        check("放大後：單鍵快捷鍵有效", !app.isPlaying && app.loop)
        app.setLoop(false)

        // 捲動事件。
        app.showWholeFileInTrim()
        let inside = stripPoint(0.5)
        let outside = CGPoint(x: inside.x, y: inside.y - 90)
        check("捲動：沒放大時沒有作用", scroll(at: inside, dy: -50) && zoom.viewport.isWhole, zoomState())
        app.pinchTrim(magnification: 7, at: 0.5)
        await wait(0.1)
        var before = zoom.viewport
        let width = (stripView()?.bounds.width ?? 20) - 20
        check("捲動：事件送到視窗", scroll(at: inside, dx: -53))
        check("捲動：左右滑，內容跟著手指移動", abs(zoom.viewport.start - before.start - 53 / width * before.span) < 1, zoomState())
        before = zoom.viewport
        _ = scroll(at: inside, dy: 1, wheel: true)
        check("捲動：直向滾輪往前捲", zoom.viewport.start < before.start && zoom.viewport.span == before.span, zoomState())
        before = zoom.viewport
        _ = scroll(at: inside, dx: -1, wheel: true)
        check("捲動：Shift 加滾輪（系統轉成橫向）往後捲", zoom.viewport.start > before.start, zoomState())
        before = zoom.viewport
        _ = scroll(at: outside, dx: -50)
        _ = scroll(at: outside, dy: -2, wheel: true)
        check("捲動：游標不在裁切條上時沒有作用", zoom.viewport == before, zoomState())
        _ = scroll(at: outside, dx: -5, phase: .began)
        _ = scroll(at: inside, dx: -50, phase: .changed)
        check("捲動：從別處開始的手勢移到裁切條上也沒有作用", zoom.viewport == before, zoomState())
        _ = scroll(at: inside, dx: -5, phase: .began)
        _ = scroll(at: outside, dx: -50, phase: .changed)
        check("捲動：從裁切條開始的手勢移到別處仍有效", zoom.viewport.start > before.start, zoomState())
        check("捲動：不改變裁切點、不搶焦點", !app.isTrimmed && !isTyping())
        for _ in 0..<80 { _ = scroll(at: inside, dx: -400) }
        check("捲動：停在檔案結尾", zoom.viewport.end == Double(end), zoomState())

        // 捏合事件。
        app.showWholeFileInTrim()
        let pinchAt = stripPoint(0.3)
        check("捏合：事件送到視窗", pinch(at: pinchAt, by: 0, phase: .began))
        for _ in 0..<12 { _ = pinch(at: pinchAt, by: 0.1, phase: .changed) }
        _ = pinch(at: pinchAt, by: 0, phase: .ended)
        check("捏合：放大，游標下的時間點不動", zoom.viewport.span < Double(end) / 3
              && abs(zoom.viewport.position(of: Double(end) * 0.3) - 0.3) < 0.005, zoomState())
        before = zoom.viewport
        _ = pinch(at: outside, by: 0, phase: .began)
        _ = pinch(at: outside, by: 0.5, phase: .changed)
        check("捏合：游標不在裁切條上時沒有作用", zoom.viewport == before, zoomState())

        // App 在背景時收不到 SwiftUI 的拖曳手勢，點擊、拖曳把手與指示條直接呼叫手勢所用的方法；
        // 大量的捏合也直接呼叫，比較精確。
        app.showWholeFileInTrim()
        app.pinchTrim(magnification: 3, at: 0.3)
        let anchor = zoom.viewport.frame(at: 0.7)
        for _ in 0..<10 { app.pinchTrim(magnification: 0.08, at: 0.7) }
        for _ in 0..<5 { app.pinchTrim(magnification: -0.05, at: 0.7) }
        check("捏合：游標下的時間點不動", abs(zoom.viewport.frame(at: 0.7) - anchor) < 0.01, zoomState())
        for _ in 0..<60 { app.pinchTrim(magnification: 0.5, at: 0.7) }
        check("捏合：最多放大到 50 毫秒", zoom.viewport.span == (rate * 0.05).rounded(), zoomState())
        await wait(0.1)
        await clickZoomButton(1)
        check("放大按鈕：到底之後停用", zoom.viewport.span == (rate * 0.05).rounded(), zoomState())
        check("放到最大：重新取樣", await waitForDetail())

        app.seekInTrim(position: 0.5, scrubbing: false)
        check("點擊：播放位置對應可見範圍", abs(Double(app.position) - zoom.viewport.frame(at: 0.5)) < 2, zoomState())
        app.setTrimStartAtPlayhead()
        let start = app.trimStart
        app.dragTrimHandle(isStart: true, translation: 0, width: 500)
        check("把手：按下時一個取樣都不動", app.trimStart == start && app.trimEnd == end, zoomState())
        app.dragTrimHandle(isStart: true, translation: 100, width: 500)
        app.endTrimDrag()
        check("把手：放大後的位移以取樣點換算", abs(app.trimStart - start - 441) <= 1, "\(app.trimStart - start)")

        // 拖到邊緣自動捲動。
        before = zoom.viewport
        app.dragTrimHandle(isStart: true, translation: -9999, width: 500)
        await wait(0.4)
        let farther = zoom.viewport
        check("把手：拖到左緣自動捲動，把手留在畫面上", farther.start < before.start
              && abs(Double(app.trimStart) - farther.start) < 2, zoomState())
        app.endTrimDrag()
        let stopped = zoom.viewport
        await wait(0.2)
        check("把手：放開後停止捲動", zoom.viewport == stopped)
        app.setTrim(frame: app.trimStart + 1500, isStart: false)
        app.dragTrimHandle(isStart: true, translation: 9999, width: 500)
        await wait(0.3)
        check("把手：碰到終點就停，畫面不會自己跑掉", app.trimStart == app.trimEnd - 441
              && zoom.viewport.contains(Double(app.trimStart)), zoomState())
        app.endTrimDrag()

        // 指示條。
        zoom.scroll(toThumbX: 0, trackWidth: 500)
        let atStart = zoom.viewport.start == 0
        zoom.scroll(toThumbX: 500, trackWidth: 500)
        check("指示條：拖到兩端就是檔案的開頭與結尾", atStart && zoom.viewport.end == Double(end), zoomState())

        // 欄位、I／O 把裁切點捲進畫面。
        app.resetTrim()
        app.showWholeFileInTrim()
        app.pinchTrim(magnification: 9, at: 0)
        await wait(0.1)
        var span = zoom.viewport.span
        await edit(start: true, "5")
        _ = press("+", keyCode: 24, modifiers: [.command, .shift])
        check("輸入到一半按 ⌘+：放大，欄位保留", isTyping() && zoom.viewport.span < span && !app.isTrimmed, zoomState())
        _ = press("-", keyCode: 27, modifiers: .command)
        span = zoom.viewport.span
        pressReturn()
        check("欄位：新的起點捲進畫面，倍率不變", app.trimStart == 220_500 && zoom.viewport.contains(220_500)
              && zoom.viewport.span == span, zoomState())
        app.seek(toFrame: 330_000)
        type("o", keyCode: 31)
        check("O：新的終點捲進畫面", app.trimEnd == app.position && zoom.viewport.contains(Double(app.trimEnd))
              && !zoom.viewport.contains(220_500) && zoom.viewport.span == span, zoomState())
        app.seek(toFrame: 10_000)
        await wait(0.1)
        let row = center(trimField(start: true)).y
        let contentWidth = app.windowController.window?.contentView?.bounds.width ?? 0
        await click(at: CGPoint(x: contentWidth - 30, y: row))
        check("重設：清除裁切，畫面不動", !app.isTrimmed && zoom.viewport.contains(330_000), zoomState())
        app.setTrimStartAtPlayhead()
        check("設起點：捲進畫面", app.trimStart == app.position && zoom.viewport.contains(Double(app.trimStart)), zoomState())
        await edit(start: false, "3")
        await clickZoomButton(2)
        check("輸入到一半按「放大到選取範圍」：先套用再放大", app.trimEnd == 132_300 && !isTyping()
              && abs(zoom.viewport.span - Double(app.trimEnd - app.trimStart) * 1.2) < 1, zoomState())

        // 收起再打開面板。
        before = zoom.viewport
        app.toggleEdit()
        await wait(0.2)
        _ = press("0", keyCode: 29, modifiers: .command)
        check("面板收起時：⌘0 不做事", zoom.viewport == before && !app.showEdit)
        check("面板收起時：捲動沒有作用", scroll(at: inside, dx: -50) && zoom.viewport == before)
        app.toggleEdit()
        await wait(0.3)
        check("重新打開面板：維持縮放", zoom.viewport == before && stripView() != nil && !isTyping())

        // 換檔。
        app.dragTrimHandle(isStart: true, translation: -9999, width: 500)
        check("換檔：載入", await load(pluck))
        app.pause()
        app.dragTrimHandle(isStart: true, translation: 200, width: 500)
        check("換檔：恢復整個檔案，舊的拖曳不會套到新檔案", zoom.viewport.isWhole && zoom.detail == nil && !app.isTrimmed
              && zoom.viewport.total == Double(app.frameCount), zoomState())
        app.endTrimDrag()
        // 短音效。
        _ = await load(sfx)
        app.pause()
        for _ in 0..<5 { app.zoomTrimIn() }
        check("短音效：放大到 50 毫秒", zoom.viewport.span == 2205, zoomState())
        check("短音效：重新取樣", await waitForDetail())

        // 長檔案放大後立刻換檔，舊的結果不能套上來。
        let long = work.appendingPathComponent("zoom-long.wav")
        writeSilence(to: long, seconds: 3500)
        for delay in [0.0, 0.05, 0.065, 0.08] {
            app.load(long, reorderHistory: false)
            _ = await waitUntil { app.isCurrent(long) }
            app.pause()
            app.pinchTrim(magnification: 11, at: 0.5)
            await wait(delay)
            _ = await load(pink)
            app.pause()
            app.pinchTrim(magnification: 19, at: 0.5)
            let ready = await waitForDetail()
            await wait(0.2)
            check("快速換檔（\(delay) 秒）：畫的是新檔案的波形", ready && (zoom.detail?.data.peaks.max() ?? 0) > 0.001
                  && (zoom.detail?.start ?? .infinity) < Double(app.frameCount), zoomState())
        }

        // 連續捲動時，畫面一直有資料可畫，停下後取得新的範圍。
        for _ in 0..<40 {
            app.scrollTrim(bySpans: 0.12)
            await wait(0.01)
        }
        check("連續捲動：停下後重新取樣", await waitForDetail(), zoomState())
        app.toggleEdit()
        _ = await load(pink)
        app.pause()
    }

    /// 寫一個 8 kHz、16-bit、單聲道的靜音 WAV。內容用空洞檔案，不佔磁碟空間。
    private static func writeSilence(to url: URL, seconds: Int) {
        let bytes = UInt32(seconds * 16_000)
        var header = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) } }
        header.append(Data("RIFF".utf8)); append(bytes + 36)
        header.append(Data("WAVEfmt ".utf8)); append(UInt32(16))
        append(UInt16(1)); append(UInt16(1)); append(UInt32(8000)); append(UInt32(16_000)); append(UInt16(2)); append(UInt16(16))
        header.append(Data("data".utf8)); append(bytes)
        try? header.write(to: url)
        let handle = try? FileHandle(forWritingTo: url)
        try? handle?.truncate(atOffset: UInt64(bytes) + 44)
        try? handle?.close()
    }

    static func run(samples: URL, work: URL) async {
        let app = AppState.shared
        let manager = FileManager.default
        try? manager.removeItem(at: work)
        let workspace = work.appendingPathComponent("ws", isDirectory: true)
        let secondFolder = work.appendingPathComponent("另一個資料夾", isDirectory: true)
        try? manager.createDirectory(at: workspace, withIntermediateDirectories: true)
        try? manager.createDirectory(at: secondFolder, withIntermediateDirectories: true)

        let pink = samples.appendingPathComponent("pink_44k_24bit.wav")
        let pluck = samples.appendingPathComponent("pluck_96k_f32.wav")
        let sfx = samples.appendingPathComponent("sfx_short_250ms.wav")
        let tone = samples.appendingPathComponent("tone_-20dBFS_stereo.wav")
        let video = samples.appendingPathComponent("video.mp4")
        let webm = samples.appendingPathComponent("pink_opus.webm")
        let originals = [pink, pluck, sfx, tone, video, webm]
        let stampsBefore = originals.map(fileStamp)

        // MARK: 啟動

        check("靜音執行", app.volume == 0 && app.player.volume == 0)
        check("啟動：只有主面板的精簡視窗", contentSize() == CGSize(width: Layout.defaultLeftWidth, height: Layout.compactHeight),
              "\(contentSize())")
        check("啟動：歷史是空的（使用隔離的資料）", app.history.entries.isEmpty)

        // MARK: 開檔、自動播放、分析

        app.open(urls: [pink, pluck, video])
        check("開檔：載入第一個", await waitUntil { app.track?.name == pink.lastPathComponent })
        check("開檔：全部進歷史，順序不變",
              app.history.entries.map(\.name) == [pink, pluck, video].map(\.lastPathComponent),
              "\(app.history.entries.map(\.name))")
        check("開檔：自動播放", app.isPlaying)
        await wait(0.6)
        check("播放：位置在前進", app.position > 13_000, "position=\(app.position)")
        check("分析：算出響度與波形", await waitUntil { app.track?.loudness != nil && app.track?.waveform != nil })
        let pinkLUFS = app.track?.loudness?.integratedLUFS ?? 0
        check("分析：響度 −30.3 LUFS 左右", abs(pinkLUFS + 30.3) < 0.3, "\(pinkLUFS)")
        check("分析：波形有 2000 格", app.track?.waveform?.peaks.count == 2000, "\(app.track?.waveform?.peaks.count ?? 0)")
        check("歷史：記下長度與響度", app.history.entries.first?.duration != nil && app.history.entries.first?.lufs != nil)
        check("檔案資訊文字", Format.summary(app.track!.info).contains("44.1 kHz") && Format.summary(app.track!.info).contains("24-bit"),
              Format.summary(app.track!.info))

        // MARK: 快捷鍵


        check("空白鍵：暫停", press(" ", keyCode: 49) && !app.isPlaying)
        let paused = app.position
        check("→：往後跳", arrow(NSRightArrowFunctionKey, keyCode: 124) && app.position > paused,
              "\(paused) → \(app.position)")
        check("←：往前跳", arrow(NSLeftArrowFunctionKey, keyCode: 123) && abs(app.position - paused) < 64,
              "\(paused) → \(app.position)")
        check("⇧→：微調 0.1 秒", arrow(NSRightArrowFunctionKey, keyCode: 124, shift: true)
              && abs(app.position - paused - 4410) < 64, "\(app.position - paused)")
        check("空白鍵：播放", press(" ", keyCode: 49) && app.isPlaying)
        check("L：循環播放", press("l", keyCode: 37) && app.loop && app.player.loop)
        _ = press("l", keyCode: 37)
        check("L：再按一次關閉", !app.loop)
        check("G：等響度試聽", press("g", keyCode: 5) && app.equalLoudness)
        let peak = app.track?.loudness?.truePeakDB ?? 0
        let audition = app.auditionGainDB ?? 0
        // 粉紅噪音是隨機產生的，要不要被峰值上限擋住每次不一定，所以兩種情況都算對。
        let wanted = app.targetLUFS - pinkLUFS
        check("等響度：拉到目標響度，但不讓峰值超過上限",
              abs(audition - min(wanted, app.peakCeiling - peak)) < 0.01 && peak + audition <= app.peakCeiling + 0.01,
              "gain=\(audition) wanted=\(wanted) peak=\(peak)")
        check("等響度：播放器套用了增益", abs(Double(app.player.gainDB) - audition) < 0.01, "\(app.player.gainDB)")
        _ = press("g", keyCode: 5)
        check("G：再按一次關閉", !app.equalLoudness && app.player.gainDB == 0)
        app.pause()
        // 用注音輸入法時，L 鍵送出的字元是「ㄠ」；快捷鍵看的是按鍵位置，不受影響。
        check("中文輸入法下 L 鍵一樣有效", press("ㄠ", keyCode: 37) && app.loop)
        _ = press("ㄠ", keyCode: 37)

        // 單鍵快捷鍵只在主視窗、沒有在打字時作用。
        let other = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 80), styleMask: [.titled],
                            backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        check("其他視窗（例如存檔對話框）裡按空白鍵不會被攔走", !press(" ", keyCode: 49, in: other) && !app.isPlaying)
        other.close()
        if let window = app.windowController.window, let content = window.contentView {
            let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
            content.addSubview(field)
            let previous = window.firstResponder
            window.makeFirstResponder(field)
            check("正在打字時，單鍵快捷鍵不攔截", !press("l", keyCode: 37) && !press(" ", keyCode: 49) && !app.loop && !app.isPlaying)
            window.makeFirstResponder(previous)
            field.removeFromSuperview()
        }
        check("⌘ 加字母不當成單鍵快捷鍵", !KeyShortcuts.handle(keyEvent("l", keyCode: 37, modifiers: .command,
                                                                    window: app.windowController.window)!) && !app.loop)
        check("Return：從頭播放", press("\r", keyCode: 36) && app.isPlaying && app.position < 8_000, "\(app.position)")
        _ = press(" ", keyCode: 49)

        check("⌘1：打開編輯面板", press("1", keyCode: 18, modifiers: .command) && app.showEdit)
        check("視窗：往下長出編輯面板",
              contentSize() == CGSize(width: Layout.defaultLeftWidth, height: Layout.minContentHeight(edit: true, side: false)),
              "\(contentSize())")
        check("⌘2：打開歷史", press("2", keyCode: 19, modifiers: .command) && app.showSide && app.sideTab == .history)
        check("視窗：往右長出側邊面板",
              contentSize().width == Layout.defaultLeftWidth + Layout.sideWidth + 1, "\(contentSize())")
        // 剛打開編輯面板、還沒排版完就再改變視窗大小，是第一次開面板時標籤被蓋住的重現條件。
        await wait(0.3)
        let firstOpen = volumePickerFrame()
        check("⌘3：切到工作空間", press("3", keyCode: 20, modifiers: .command) && app.showSide && app.sideTab == .workspace)
        check("⌘3：再按一次收起", press("3", keyCode: 20, modifiers: .command) && !app.showSide)
        check("⌘1：收起編輯面板", press("1", keyCode: 18, modifiers: .command) && !app.showEdit)
        check("視窗：回到精簡大小",
              contentSize() == CGSize(width: Layout.defaultLeftWidth, height: Layout.compactHeight), "\(contentSize())")

        app.seek(toFraction: 0.25)
        check("I：起點設在播放位置（自動打開編輯面板）",
              press("i", keyCode: 34) && app.showEdit && app.trimStart == app.position && app.trimStart > 0)
        await wait(0.3)
        let reopened = volumePickerFrame()
        // 溢出時選擇器會變寬並往左偏，蓋到「音量」標籤；重新打開面板就會恢復正常，所以拿兩次的位置比對。
        check("第一次開編輯面板：分段選擇器的位置正確，沒有蓋到音量標籤",
              firstOpen != nil && firstOpen?.minX == reopened?.minX && firstOpen?.width == reopened?.width,
              "第一次 \(String(describing: firstOpen)) 重新打開 \(String(describing: reopened))")
        let picker = volumePicker()
        var switched = picker != nil
        for (index, choice) in GainChoice.allCases.enumerated().reversed() {
            // 和滑鼠點選時一樣：控制項先換到那一段，再送出動作。
            picker?.selectedSegment = index
            picker?.sendAction(picker?.action, to: picker?.target)
            switched = switched && app.gainChoice == choice
        }
        check("音量：點選分段選擇器會切換方式", switched, "\(app.gainChoice)")
        app.seek(toFraction: 0.75)
        check("O：終點設在播放位置", press("o", keyCode: 31) && app.trimEnd == app.position && app.isTrimmed)
        check("裁切：選取 4 秒", abs(app.selectionSeconds - 4) < 0.01, "\(app.selectionSeconds)")
        check("裁切：播放限定在選取範圍", app.player.playRange == app.selectionRange)
        check("裁切：算出選取範圍的響度", await waitUntil { app.selectionLoudness != nil })

        let wentDown = arrow(NSDownArrowFunctionKey, keyCode: 125)
        let nextLoaded = await waitUntil { app.track?.name == pluck.lastPathComponent }
        check("↓：下一個檔案", wentDown && nextLoaded, "\(app.track?.name ?? "nil")")
        check("換檔：裁切重設", !app.isTrimmed && app.player.playRange == nil)
        check("換檔：歷史順序不變", app.history.entries.first?.name == pink.lastPathComponent)
        let wentUp = arrow(NSUpArrowFunctionKey, keyCode: 126)
        let previousLoaded = await waitUntil { app.track?.name == pink.lastPathComponent }
        check("↑：上一個檔案", wentUp && previousLoaded, "\(app.track?.name ?? "nil")")
        app.pause()

        // MARK: 裁切時間欄位

        if app.showEdit { app.toggleEdit() }
        await runTrimInput(pink: pink, pluck: pluck, tone: tone, work: work, workspace: workspace)
        await runTrimZoom(pink: pink, pluck: pluck, sfx: sfx, work: work)
        app.toggleEdit()

        // MARK: 裁切另存

        app.workspace.setCurrent(workspace)
        check("工作空間：設定資料夾", same(app.workspace.url, workspace))
        check("載入 96 kHz 浮點 WAV", await load(pluck))
        app.pause()
        app.chosenFormat = nil
        app.setGainChoice(.none)
        app.setTrimStart(fraction: 0.25)
        app.setTrimEnd(fraction: 0.75)
        let wantedFrames = Int64(app.selectionRange.count)
        check("匯出：建議檔名", app.suggestedExportName == "pluck_96k_f32_trim", app.suggestedExportName)
        check("匯出：預設與來源同格式", app.resolvedFormat == .wav)

        let trimmed = await export()
        check("匯出：存進工作空間", same(trimmed, workspace.appendingPathComponent("pluck_96k_f32_trim.wav")),
              "\(trimmed?.path ?? "nil") \(app.toast?.message ?? "")")
        if let trimmed, let source = try? await AudioSource.open(trimmed) {
            check("匯出：長度與選取範圍一格不差", source.info.frameCount == wantedFrames,
                  "\(source.info.frameCount) vs \(wantedFrames)")
            check("匯出：保留 96 kHz 32-bit 浮點",
                  source.info.sampleRate == 96_000 && source.info.isFloat && source.info.bitDepth == 32,
                  Format.summary(source.info))
        } else {
            check("匯出：檔案可以開啟", false)
        }
        check("匯出：新檔排到歷史最上面", app.history.entries.first?.name == "pluck_96k_f32_trim.wav")
        check("匯出：工作空間清單看得到", await waitUntil { app.workspace.files.contains { $0.name == "pluck_96k_f32_trim.wav" } })
        check("匯出：目前的檔案不變", app.isCurrent(pluck))

        app.dismissToast()
        let exportKey = press("e", keyCode: 14, modifiers: .command)
        _ = await waitUntil(timeout: 20) { !app.isExporting && app.toast != nil }
        let second = app.toast?.fileURL
        check("⌘E：匯出；同名自動加序號，不覆寫", exportKey && second?.lastPathComponent == "pluck_96k_f32_trim-2.wav",
              second?.lastPathComponent ?? "nil")

        // MARK: 音量對齊 + 轉 MP3

        app.setGainChoice(.loudness)
        app.chosenFormat = .mp3
        check("音量：算出選取範圍的響度", await waitUntil { app.selectionLoudness != nil && app.gainPlan != nil })
        let plan = app.gainPlan
        check("音量：編輯面板開著時，播放的就是調整後的音量",
              abs(Double(app.player.gainDB) - (plan?.appliedDB ?? 99)) < 0.01, "\(app.player.gainDB)")
        let normalized = await export()
        check("轉檔：MP3 檔名", normalized?.lastPathComponent == "pluck_96k_f32_trim_norm.mp3",
              normalized?.lastPathComponent ?? "nil")
        if let normalized, let source = try? await AudioSource.open(normalized) {
            check("轉檔：MP3、48 kHz", source.info.codec.contains("MP3") && source.info.sampleRate == 48_000,
                  Format.summary(source.info))
            check("轉檔：長度 1.5 秒", abs(source.info.duration - 1.5) < 0.08, "\(source.info.duration)")
            let measured = (try? Analyzer.analyze(url: source.readURL, bucketCount: 0))?.loudness
            let expected = plan?.resultingLUFS ?? 0
            check("音量：輸出的響度符合預告", abs((measured?.integratedLUFS ?? 0) - expected) < 0.6,
                  "預告 \(expected) 實測 \(measured?.integratedLUFS ?? 0)")
            check("音量：峰值沒有超過 0 dB", (measured?.truePeakDB ?? 1) < 0, "\(measured?.truePeakDB ?? 1)")
        } else {
            check("轉檔：檔案可以開啟", false)
        }

        // MARK: 影片

        app.chosenFormat = nil
        app.setGainChoice(.none)
        check("載入影片", await load(video))
        app.pause()
        check("影片：標示為影片檔", app.track?.info.hasVideo == true)
        check("影片：另存預設為 M4A", app.resolvedFormat == .m4a && !app.isTrimmed)
        let audioOnly = await export()
        check("影片：存成純聲音", audioOnly?.lastPathComponent == "video.m4a", audioOnly?.lastPathComponent ?? "nil")
        if let audioOnly, let source = try? await AudioSource.open(audioOnly) {
            check("影片：輸出沒有畫面、長度 8 秒", !source.info.hasVideo && abs(source.info.duration - 8) < 0.1,
                  "\(source.info.duration)")
        } else {
            check("影片：輸出可以開啟", false)
        }

        // MARK: 貼上（使用測試專用的剪貼簿，不動到系統的）

        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        pasteboard.writeObjects([sfx as NSURL])
        app.pasteFromClipboard(from: pasteboard)
        check("貼上：Finder 複製的檔案", await waitUntil { app.isCurrent(sfx) && app.track?.loudness != nil })
        check("短音效：量不出標準響度", app.track?.loudness?.isTooShortForLUFS == true)
        app.setGainChoice(.loudness)
        check("短音效：響度模式改用峰值", app.gainPlan?.usedPeakFallback == true)
        app.setGainChoice(.none)

        let spaced = work.appendingPathComponent("my sound.wav")
        try? manager.copyItem(at: tone, to: spaced)
        pasteboard.clearContents()
        pasteboard.setString("'\(pink.path)'\n/不存在/x.wav", forType: .string)
        app.pasteFromClipboard(from: pasteboard)
        check("貼上：路徑文字", await waitUntil { app.isCurrent(pink) })
        app.pause()
        let parsed = AppState.fileURLs(fromText: """
            \(spaced.path.replacingOccurrences(of: " ", with: "\\ "))
            "\(pluck.path)"
            \(video.absoluteString)
            relative/path.wav
            """)
        check("貼上：跳脫空白、引號、file:// 都認得",
              parsed.map(\.lastPathComponent) == ["my sound.wav", pluck.lastPathComponent, video.lastPathComponent],
              "\(parsed.map(\.lastPathComponent))")
        pasteboard.clearContents()
        pasteboard.setString("只是一段文字", forType: .string)
        app.dismissToast()
        app.pasteFromClipboard(from: pasteboard)
        check("貼上：沒有檔案時顯示訊息，目前的檔案不變", app.toast?.isError == true && app.isCurrent(pink))
        pasteboard.releaseGlobally()

        // MARK: 錯誤

        app.dismissToast()
        app.load(work.appendingPathComponent("不見了.wav"), reorderHistory: false)
        check("找不到檔案：顯示訊息", await waitUntil { app.toast?.isError == true }, app.toast?.message ?? "")
        check("找不到檔案：目前的檔案不變", app.isCurrent(pink) && !app.isLoading)
        app.dismissToast()
        app.open(urls: [webm])
        check("不支援的格式：顯示訊息", await waitUntil { app.toast?.isError == true }, app.toast?.message ?? "")
        check("不支援的格式：目前的檔案不變", app.isCurrent(pink))

        // MARK: 工作空間

        let copyKey = press("d", keyCode: 2, modifiers: .command)
        let copied = workspace.appendingPathComponent(pink.lastPathComponent)
        check("⌘D：複製目前檔案到工作空間", copyKey && copied.existsOnDisk && same(app.toast?.fileURL, copied))
        app.copyCurrentToWorkspace()
        let listing = (try? manager.contentsOfDirectory(atPath: workspace.path)) ?? []
        check("工作空間：同一個檔案不重複複製", listing.filter { $0.hasPrefix("pink_44k_24bit") }.count == 1, "\(listing)")
        app.workspace.autoCopy = true
        app.load(tone, reorderHistory: true)
        check("工作空間：載入時自動複製，播放的是副本",
              await waitUntil { same(app.track?.url, workspace.appendingPathComponent(tone.lastPathComponent)) })
        check("工作空間：原始檔還在原處", tone.existsOnDisk)
        app.pause()
        app.workspace.autoCopy = false
        app.showSidePanel(tab: .workspace)
        let names = app.workspace.files.map(\.name)
        let index = names.firstIndex(of: app.track?.name ?? "") ?? -1
        // 目前的檔案在清單最後一個時往上，否則往下。
        let goUp = index == names.count - 1
        _ = goUp ? arrow(NSUpArrowFunctionKey, keyCode: 126) : arrow(NSDownArrowFunctionKey, keyCode: 125)
        let expected = names.indices.contains(index + (goUp ? -1 : 1)) ? names[index + (goUp ? -1 : 1)] : "?"
        check("工作空間：↑↓ 在工作空間清單裡切換",
              await waitUntil { app.track?.name == expected && app.track.map { app.workspace.contains($0.url) } == true },
              "\(names) 第 \(index) 個 → \(app.track?.name ?? "nil")")
        app.pause()
        app.open(urls: [secondFolder])
        check("拖入資料夾：成為工作空間", same(app.workspace.url, secondFolder) && app.showSide && app.sideTab == .workspace)
        check("工作空間：記得最近用過的",
              app.workspace.recents.count == 2 && same(app.workspace.recents.first, secondFolder) && same(app.workspace.recents.last, workspace),
              "\(app.workspace.recents.map(\.lastPathComponent))")
        app.workspace.setCurrent(nil)
        app.toggleSide()
        if app.showEdit { app.toggleEdit() }

        // MARK: 播完與循環

        app.setLoop(false)
        app.load(sfx, reorderHistory: false)
        check("播完：短音效播完後停止", await waitUntil(timeout: 3) { app.isCurrent(sfx) && !app.isPlaying && !app.isLoading })
        app.setLoop(true)
        app.restart()
        await wait(1.0)
        check("循環：播完後繼續播", app.isPlaying)
        app.pause()
        app.setLoop(false)

        // MARK: 語言設定與設定視窗

        let identifier = Bundle.main.bundleIdentifier ?? ""
        func realLanguages() -> [String]? {
            UserDefaults.standard.persistentDomain(forName: identifier)?["AppleLanguages"] as? [String]
        }
        let realBefore = realLanguages()
        check("語言：預設是跟隨系統", LanguageSetting.current == nil)
        for language in AppLanguage.allCases {
            LanguageSetting.current = language
            let stored = AppEnvironment.defaults.persistentDomain(forName: AppEnvironment.isolatedSuite)?["AppleLanguages"] as? [String]
            check("語言：寫入並讀回 \(language.rawValue)",
                  LanguageSetting.current == language && stored == [language.rawValue], "\(stored ?? [])")
        }
        LanguageSetting.current = nil
        check("語言：跟隨系統會移除設定",
              LanguageSetting.current == nil
              && AppEnvironment.defaults.persistentDomain(forName: AppEnvironment.isolatedSuite)?["AppleLanguages"] == nil)
        check("語言：沒有寫到正式的設定", realLanguages() == realBefore)
        let codes = ["en-TW", "ja-TW", "zh-Hant-TW", "zh-HK", "zh-Hans-CN", "zh-CN", "fr-FR"]
        let recognized = codes.map { AppLanguage(identifier: $0) }
        check("語言：認得系統寫的地區代碼",
              recognized == [.english, .japanese, .traditionalChinese, .traditionalChinese,
                             .simplifiedChinese, .simplifiedChinese, nil], "\(recognized)")
        check("⌘,：打開設定視窗",
              press(",", keyCode: 43, modifiers: .command))
        check("設定視窗：有顯示出來", await waitUntil { DebugHarness.settingsWindow != nil },
              "\(NSApp.windows.map { $0.identifier?.rawValue ?? "?" })")
        DebugHarness.settingsWindow?.close()

        // MARK: 收尾

        check("原始檔：大小與修改時間都沒變", originals.map(fileStamp) == stampsBefore)
        app.prepareForTermination()
        let historyFile = AppEnvironment.supportDirectory.appendingPathComponent("history.json")
        let saved = (try? Data(contentsOf: historyFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        check("歷史：寫入磁碟", saved != nil, historyFile.path)

        log("")
        log("SELFTEST \(passed) passed, \(failures.count) failed")
        failures.forEach { log($0) }
    }
}
#endif
