#!/bin/bash
# 在真正的 App 裡把主要流程跑一遍（開檔、快捷鍵、裁切、匯出、轉檔、貼上、工作空間、語言設定）。
# 全程靜音、在背景執行，設定與歷史寫在暫存資料夾，不動到你平常的使用紀錄。
# 完整的輸出在 build/selftest/output.txt。
# 用法：Scripts/selftest.sh                                  只列出沒通過的項目與總結
#       Scripts/selftest.sh -v                               列出每一項
#       Scripts/selftest.sh --lang en|zh-Hant|zh-Hans|ja     介面用指定的語言（預設跟隨系統）
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
VERBOSE=""
LANG_ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    -v) VERBOSE=1; shift ;;
    --lang)
      case "${2:-}" in
        en|zh-Hant|zh-Hans|ja) ;;
        *) echo "--lang 要接 en、zh-Hant、zh-Hans 或 ja" >&2; exit 2 ;;
      esac
      # 用啟動參數指定語言，只對這一次有效，不會寫進任何設定。
      LANG_ARGS=(-AppleLanguages "($2)"); shift 2 ;;
    *) echo "不認得的參數：$1" >&2; exit 2 ;;
  esac
done
Scripts/build.sh Debug >/dev/null
SAMPLES="$ROOT/build/test-samples"
[ -f "$SAMPLES/video.mp4" ] || Scripts/make-test-samples.sh "$SAMPLES" >/dev/null
APP="$ROOT/build/DerivedData/Build/Products/Debug/QXfc.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# 專案可能放在「文件」裡，除錯版沒有那裡的存取權限，讀檔會卡在系統的詢問視窗，所以檔案都放暫存資料夾。
WORK="$(mktemp -d "${TMPDIR:-/tmp}/qxfc-selftest.XXXXXX")"
cleanup() {
  rm -rf "$WORK"
  # 取消登記建置成品，Finder 的「打開方式」才不會出現重複的 QXfc。
  "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
}
trap cleanup EXIT
cp -R "$SAMPLES" "$WORK/samples"
# -g：不搶走目前視窗的焦點。-W：等 App 結束。
open -g -n -W --stderr "$WORK/output.txt" -a "$APP" \
  --args --isolated "$WORK/isolated" --selftest "$WORK/samples" --selftest-work "$WORK/files" ${LANG_ARGS[@]+"${LANG_ARGS[@]}"}
RESULT="$ROOT/build/selftest/output.txt"
mkdir -p "$ROOT/build/selftest"
cp "$WORK/output.txt" "$RESULT"
PATTERN="^(FAIL|SELFTEST)"
[ -n "$VERBOSE" ] && PATTERN="^(PASS|FAIL|SELFTEST)"
grep -E "$PATTERN" "$RESULT" | awk '!seen[$0]++'
grep -q "^SELFTEST [0-9]* passed, 0 failed" "$RESULT"
