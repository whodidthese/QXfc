# QXfc 開發與維護

> 狀態：Active
> 權威範圍：建置、測試與除錯參數、多語系的做法、發佈流程、專案結構、第三方元件的處理方式

macOS 上用來快速試聽、比較、裁切與轉檔音效檔的小工具。SwiftUI + AVFoundation，需要 macOS 15 以上。

- Bundle ID：`com.hotsteed.qxfc`（除錯版是 `com.hotsteed.qxfc.debug`，原因見[測試](#測試)）
- 不上 Mac App Store；以 Developer ID 簽章 + 公證的 DMG 發佈，做法見[發佈](#發佈)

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

製作發佈檔（需要網路，要等 Apple 公證兩次；過程中 Mac 的螢幕不能鎖定，鎖定時讀不到公證用的憑證）：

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

單元測試（響度量測、裁切、轉檔、裁切條的縮放計算等音訊核心，共 46 項）：

```bash
Scripts/build.sh test
```

App 自我測試（在真正的 App 裡跑開檔、快捷鍵、裁切、輸入裁切時間、裁切條的縮放與捲動、匯出、貼上、工作空間、語言設定等流程，共 218 項）。全程靜音、在背景執行，設定與資料寫在暫存資料夾，不動到平常的使用紀錄；完整的輸出在 `build/selftest/output.txt`。需要 ffmpeg 產生樣本：

```bash
Scripts/selftest.sh
```

加上 `--lang en|zh-Hant|zh-Hans|ja` 可以指定介面語言，不加就跟隨系統。改了介面或翻譯之後，四種語言各跑一次。

截圖（除錯版的 `--snapshot <png>`，把 App 擺成指定的狀態後截一張視窗圖，參數見 `QXfc/App/DebugHarness.swift`）。下面的腳本用指定的語言拍一組標準畫面，用來檢查文字有沒有被截斷或重疊，也是 README 截圖的來源；「立即重新啟動」也會實際走一次：

```bash
Scripts/snapshots.sh ja build/shots/ja
```

測試時要守的規則：

- 只透過這兩支腳本執行 App，不要直接啟動除錯版。自我測試與截圖都必須搭配 `--isolated`，沒有加會直接結束。
- 測試用的介面語言只用啟動參數指定（腳本已經處理），不要把 `AppleLanguages` 寫進 `com.hotsteed.qxfc` 的設定，那是使用者已安裝的 QXfc 在用的。
- 除錯版的歷史紀錄存在 `~/Library/Application Support/QXfc Debug`，正式版是 `QXfc`，兩邊不共用；除錯版即使沒有加 `--isolated` 啟動，也不會動到使用者的歷史。
- 除錯版用自己的 Bundle ID。系統會把視窗位置寫進以 Bundle ID 為名的設定檔（例如設定視窗），`--isolated` 管不到；分開之後測試才不會動到已安裝的 QXfc。代價是除錯版沒有「文件」資料夾的存取權限，樣本要放在暫存資料夾（腳本已經處理），否則讀檔會卡在系統的詢問視窗。
- 測試完用 `lsregister -u` 取消登記建置成品（腳本已經處理），Finder 的「打開方式」才不會出現重複的 QXfc。

## 多語系

介面有英文、繁體中文、簡體中文、日文。系統語言不在這四種之內時顯示英文。

- 來源語言是英文：程式裡的字串寫英文，翻譯放在 `QXfc/Support/Localizable.xcstrings`（系統顯示的檔案類型名稱在 `InfoPlist.xcstrings`）。「關於 QXfc」視窗的文字是每種語言各一份 `QXfc/Support/<語言>.lproj/Credits.rtf`。
- View 裡的 `Text("…")`、`Button("…")` 會自動查表；View 以外組出來的字串（提示訊息、錯誤訊息、`Format` 的輸出）用 `String(localized:)`。句子要整句翻譯，不要用片段拼接，各語言的語序不同。
- 新增或修改字串時，要自己在字串目錄加上對應的條目：英文、三種翻譯，以及給翻譯者看的註解（出現在哪裡、是什麼意思）。用命令列建置時 Xcode 不會自動同步字串目錄。改完執行下面的檢查，它會找出缺翻譯、空白，以及 `%@` 這類參數對不上的條目：

```bash
Scripts/check-strings.sh en zh-Hant zh-Hans ja
```

- 不翻譯的文字：寫進檔名的後綴（`_trim`、`_norm`、`_gain`）、格式與編碼名稱、只有數字與單位的文字（`−14.0 LUFS`、`192 kbps`）、自我測試與除錯工具的輸出、設定視窗裡的語言名稱（固定用該語言自己的寫法）。
- 英文比中文長，日文更長。編輯面板的控制項寬度由文字決定，不要寫死寬度；改版面後四種語言都要重拍截圖檢查。
- 語言設定（設定視窗，`⌘,`）存在 App 自己設定裡的 `AppleLanguages`，和「系統設定」為個別 App 指定語言寫的是同一個鍵。系統在啟動時才讀它，所以改了要重新啟動才生效。程式在 `QXfc/App/LanguageSetting.swift`。
- 加一種語言：兩個字串目錄各加一組翻譯、加一份 `<語言>.lproj/Credits.rtf`、在 `AppLanguage` 加一個選項，並把語言代碼加進 `Scripts/selftest.sh` 與 `Scripts/snapshots.sh` 接受的清單。

## 專案結構

```
project.yml               XcodeGen 的專案定義
QXfc/Audio/               音訊核心：解碼、響度量測（BS.1770）、波形與它的縮放計算、播放引擎、匯出、MP3 編碼
QXfc/App/                 App 進入點、AppState（全部狀態與操作）、裁切條的縮放、視窗大小、快捷鍵、除錯與自我測試
QXfc/Stores/              歷史紀錄、工作空間
QXfc/Views/               主面板、編輯面板、側邊面板、波形
QXfc/Support/             Info.plist、圖示、橋接標頭、第三方授權、字串目錄與各語言的「關於」文字
QXfcTests/                音訊核心的單元測試
Scripts/                  建置（含 LAME）、發佈、測試、截圖、翻譯檢查、產生圖示與測試樣本
docs/agents/              開發與維護（這份文件）
docs/issues/              待處理的發現與後續規劃（Roadmap）
docs/devlog/              各版本的結果與驗收紀錄
```

App Icon 由 `Scripts/make-icon.swift` 畫出來，改了圖樣後執行 `swift Scripts/make-icon.swift` 重新產生整組尺寸。

## 後續規劃

要評估的修正與改進（尚未排期）記在 [docs/issues/2026-12-24-roadmap.md](../issues/2026-12-24-roadmap.md)。

各版本的發佈與驗收結果：[0.1.2](../devlog/2026-12-29-qxfc-0.1.2.md)、[0.1.1](../devlog/2026-12-24-qxfc-0.1.1.md)、[0.1.0](../devlog/2026-12-24-qxfc-0.1.0.md)。

## 第三方元件

MP3 編碼使用 [LAME](https://lame.sourceforge.io) 4.1（LGPL）。它由 `Scripts/build-lame.sh` 從未修改的原始碼建置，只含編碼功能，以動態函式庫的形式放在 App 的 `Contents/Frameworks/libmp3lame.dylib`。

授權全文在 `QXfc/Support/Licenses/LAME-COPYING.txt`，會隨 App 附在 `Contents/Resources`；「關於 QXfc」視窗也有簡短說明（每種語言各一份 `QXfc/Support/<語言>.lproj/Credits.rtf`）。更換 LAME 版本時，這些檔案要一起更新。
