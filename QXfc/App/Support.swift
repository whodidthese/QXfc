import AppKit
import Foundation

/// 執行環境。除錯版可用 `--isolated <資料夾>` 啟動，設定與資料都寫到別處，不動到正式的使用紀錄。
enum AppEnvironment {
    static let arguments = CommandLine.arguments

    static func value(after flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    static let isolatedRoot: URL? = {
        #if DEBUG
        if let path = value(after: "--isolated") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return nil
    }()

    static let isolatedSuite = "com.hotsteed.qxfc.isolated"

    static let defaults: UserDefaults = {
        guard isolatedRoot != nil else { return .standard }
        // 每次都從乾淨的設定開始。
        let suite = isolatedSuite
        guard let isolated = UserDefaults(suiteName: suite) else { return .standard }
        for key in isolated.persistentDomain(forName: suite)?.keys.map({ $0 }) ?? [] {
            isolated.removeObject(forKey: key)
        }
        return isolated
    }()

    /// 存放歷史紀錄等資料的資料夾。
    static let supportDirectory: URL = {
        let url: URL
        if let isolatedRoot {
            url = isolatedRoot.appendingPathComponent("support", isDirectory: true)
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            // 除錯版用自己的資料夾：不管怎麼啟動，都不會讀寫已安裝的 QXfc 的歷史紀錄。
            #if DEBUG
            url = base.appendingPathComponent("QXfc Debug", isDirectory: true)
            #else
            url = base.appendingPathComponent("QXfc", isDirectory: true)
            #endif
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
}

/// 版面尺寸。
enum Layout {
    static let minLeftWidth: CGFloat = 580
    static let defaultLeftWidth: CGFloat = 620
    static let sideWidth: CGFloat = 300
    static let compactHeight: CGFloat = 196
    static let editHeight: CGFloat = 252
    static let sideMinHeight: CGFloat = 448

    static func minContentHeight(edit: Bool, side: Bool) -> CGFloat {
        var height = compactHeight + (edit ? editHeight + 1 : 0)
        if side { height = max(height, sideMinHeight) }
        return height
    }
}

/// 顯示用的文字格式。
enum Format {
    /// 排版用的減號（U+2212），比連字號好看也等寬。
    static let minus = "\u{2212}"

    /// 時間：`0:03.25`；超過一小時為 `1:02:03`。
    static func time(_ seconds: Double, fraction: Bool = true) -> String {
        guard seconds.isFinite, seconds >= 0 else { return fraction ? "0:00.00" : "0:00" }
        if seconds >= 3600 {
            let total = Int(seconds)
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        if fraction {
            // 1.15 × 100 的浮點結果略小於 115，直接捨去會少百分之一秒。補的量遠小於一個取樣。
            let hundredths = Int((seconds * 100 + 1e-6).rounded(.down))
            return String(format: "%d:%02d.%02d", hundredths / 6000, (hundredths / 100) % 60, hundredths % 100)
        }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// 解析使用者輸入的時間：`秒`、`分:秒`、`時:分:秒`，秒可以有小數，全形數字與標點也接受。
    /// 看不懂時回傳 nil。數值再大都會回傳有限的數字。
    static func parseTime(_ text: String) -> Double? {
        // 「。」是中文輸入法按句點鍵的結果，全形轉半形後是「｡」。
        let normalized = (text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text)
            .replacingOccurrences(of: "｡", with: ".")
            .replacingOccurrences(of: "。", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.range(of: #"^([0-9]+:){0,2}([0-9]+\.?[0-9]*|\.[0-9]+)$"#, options: .regularExpression) != nil
        else { return nil }
        var total = 0.0
        for (index, part) in normalized.split(separator: ":").enumerated() {
            guard let value = Double(part), index == 0 || value < 60 else { return nil }
            total = total * 60 + value
        }
        return min(total, .greatestFiniteMagnitude)
    }

    /// 分貝或 LUFS 數值，例如 `−14.3`、`+3.0`。
    static func decibels(_ value: Double, digits: Int = 1, showPlus: Bool = false) -> String {
        guard value > -119 else { return "\(minus)∞" }
        let rounded = (value * pow(10, Double(digits))).rounded() / pow(10, Double(digits))
        let magnitude = String(format: "%.\(digits)f", abs(rounded))
        if rounded < 0 { return minus + magnitude }
        return (showPlus && rounded > 0 ? "+" : "") + magnitude
    }

    static func sampleRate(_ rate: Double) -> String {
        let khz = rate / 1000
        return khz == khz.rounded() ? String(format: "%.0f kHz", khz) : String(format: "%.1f kHz", khz)
    }

    static func channels(_ count: Int) -> String {
        switch count {
        case 1: return String(localized: "Mono")
        case 2: return String(localized: "Stereo")
        default: return String(localized: "\(count) channels")
        }
    }

    static func fileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// 主面板標題下方的一行檔案資訊。
    static func summary(_ info: TrackInfo) -> String {
        var parts = [sampleRate(info.sampleRate), channels(info.channels)]
        if info.isLossy {
            var codec = info.codec
            if info.duration > 0.5, info.fileSize > 0, !info.hasVideo {
                let kbps = Double(info.fileSize) * 8 / info.duration / 1000
                codec += String(format: " %.0f kbps", kbps)
            }
            parts.append(codec)
        } else {
            if let depth = info.bitDepth {
                parts.append(info.isFloat ? String(localized: "\(depth)-bit float") : "\(depth)-bit")
            }
            parts.append(info.codec)
        }
        parts.append(fileSize(info.fileSize))
        return parts.joined(separator: " · ")
    }
}

enum FileNaming {
    /// 在資料夾裡找一個不會撞名的路徑：`名稱.副檔名`、`名稱-2.副檔名`、`名稱-3.副檔名`…
    static func uniqueURL(in directory: URL, baseName: String, fileExtension: String) -> URL {
        let manager = FileManager.default
        var candidate = directory.appendingPathComponent(baseName).appendingPathExtension(fileExtension)
        var counter = 2
        while manager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName)-\(counter)").appendingPathExtension(fileExtension)
            counter += 1
        }
        return candidate
    }

    static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.resolvingSymlinksInPath().path == b.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

extension URL {
    var isDirectoryOnDisk: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    var existsOnDisk: Bool {
        FileManager.default.fileExists(atPath: path)
    }
}
