#!/bin/bash
# 在真正的 App 裡把主要流程跑一遍（開檔、快捷鍵、裁切、匯出、轉檔、貼上、工作空間）。
# 全程靜音、在背景執行，設定與歷史寫在 build/selftest，不動到你平常的使用紀錄。
# 用法：Scripts/selftest.sh          只列出沒通過的項目與總結
#       Scripts/selftest.sh -v       列出每一項
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
Scripts/build.sh Debug >/dev/null
SAMPLES="$ROOT/build/test-samples"
[ -f "$SAMPLES/video.mp4" ] || Scripts/make-test-samples.sh "$SAMPLES" >/dev/null
WORK="$ROOT/build/selftest"
rm -rf "$WORK"; mkdir -p "$WORK"
# -g：不搶走目前視窗的焦點。-W：等 App 結束。
open -g -n -W --stderr "$WORK/output.txt" -a "$ROOT/build/DerivedData/Build/Products/Debug/QXfc.app" \
  --args --isolated "$WORK/isolated" --selftest "$SAMPLES" --selftest-work "$WORK/files"
if [ "${1:-}" = "-v" ]; then
  grep -E "^(PASS|FAIL|SELFTEST)" "$WORK/output.txt" | awk '!seen[$0]++'
else
  grep -E "^(FAIL|SELFTEST)" "$WORK/output.txt" | awk '!seen[$0]++'
fi
grep -q "^SELFTEST [0-9]* passed, 0 failed" "$WORK/output.txt"
