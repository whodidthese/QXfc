#!/bin/bash
# 製作可以交給別人安裝的 QXfc：Developer ID 簽章 → Apple 公證 → 裝訂公證票證 → DMG。
# 用法：Scripts/release.sh                    成品在 dist/QXfc-<版本>.dmg
#       Scripts/release.sh --skip-notarize    不上傳、不公證，只測試建置、簽章與打包，
#                                             成品在 dist/QXfc-<版本>-unnotarized.dmg（不要發給別人）
# 事前準備見 docs/agents/development.md 的「發佈」。中間檔都在 build/release/，每次執行會先清空；不會動到 dist/QXfc.app。
set -euo pipefail
cd "$(dirname "$0")/.."

TEAM_ID="${TEAM_ID:-GQLJL6AM7K}"
NOTARY_PROFILE="${NOTARY_PROFILE:-qxfc-notary}"   # notarytool 存在鑰匙圈裡的憑證名稱

WORK="build/release"
APP="$WORK/QXfc.app"
ARCHIVE="$WORK/QXfc.xcarchive"
LOG="$WORK/xcodebuild.log"
RELEASE_ARCHS=(arm64 x86_64)

NOTARIZE=1
[ $# -le 1 ] || { echo "用法：Scripts/release.sh [--skip-notarize]" >&2; exit 2; }
case "${1:-}" in
  "") ;;
  --skip-notarize) NOTARIZE=0 ;;
  *) echo "用法：Scripts/release.sh [--skip-notarize]" >&2; exit 2 ;;
esac

step() { printf '\n==> %s\n' "$1"; }
fail() { echo "發佈中止：$1" >&2; exit 1; }

command -v xcodegen >/dev/null || fail "找不到 xcodegen，請先安裝：brew install xcodegen"

# 只用「憑證種類 + Team ID」找憑證，取它的 SHA-1 來簽章，不必把持有人姓名寫進檔案。
IDENTITY="$(security find-identity -v -p codesigning \
  | awk -v team="($TEAM_ID)" '/"Developer ID Application: / && index($0, team) && !found { print $2; found = 1 }')"
[ -n "$IDENTITY" ] || fail "鑰匙圈裡沒有 Team ID ${TEAM_ID} 的 Developer ID Application 憑證"

# ---- 簽章檢查 ----

# 檢查一個已簽章的項目（App、動態函式庫或 DMG）的簽署者與時間戳記；第二個參數起是額外的 codesign 選項。
check_signer() {
  local target="$1" info
  shift
  info="$(codesign -d --verbose=4 "$@" "$target" 2>&1)" || fail "讀不到簽章：${target}"
  grep -q '^Authority=Developer ID Application: ' <<< "$info" || fail "不是用 Developer ID Application 簽章：${target}"
  grep -qx "TeamIdentifier=$TEAM_ID" <<< "$info" || fail "簽章的 Team ID 不是 ${TEAM_ID}：${target}"
  grep -q '^Timestamp=' <<< "$info" || fail "簽章沒有安全時間戳記：${target}"
}

# 檢查 App 裡的一個執行檔或函式庫，每個架構都看。
check_macho() {
  local file="$1" arch info entitlements deps others
  codesign --verify --strict --all-architectures "$file" || fail "簽章無效：${file}"
  for arch in "${RELEASE_ARCHS[@]}"; do
    lipo "$file" -verify_arch "$arch" || fail "缺少 ${arch}：${file}"
    check_signer "$file" --architecture "$arch"
    info="$(codesign -d --verbose=4 --architecture "$arch" "$file" 2>&1)"
    grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' <<< "$info" \
      || fail "沒有開啟強化執行環境（hardened runtime，${arch}）：${file}"
    entitlements="$(codesign -d --entitlements - --xml --architecture "$arch" "$file" 2>/dev/null)" \
      || fail "讀不到授權項目（${arch}）：${file}"
    if grep -q 'get-task-allow' <<< "$entitlements"; then
      fail "含有除錯用的 get-task-allow，公證會被退回（${arch}）：${file}"
    fi
    # 只能連結系統函式庫，或以 @ 開頭、從 App 內尋找的函式庫；搜尋路徑（rpath）也一樣。
    deps="$(otool -arch "$arch" -L "$file" | awk '/compatibility version/ { print $1 }'
            otool -arch "$arch" -l "$file" | awk '$1 == "cmd" { rpath = ($2 == "LC_RPATH") } rpath && $1 == "path" { print $2 }')"
    others="$(grep -v -E '^(@(rpath|executable_path|loader_path)(/.*)?|/usr/lib/.*|/System/Library/.*)$' <<< "$deps" || true)"
    [ -z "$others" ] || fail "連結到 App 與系統以外的路徑（${arch}）：${file} → ${others}"
  done
}

