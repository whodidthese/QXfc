# QXfc

macOS 上用來快速試聽、比較、裁切與轉檔音效檔的小工具。SwiftUI + AVFoundation，需要 macOS 15 以上。

![QXfc 的主面板、編輯面板與歷史面板](docs/screenshot.png)

- Bundle ID：`com.hotsteed.qxfc`
- 不上 Mac App Store；以 Developer ID 簽章 + 公證的 DMG 發佈，做法見[發佈](#發佈)

## 功能

- **開檔**：Finder 右鍵「打開方式」、把檔案拖進視窗、`⌘O`、`⌘V` 貼上（Finder 複製的檔案，或檔案路徑文字）。一次開多個檔案時全部進歷史，播放第一個。
- **試聽**：載入後自動播放；波形可點、可拖曳定位；循環播放；顯示整個檔案的響度（LUFS）與真實峰值。
- **等響度試聽**：播放時把音量對齊到目標響度（預設 −14 LUFS），方便公平比較，不會更動檔案。
- **歷史**：播放過的檔案列在右側面板，點一下再聽，`↑` `↓` 切換。
- **工作空間**：指定一個資料夾，把要比較的檔案複製進去、匯出的成果也存進去，原始檔不會被更動。
- **編輯**：裁切頭尾（切點可加 5 毫秒淡入淡出，預設開啟）、音量對齊（響度／峰值／手動）、轉成 WAV、AIFF、FLAC、M4A（AAC）、MP3。
- **影片檔**（MP4、MOV、M4V）只播放音軌，波形左上角會標示「影片」，可另存成純聲音檔。
- 永遠不覆寫原始檔：匯出遇到同名檔案時自動加序號。

系統本身能解碼的格式都能開（WAV、AIFF、CAF、FLAC、MP3、M4A、Ogg Vorbis、Opus 等）。WebM 不支援。

### 音量對齊的規則

| 模式 | 做法 |
| --- | --- |
| 響度 | 調到目標 LUFS（預設 −14）。往上拉時峰值不超過上限（預設 −1 dB），超過就只拉到上限並顯示差距，不加限幅器。 |
| 峰值 | 把真實峰值調到上限。 |
| 手動 | 直接加減 dB。 |

短於 0.4 秒的聲音量不出標準的整體響度，「響度」模式會自動改用峰值。

## 快捷鍵

| 按鍵 | 動作 |
| --- | --- |
| 空白鍵 | 播放／暫停 |
| Return | 從頭播放 |
| `←` `→` | 前後跳轉（加 `⇧` 每次 0.1 秒） |
| `↑` `↓` | 上一個／下一個檔案（歷史或工作空間清單） |
| L | 循環播放 |
| G | 等響度試聽 |
| I／O | 把裁切的起點／終點設在目前的播放位置 |
| `⌘O` | 開啟檔案 |
| `⌘V` | 從剪貼簿開啟 |
| `⌘D` | 把目前的檔案複製到工作空間 |
| `⌘E` | 匯出（用建議的檔名直接存檔） |
| `⇧⌘S` | 另存新檔（自己決定檔名與位置） |
| `⌘1` | 編輯面板 |
| `⌘2`／`⌘3` | 歷史／工作空間 |
| `⌥⌘T` | 視窗置頂 |

單鍵快捷鍵只在主視窗、沒有在輸入文字時作用，並且依按鍵的位置判斷，切到注音等中文輸入法時一樣有效。

## 建置

需要 Xcode 與 Homebrew。

```bash
brew install xcodegen
```

```bash
Scripts/build.sh
```

成品在 `dist/QXfc.app`，同時支援 Apple 晶片與 Intel（本機簽章，只適合在自己這台 Mac 上用）。

第一次建置時會先執行 `Scripts/build-lame.sh`，準備 MP3 編碼用的 LAME：透過 Homebrew 下載 LAME 4.1 的原始碼（只下載，不會安裝），核對 sha256 後建置成支援 macOS 15 以上的動態函式庫，放在 `build/vendor/lame`。之後會直接沿用，要重新建置時執行 `Scripts/build-lame.sh --force`。

也可以用 Xcode 開發：先執行過一次 `Scripts/build-lame.sh`，再 `xcodegen generate`，然後打開 `QXfc.xcodeproj`。專案檔由 `project.yml` 產生，不進版本控制；增減檔案後重新執行 `xcodegen generate`。

## 發佈

要交給別人安裝時，用這個流程製作 DMG；`Scripts/build.sh` 的成品只適合自己用。

事前準備（只需要做一次）：

- 鑰匙圈裡要有 Developer ID Application 憑證（Team ID `GQLJL6AM7K`）。
- 由 Owner 自己在終端機執行下面的指令，依提示輸入 Apple ID 與 App 專用密碼。憑證會以 `qxfc-notary` 為名存進鑰匙圈，不會寫進專案。

```bash
xcrun notarytool store-credentials "qxfc-notary" --team-id GQLJL6AM7K
```

製作發佈檔（需要網路，要等 Apple 公證兩次）：

```bash
Scripts/release.sh
```

成品在 `dist/QXfc-<版本>.dmg`，版本號取自 `project.yml` 的 `MARKETING_VERSION`。腳本依序做這些事：

1. 準備 LAME，另外建置一份發佈版（同時支援 Apple 晶片與 Intel），用 Developer ID 簽章。
2. 檢查簽章、架構與連結的函式庫，有問題就停下來，不會上傳。
3. 把 App 上傳給 Apple 公證，通過後把公證票證裝訂到 App 上。
4. 製作 DMG 並簽章，再公證、裝訂一次。
5. 用 macOS 的檢查工具確認 App 與 DMG 都會被接受，列出檔案大小與 sha256。

第一次簽章時，macOS 可能會詢問是否允許使用鑰匙圈裡的金鑰，需要在畫面上回答。中間檔與記錄在 `build/release`，不會動到 `dist/QXfc.app`。

只想確認建置、簽章與打包是否正常時，加上 `--skip-notarize`：不會上傳任何東西，成品是 `dist/QXfc-<版本>-unnotarized.dmg`，不要發給別人。

```bash
Scripts/release.sh --skip-notarize
```

收到 DMG 的人：打開 DMG，把 QXfc 拖到「應用程式」（Applications），再從那裡開啟。

## 測試

單元測試（響度量測、裁切、轉檔等音訊核心，共 32 項）：

```bash
Scripts/build.sh test
```

App 自我測試（在真正的 App 裡跑開檔、快捷鍵、裁切、匯出、貼上、工作空間等流程，共 89 項）。全程靜音、在背景執行，資料寫在 `build/selftest`，不動到平常的使用紀錄。需要 ffmpeg 產生樣本：

```bash
Scripts/selftest.sh
```

除錯版另外支援 `--snapshot <png>`，可以把 App 擺成指定的狀態後截一張視窗圖，參數見 `QXfc/App/DebugHarness.swift`。

## 專案結構

```
project.yml               XcodeGen 的專案定義
QXfc/Audio/               音訊核心：解碼、響度量測（BS.1770）、波形、播放引擎、匯出、MP3 編碼
QXfc/App/                 App 進入點、AppState（全部狀態與操作）、視窗大小、快捷鍵、除錯與自我測試
QXfc/Stores/              歷史紀錄、工作空間
QXfc/Views/               主面板、編輯面板、側邊面板、波形
QXfc/Support/             Info.plist、圖示、橋接標頭、第三方授權
QXfcTests/                音訊核心的單元測試
Scripts/                  建置（含 LAME）、測試、產生圖示與測試樣本
docs/issues/              待處理的發現與後續規劃（Roadmap）
docs/devlog/              各版本的結果與驗收紀錄
```

App Icon 由 `Scripts/make-icon.swift` 畫出來，改了圖樣後執行 `swift Scripts/make-icon.swift` 重新產生整組尺寸。

## 後續規劃

0.1.0 之後要評估的修正與改進（尚未排期）記在 [docs/issues/2026-12-24-roadmap.md](docs/issues/2026-12-24-roadmap.md)。

0.1.0 的發佈與驗收結果在 [docs/devlog/2026-12-24-qxfc-0.1.0.md](docs/devlog/2026-12-24-qxfc-0.1.0.md)。

## 第三方元件

MP3 編碼使用 [LAME](https://lame.sourceforge.io) 4.1（LGPL）。它由 `Scripts/build-lame.sh` 從未修改的原始碼建置，只含編碼功能，以動態函式庫的形式放在 App 的 `Contents/Frameworks/libmp3lame.dylib`。

授權全文在 `QXfc/Support/Licenses/LAME-COPYING.txt`，會隨 App 附在 `Contents/Resources`；「關於 QXfc」視窗也有簡短說明（`QXfc/Support/Credits.rtf`）。更換 LAME 版本時，這兩個檔案要一起更新。

## 授權

QXfc 自己的程式碼以 MIT 授權釋出，全文見 [LICENSE](LICENSE)。

App 內附的 LAME 是獨立的第三方元件，授權是 LGPL，不適用 MIT，見上面的「第三方元件」。
