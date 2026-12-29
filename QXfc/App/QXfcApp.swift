import AppKit
import SwiftUI

@main
struct QXfcApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppState.shared

    var body: some Scene {
        Window(Text(verbatim: "QXfc"), id: "main") {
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

        Settings {
            SettingsView()
                .environment(app)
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
        _ = LanguageSetting.atLaunch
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
        CommandMenu("Playback") { PlaybackMenuItems(app: app) }
        CommandMenu("Trim") { TrimMenuItems(app: app) }
        CommandGroup(replacing: .help) {}
    }
}

private struct FileMenuItems: View {
    let app: AppState

    var body: some View {
        Button("Open…") { app.showOpenPanel() }
            .keyboardShortcut("o")
        Menu("Open Recent") {
            ForEach(app.history.entries.prefix(12)) { entry in
                Button(entry.name) { app.load(entry.url, reorderHistory: true) }
                    .disabled(app.history.isMissing(entry))
            }
            if !app.history.entries.isEmpty {
                Divider()
                Button("Clear History") { app.history.clear() }
            }
        }
        Button("Open from Clipboard") { app.pasteFromClipboard() }

        Divider()

        Button("Copy to Workspace") { app.copyCurrentToWorkspace() }
            .keyboardShortcut("d")
        Button("Show in Finder") {
            if let url = app.track?.url { app.revealInFinder(url) }
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])

        Divider()

        Button("Export") { app.exportQuick() }
            .keyboardShortcut("e")
        Button("Save As…") { app.exportAs() }
            .keyboardShortcut("s", modifiers: [.command, .shift])
    }
}

/// 沒有文字欄位在編輯時，⌘V 用來貼上剪貼簿裡的音訊檔。
private struct PasteboardMenuItems: View {
    let app: AppState

    var body: some View {
        Button("Cut") { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) }
            .keyboardShortcut("x")
        Button("Copy") { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) }
            .keyboardShortcut("c")
        Button("Paste") {
            if NSApp.keyWindow?.firstResponder is NSText {
                NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
            } else {
                app.pasteFromClipboard()
            }
        }
        .keyboardShortcut("v")
        Button("Select All") { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
            .keyboardShortcut("a")
    }
}

private struct PanelMenuItems: View {
    let app: AppState

    var body: some View {
        Toggle("Edit Panel", isOn: Binding(get: { app.showEdit }, set: { _ in app.toggleEdit() }))
            .keyboardShortcut("1")
        Toggle("History", isOn: Binding(
            get: { app.showSide && app.sideTab == .history },
            set: { _ in app.toggleSide(tab: .history) }))
            .keyboardShortcut("2")
        Toggle("Workspace", isOn: Binding(
            get: { app.showSide && app.sideTab == .workspace },
            set: { _ in app.toggleSide(tab: .workspace) }))
            .keyboardShortcut("3")
        Divider()
        Toggle("Keep on Top", isOn: Binding(get: { app.alwaysOnTop }, set: { _ in app.setAlwaysOnTop(!app.alwaysOnTop) }))
            .keyboardShortcut("t", modifiers: [.command, .option])
    }
}

private struct PlaybackMenuItems: View {
    let app: AppState

    var body: some View {
        Button("Play/Pause (Space)") { app.togglePlay() }
        Button("Play from Beginning (Return)") { app.restart() }

        Divider()

        Button("Skip Back (←)") { app.skip(direction: -1) }
        Button("Skip Forward (→)") { app.skip(direction: 1) }
        Button("Skip Back 0.1 Seconds (⇧←)") { app.skip(direction: -1, fine: true) }
        Button("Skip Forward 0.1 Seconds (⇧→)") { app.skip(direction: 1, fine: true) }

        Divider()

        Toggle("Loop (L)", isOn: Binding(get: { app.loop }, set: { _ in app.setLoop(!app.loop) }))
        Toggle("Loudness Match (G)", isOn: Binding(get: { app.equalLoudness }, set: { _ in app.setEqualLoudness(!app.equalLoudness) }))

        Divider()

        Button("Previous File (↑)") { app.step(-1) }
        Button("Next File (↓)") { app.step(1) }
    }
}

private struct TrimMenuItems: View {
    let app: AppState

    var body: some View {
        Button("Set Start to Playhead (I)") { app.setTrimStartAtPlayhead() }
        Button("Set End to Playhead (O)") { app.setTrimEndAtPlayhead() }
        Divider()
        Button("Reset Trim") { app.resetTrim() }
        Divider()
        // 編輯面板收起時，放大會打開它；縮小與顯示整個檔案沒有東西可看，不做事。
        Button("Zoom In") { app.zoomTrimIn() }
            .keyboardShortcut("+")
        Button("Zoom Out") { app.zoomTrimOut() }
            .keyboardShortcut("-")
        Button("Zoom to Selection") { app.zoomTrimToSelection() }
        Button("Show Whole File") { app.showWholeFileInTrim() }
            .keyboardShortcut("0")
    }
}
