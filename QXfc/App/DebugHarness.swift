#if DEBUG
import AppKit

/// 除錯版專用：依命令列參數把 App 擺成指定的狀態，截一張視窗圖後結束。用來在沒有人操作的情況下檢查畫面。
///
/// 參數：
/// - `--snapshot <png>`：截圖存檔位置（有這個參數才會啟動）
/// - `--isolated <資料夾>`：設定與歷史寫到這個資料夾，不動到正式的使用紀錄
/// - `--open <檔案>`（可重複）、`--workspace <資料夾>`、`--panels edit,side`、`--tab history|workspace`
/// - `--seek 0.4`、`--trim 0.2,0.8`、`--gain none|loudness|peak|manual`、`--equal 1`
///
/// 每個參數都要帶值。落單的參數會被 AppKit 當成要開啟的文件。
/// - `--appearance dark|light`、`--delay 2.0`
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

            try? await Task.sleep(nanoseconds: UInt64(max(0.1, delay - 1.2) * 1_000_000_000))
            capture(to: URL(fileURLWithPath: output))
            NSApp.terminate(nil)
        }
    }

    private static func capture(to url: URL) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
              let content = window.contentView
        else {
            let listing = NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) frame=\($0.frame)" }
            FileHandle.standardError.write(Data("找不到可截圖的視窗：\(listing)\n".utf8))
            return
        }
        // 取視窗最外層的檢視，把標題列與工具列一起截進來。
        let view = content.superview ?? content
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: url)
        let size = window.contentLayoutRect.size
        FileHandle.standardError.write(Data("snapshot \(Int(view.bounds.width))x\(Int(view.bounds.height)) content \(Int(size.width))x\(Int(size.height))\n".utf8))
    }
}
#endif
