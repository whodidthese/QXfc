#!/bin/bash
# 在本機建置 QXfc（不需要開發者憑證，使用本機簽章）。
# 用法：Scripts/build.sh [Debug|Release]      預設 Release，成品複製到 dist/QXfc.app
#       Scripts/build.sh test                 執行單元測試
set -euo pipefail
cd "$(dirname "$0")/.."
MODE="${1:-Release}"
command -v xcodegen >/dev/null || { echo "找不到 xcodegen，請先安裝：brew install xcodegen" >&2; exit 1; }
# MP3 編碼用的 LAME：還沒建置過（或版本不同）時先從原始碼建置，已經有了會直接略過。
Scripts/build-lame.sh
xcodegen generate >/dev/null

# Release 要同時包含 arm64 與 x86_64，所以目的地用不指定機型的 generic。
DESTINATION='platform=macOS,arch=arm64'
[ "$MODE" = "Release" ] && DESTINATION='generic/platform=macOS'
# 本機簽章沒有 Team ID，強化執行環境（hardened runtime）會拒絕載入 App 內附的 LAME，一開啟就當掉，
# 所以只在這裡關掉。project.yml 裡仍是開啟的，Developer ID 簽章的發佈版要保持開啟。
COMMON=(-project QXfc.xcodeproj -scheme QXfc -destination "$DESTINATION"
        -derivedDataPath build/DerivedData CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=
        ENABLE_HARDENED_RUNTIME=NO)
mkdir -p build
if [ "$MODE" = "test" ]; then
  xcodebuild "${COMMON[@]}" test > build/xcodebuild.log 2>&1 || { grep -E "error:|failed|XCTAssert" build/xcodebuild.log | head -40; exit 1; }
  grep -E "Executed [0-9]+ tests" build/xcodebuild.log | tail -1
  exit 0
fi

xcodebuild "${COMMON[@]}" -configuration "$MODE" build > build/xcodebuild.log 2>&1 || { grep -E "error:" build/xcodebuild.log | head -40; exit 1; }
PRODUCT="build/DerivedData/Build/Products/$MODE/QXfc.app"
if [ "$MODE" = "Release" ]; then
  mkdir -p dist
  rm -rf dist/QXfc.app
  cp -R "$PRODUCT" dist/QXfc.app
  echo "已建置：dist/QXfc.app"
else
  echo "已建置：$PRODUCT"
fi
