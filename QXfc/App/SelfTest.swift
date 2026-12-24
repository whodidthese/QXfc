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
        app.load(url, reorderHistory: false)
        return await waitUntil { app.isCurrent(url) && app.track?.loudness != nil }
    }

    /// 按「匯出」，等它做完，回傳存好的檔案。
    private static func export() async -> URL? {
        let app = AppState.shared
        app.dismissToast()
        app.exportQuick()
        _ = await waitUntil(timeout: 20) { !app.isExporting && app.toast != nil }
        return app.toast?.fileURL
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