check_app() {
  local file count=0
  codesign --verify --deep --strict --all-architectures "$APP" || fail "App 簽章無效"
  [ -f "$APP/Contents/MacOS/QXfc" ] || fail "App 裡沒有主程式"
  [ -f "$APP/Contents/Frameworks/libmp3lame.dylib" ] || fail "App 裡沒有附上 libmp3lame.dylib"
  while IFS= read -r -d '' file; do
    case "$(file -b "$file")" in *Mach-O*) ;; *) continue ;; esac
    check_macho "$file"
    count=$((count + 1))
    echo "通過：${file#"$APP"/}"
  done < <(find "$APP" -type f -print0)
  [ "$count" -ge 2 ] || fail "只找到 ${count} 個執行檔，預期至少有主程式與 libmp3lame.dylib"
}

# ---- 公證 ----

# notarize <要上傳的檔案> <名稱>：上傳並等待結果，不是 Accepted 就印出公證紀錄並中止。
notarize() {
  local file="$1" result="$WORK/notary-$2.json" id status rc=0
  xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json > "$result" || rc=$?
  id="$(plutil -extract id raw -o - "$result" 2>/dev/null)" || id=""
  status="$(plutil -extract status raw -o - "$result" 2>/dev/null)" || status=""
  if [ "$rc" -ne 0 ] || [ "$status" != "Accepted" ]; then
    echo "notarytool 的回應（結束碼 ${rc}）：" >&2
    cat "$result" >&2
    if [ -n "$id" ]; then
      echo "公證紀錄：" >&2
      xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2 || true
    fi
    fail "公證沒有通過：${file}（狀態：${status:-不明}）"
  fi
  echo "公證通過：${file}（${id}）"
}

# ---- 建置 ----

step "準備 LAME 與 Xcode 專案"
Scripts/build-lame.sh
xcodegen generate >/dev/null

step "建置發佈版（Developer ID 簽章）"
rm -rf "$WORK"
mkdir -p "$WORK" dist
echo "第一次簽章時 macOS 可能會詢問是否允許使用鑰匙圈裡的金鑰，請在畫面上回答。"
xcodebuild -project QXfc.xcodeproj -scheme QXfc -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$WORK/DerivedData" -archivePath "$ARCHIVE" \
  ARCHS="${RELEASE_ARCHS[*]}" ONLY_ACTIVE_ARCH=NO \
  ENABLE_HARDENED_RUNTIME=YES \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$IDENTITY" DEVELOPMENT_TEAM="$TEAM_ID" \
  OTHER_CODE_SIGN_FLAGS=--timestamp CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  archive > "$LOG" 2>&1 \
  || { grep -E "error:|errSec" "$LOG" | head -40 >&2 || true; fail "建置失敗，記錄在 ${LOG}"; }
ditto "$ARCHIVE/Products/Applications/QXfc.app" "$APP"

VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Contents/Info.plist")"
[[ "$VERSION" =~ ^[0-9A-Za-z.-]+$ ]] || fail "App 的版本號不正確：${VERSION}"
echo "已建置：${APP}（${VERSION}）"

step "檢查 App"
check_app

if [ "$NOTARIZE" = 1 ]; then
  step "公證 App"
  ditto -c -k --keepParent "$APP" "$WORK/QXfc.zip"
  notarize "$WORK/QXfc.zip" app
  xcrun stapler staple "$APP"
  DMG_NAME="QXfc-$VERSION.dmg"
else
  DMG_NAME="QXfc-$VERSION-unnotarized.dmg"
fi

# ---- DMG ----

# 先在 build/release 做好，全部完成才放進 dist，避免留下做到一半的成品。
step "製作 DMG"
STAGE="$WORK/dmg"
DMG="$WORK/$DMG_NAME"
mkdir "$STAGE"
ditto "$APP" "$STAGE/QXfc.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname QXfc -srcfolder "$STAGE" -fs APFS -format UDZO "$DMG" >/dev/null
codesign --sign "$IDENTITY" --timestamp "$DMG"
codesign --verify --strict "$DMG" || fail "DMG 簽章無效"
check_signer "$DMG"

if [ "$NOTARIZE" = 1 ]; then
  step "公證 DMG"
  notarize "$DMG" dmg
  xcrun stapler staple "$DMG"
fi

# ---- 最後確認 ----

step "最後確認"
if [ "$NOTARIZE" = 1 ]; then
  codesign --verify --deep --strict --all-architectures "$APP" || fail "App 簽章無效"
  xcrun stapler validate "$APP" || fail "App 沒有裝訂好公證票證"
  xcrun stapler validate "$DMG" || fail "DMG 沒有裝訂好公證票證"
  spctl -a -vv -t exec "$APP" || fail "Gatekeeper 不接受 App"
  spctl -a -vv -t open --context context:primary-signature "$DMG" || fail "Gatekeeper 不接受 DMG"
else
  echo "未公證，Gatekeeper 顯示 rejected 是正常的："
  spctl -a -vv -t exec "$APP" || true
  spctl -a -vv -t open --context context:primary-signature "$DMG" || true
fi
mv -f "$DMG" "dist/$DMG_NAME"

echo
echo "成品：dist/${DMG_NAME}"
echo "大小：$(stat -f %z "dist/$DMG_NAME") 位元組"
echo "sha256：$(shasum -a 256 "dist/$DMG_NAME" | cut -d' ' -f1)"
if [ "$NOTARIZE" = 0 ]; then echo "這個檔案沒有公證，只供測試，不要發給別人。"; fi
