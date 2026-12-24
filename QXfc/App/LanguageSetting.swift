import AppKit
import Foundation

/// 介面語言。語言名稱固定用該語言自己的寫法，不翻譯。
enum AppLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case traditionalChinese = "zh-Hant"
    case simplifiedChinese = "zh-Hans"
    case japanese = "ja"

    var id: String { rawValue }

    var nativeName: String {
        switch self {
        case .english: return "English"
        case .traditionalChinese: return "繁體中文"
        case .simplifiedChinese: return "简体中文"
        case .japanese: return "日本語"
        }
    }

    /// 從系統寫的語言代碼找出對應的語言，例如 `ja-TW`、`zh-Hant-TW`、`zh-HK`。
    init?(identifier: String) {
        let full = Locale.Language(identifier: Locale.Language(identifier: identifier).maximalIdentifier)
        switch full.languageCode?.identifier {
        case "en": self = .english
        case "ja": self = .japanese
        case "zh": self = full.script?.identifier == "Hans" ? .simplifiedChinese : .traditionalChinese
        default: return nil
        }
    }
}

/// 只套用在這個 App 的語言設定。
///
/// 存在 App 自己設定裡的 `AppleLanguages`，和「系統設定」裡為個別 App 指定語言時寫的是同一個鍵，兩邊會一致。
/// 系統在 App 啟動時讀這個值，所以改了之後要重新啟動才會生效。隔離模式下讀寫的是隔離的設定。
enum LanguageSetting {
    private static let key = "AppleLanguages"

    private static var domain: String {
        AppEnvironment.isolatedRoot == nil ? (Bundle.main.bundleIdentifier ?? "") : AppEnvironment.isolatedSuite
    }

    /// App 啟動時的設定，也就是現在畫面上用的語言。啟動時就要讀一次，之後的變更才比得出來。
    static let atLaunch = current

    /// 目前指定的語言；nil 表示跟隨系統。
    ///
    /// 直接讀設定檔裡的值：`UserDefaults` 的一般讀法在沒有指定時，會回傳整個系統的語言清單。
    static var current: AppLanguage? {
        get {
            let stored = AppEnvironment.defaults.persistentDomain(forName: domain)?[key] as? [String]
            return stored?.first.flatMap(AppLanguage.init(identifier:))
        }
        set {
            if let newValue {
                AppEnvironment.defaults.set([newValue.rawValue], forKey: key)
            } else {
                AppEnvironment.defaults.removeObject(forKey: key)
            }
        }
    }
}

/// 結束 App 再重新開啟。
@MainActor
enum AppRestart {
    /// 由一個小的背景程序等這個 App 完全結束後再開啟，新的 App 才讀得到剛存好的設定。
    /// 結束走的是一般的流程，和使用者自己按「結束」一樣會先存檔。
    static func restart(openArguments: [String] = [Bundle.main.bundlePath]) {
        // 最多等 30 秒。結束被擋下來時就放棄，不會在使用者之後自己結束時又把 App 打開。
        let script = """
            pid=$1; shift; count=0
            while kill -0 "$pid" 2>/dev/null; do
              count=$((count + 1)); [ "$count" -gt 300 ] && exit 0
              sleep 0.1
            done
            exec /usr/bin/open "$@"
            """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, "qxfc-restart", String(ProcessInfo.processInfo.processIdentifier)] + openArguments
        do {
            try helper.run()
        } catch {
            NSApp.presentError(error)
            return
        }
        NSApp.terminate(nil)
    }
}
