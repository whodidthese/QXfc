import AppKit
import SwiftUI

@main
struct QXfcApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppState.shared

    var body: some Scene {
        Window("QXfc", id: "main") {
            MainView()
                .environment(app)
        }
        .windowResizability(.contentMinSize)
        // 視窗大小依面板組合決定，位置由 WindowController 自己記，不用系統的視窗還原。
        .restorationBehavior(.disabled)
        .defaultSize(width: Layout.defaultLeftWidth, height: Layout.compactHeight)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            AppCommands(app: app)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG
        DebugHarness.prepare()
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        KeyShortcuts.install()
        #if DEBUG
        DebugHarness.runIfRequested()
        #endif
    }

    /// Finder 的「打開方式」、把檔案拖到 Dock 圖示上，都會走到這裡。
    func application(_ application: NSApplication, open urls: [URL]) {
        AppState.shared.open(urls: urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        AppState.shared.history.refreshMissing()
        AppState.shared.workspace.refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppState.shared.prepareForTermination()
    }
}

/// 選單與快捷鍵。
///
/// 選單項目一律不依狀態停用、標題也不隨狀態改變：選單的啟用狀態不一定跟得上 `AppState`
/// （App 在背景時實測不會更新），停用中的項目會把快捷鍵吃掉而不執行。沒有檔案時該做什麼，由各個動作自己判斷。
///
/// 不必按 ⌘ 的單鍵快捷鍵由 `KeyShortcuts` 處理，選單裡只在標題後面註明按鍵。
struct AppCommands: Commands {
    let app: AppState

    var body: some Commands {
        CommandGroup(replacing: .newItem) { FileMenuItems(app: app) }
        CommandGroup(replacing: .pasteboard) { PasteboardMenuItems(app: app) }
        CommandGroup(replacing: .sidebar) { PanelMenuItems(app: app) }
        CommandMenu("播放") { PlaybackMenuItems(app: app) }
        CommandMenu("裁切") { TrimMenuItems(app: app) }
        CommandGroup(replacing: .help) {}
    }
}

private struct FileMenuItems: View {
    let app: AppState

    var body: some View {
        Button("開啟…") { app.showOpenPanel() }
            .keyboardShortcut("o")
        Menu("最近使用") {
            ForEach(app.history.entries.prefix(12)) { entry in
                Button(entry.name) { app.load(entry.url, reorderHistory: true) }
                    .disabled(app.history.isMissing(entry))
            }
            if !app.history.entries.isEmpty {
                Divider()
                Button("清除歷史") { app.history.clear() }
            }
        }
        Button("從剪貼簿開啟") { app.pasteFromClipboard() }

        Divider()

        Button("複製到工作空間") { app.copyCurrentToWorkspace() }
            .keyboardShortcut("d")
        Button("在 Finder 顯示") {
            if let url = app.track?.url { app.revealInFinder(url) }
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])

        Divider()

        Button("匯出") { app.exportQuick() }
            .keyboardShortcut("e")
        Button("另存新檔…") { app.exportAs() }
            .keyboardShortcut("s", modifiers: [.command, .shift])
    }
}

/// 沒有文字欄位在編輯時，⌘V 用來貼上剪貼簿裡的音訊檔。
private struct PasteboardMenuItems: View {
    let app: AppState

    var body: some View {
        Button("剪下") { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) }
            .keyboardShortcut("x")
        Button("拷貝") { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) }
            .keyboardShortcut("c")
        Button("貼上") {
            if NSApp.keyWindow?.firstResponder is NSText {
                NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
            } else {
                app.pasteFromClipboard()
            }
        }
        .keyboardShortcut("v")
        Button("全選") { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
            .keyboardShortcut("a")
    }
}

private struct PanelMenuItems: View {
    let app: AppState

    var body: some View {
        Toggle("編輯面板", isOn: Binding(get: { app.showEdit }, set: { _ in app.toggleEdit() }))
            .keyboardShortcut("1")
        Toggle("歷史", isOn: Binding(
            get: { app.showSide && app.sideTab == .history },
            set: { _ in app.toggleSide(tab: .history) }))
            .keyboardShortcut("2")
        Toggle("工作空間", isOn: Binding(
            get: { app.showSide && app.sideTab == .workspace },
            set: { _ in app.toggleSide(tab: .workspace) }))
            .keyboardShortcut("3")
        Divider()
        Toggle("視窗置頂", isOn: Binding(get: { app.alwaysOnTop }, set: { _ in app.setAlwaysOnTop(!app.alwaysOnTop) }))
            .keyboardShortcut("t", modifiers: [.command, .option])
    }
}

private struct PlaybackMenuItems: View {
    let app: AppState

    var body: some View {
        Button("播放／暫停（空白鍵）") { app.togglePlay() }
        Button("從頭播放（Return）") { app.restart() }

        Divider()

        Button("後退（←）") { app.skip(direction: -1) }
        Button("前進（→）") { app.skip(direction: 1) }
        Button("後退 0.1 秒（⇧←）") { app.skip(direction: -1, fine: true) }
        Button("前進 0.1 秒（⇧→）") { app.skip(direction: 1, fine: true) }

        Divider()

        Toggle("循環播放（L）", isOn: Binding(get: { app.loop }, set: { _ in app.setLoop(!app.loop) }))
        Toggle("等響度試聽（G）", isOn: Binding(get: { app.equalLoudness }, set: { _ in app.setEqualLoudness(!app.equalLoudness) }))

        Divider()

        Button("上一個檔案（↑）") { app.step(-1) }
        Button("下一個檔案（↓）") { app.step(1) }
    }
}

private struct TrimMenuItems: View {
    let app: AppState

    var body: some View {
        Button("起點設在播放位置（I）") { app.setTrimStartAtPlayhead() }
        Button("終點設在播放位置（O）") { app.setTrimEndAtPlayhead() }
        Divider()
        Button("重設裁切") { app.resetTrim() }
    }
}
