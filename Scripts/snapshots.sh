#!/bin/bash
# 用指定的語言拍一組標準畫面，用來驗收翻譯與排版，也可以當 README 的截圖。
# 全程靜音、在背景執行，使用隔離的設定，不動到你平常的使用紀錄。
# 用法：Scripts/snapshots.sh <en|zh-Hant|zh-Hans|ja> <輸出資料夾>
# 「-min」結尾的圖是視窗縮到最小寬度時的畫面，其他是預設寬度。選單不會出現在截圖裡，文字列在 menu.txt。
set -euo pipefail
CALLER="$(pwd)"
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
case "${1:-}" in
  en|zh-Hant|zh-Hans|ja) ;;
  *) echo "用法：Scripts/snapshots.sh <en|zh-Hant|zh-Hans|ja> <輸出資料夾>" >&2; exit 2 ;;
esac
[ -n "${2:-}" ] || { echo "請指定輸出資料夾" >&2; exit 2; }
LANGUAGE="$1"
case "$2" in /*) OUT="$2" ;; *) OUT="$CALLER/$2" ;; esac

Scripts/build.sh Debug >/dev/null
SAMPLES="$ROOT/build/test-samples"
[ -f "$SAMPLES/video.mp4" ] || Scripts/make-test-samples.sh "$SAMPLES" >/dev/null
APP="$ROOT/build/DerivedData/Build/Products/Debug/QXfc.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# 除錯版沒有「文件」資料夾的存取權限，檔案都放暫存資料夾，拍完再複製出來。
WORK="$(mktemp -d "${TMPDIR:-/tmp}/qxfc-snapshots.XXXXXX")"
cleanup() {
  rm -rf "$WORK"
  "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
}
trap cleanup EXIT
cp -R "$SAMPLES" "$WORK/samples"
mkdir -p "$WORK/shots" "$WORK/Game SFX" "$OUT"
PINK="$WORK/samples/pink_44k_24bit.wav"
PLUCK="$WORK/samples/pluck_96k_f32.wav"
SHORT="$WORK/samples/sfx_short_250ms.wav"
VIDEO="$WORK/samples/video.mp4"
cp "$PINK" "$PLUCK" "$SHORT" "$WORK/Game SFX/"
LONG="$WORK/samples/long.wav"
ffmpeg -hide_banner -loglevel error -y -f lavfi -i "anoisesrc=color=pink:d=3590:a=0.25:r=8000" -c:a pcm_u8 "$LONG"
# 最小寬度以程式裡的值為準。
MIN_WIDTH="$(sed -n 's/.*minLeftWidth: CGFloat = \([0-9]*\).*/\1/p' QXfc/App/Support.swift)"
MIN=(-window.leftWidth "$MIN_WIDTH")

# shot <檔名> <參數…>。每個參數都要帶值，落單的參數會被 AppKit 當成要開啟的文件。
shot() {
  local name="$1"; shift
  rm -rf "$WORK/isolated" "$WORK/log.txt"
  open -g -n -W --stderr "$WORK/log.txt" -a "$APP" --args --isolated "$WORK/isolated" \
    --snapshot "$WORK/shots/$name.png" -AppleLanguages "($LANGUAGE)" "$@"
  if [ ! -f "$WORK/shots/$name.png" ]; then
    echo "沒有拍到：$name" >&2; cat "$WORK/log.txt" >&2; exit 1
  fi
  cp "$WORK/shots/$name.png" "$OUT/$name.png"
  echo "$name.png  $(grep -E '^snapshot' "$WORK/log.txt" | tail -1)"
}

shot empty --menu "$WORK/shots/menu.txt"
cp "$WORK/shots/menu.txt" "$OUT/menu.txt"
shot compact --open "$PINK" --seek 0.35
shot compact-min "${MIN[@]}" --open "$PINK" --equal 1 --seek 0.35
shot edit-off-min "${MIN[@]}" --open "$PINK" --panels edit --gain none --trim 0.2,0.8
shot edit-typing-min "${MIN[@]}" --open "$PINK" --panels edit --gain none --trim 0.2,0.8 --type-start 0:02.5
# 接近一小時的檔案：三個時間都是最寬的 8 個字元，裁切那一列最擠。
shot edit-long-min "${MIN[@]}" --open "$LONG" --panels edit --gain none --trim 0.2,1
# 放大裁切條：一般檔案放大到選取範圍；接近一小時的檔案放大 20000 倍（約 0.18 秒），終點在畫面外。
shot edit-zoom-min "${MIN[@]}" --open "$PINK" --panels edit --gain none --trim 0.42,0.5 --seek 0.46 --zoom selection
shot edit-zoom-long-min "${MIN[@]}" --open "$LONG" --panels edit --gain none --trim 0.499995,0.8 --seek 0.5 --zoom 20000
shot edit-loudness-min "${MIN[@]}" --open "$PINK" --panels edit --gain loudness
shot edit-loudness-short-min "${MIN[@]}" --open "$SHORT" --panels edit --gain loudness
shot edit-peak-min "${MIN[@]}" --open "$PLUCK" --panels edit --gain peak --trim 0.1,0.6
shot edit-manual-min "${MIN[@]}" --open "$PINK" --panels edit --gain manual -edit.format mp3
# 載入檔案之後才打開編輯面板與側邊面板，這是標籤曾經被蓋住的操作順序。
shot edit-first-open --open "$PINK" --late-panels edit,side --gain loudness
shot side-history --open "$PINK" --open "$PLUCK" --open "$VIDEO" --panels edit,side --tab history --delay 7
shot side-workspace --open "$WORK/Game SFX/pluck_96k_f32.wav" --workspace "$WORK/Game SFX" \
  --panels edit,side --tab workspace --gain peak
shot side-workspace-none --panels side --tab workspace
shot side-history-none --panels side --tab history
shot video --open "$VIDEO"
shot video-info --open "$VIDEO" --badge-info 1
shot saved-min "${MIN[@]}" --open "$PLUCK" --workspace "$WORK/Game SFX" --trim 0.2,0.8 --export 1
shot settings --settings 1
OTHER=ja; [ "$LANGUAGE" = ja ] && OTHER=en
shot settings-changed --settings 1 --choose-language "$OTHER"

# 「立即重新啟動」：第一個 App 結束後，由它留下的背景程序開啟第二個，第二個再截一張圖。
SECOND="$WORK/shots/restarted.png"
shot restart-before --restart-to "$SECOND" >/dev/null
rm -f "$OUT/restart-before.png"
for _ in $(seq 1 60); do [ -f "$SECOND" ] && break; sleep 0.5; done
[ -f "$SECOND" ] || { echo "重新啟動後的 App 沒有出現" >&2; exit 1; }
sleep 1
echo "重新啟動：正常"
echo "已存到：$OUT"
