#!/bin/bash
# 從原始碼建置 LAME（MP3 編碼器），產出給 QXfc 連結並隨 App 附上的動態函式庫。
# 同時支援 arm64 與 x86_64、macOS 15 以上；只含編碼功能，不含解碼與命令列工具。
# 原始碼透過 Homebrew 下載（只下載，不安裝），建置前會核對 sha256。
# 用法：Scripts/build-lame.sh            已經建好同一版就直接結束
#       Scripts/build-lame.sh --force    重新建置
# 成品在 build/vendor/lame/（lib、include、COPYING、VERSION）。
set -euo pipefail
cd "$(dirname "$0")/.."

LAME_VERSION="4.1"
LAME_SHA256="9e429838b6f7d222c1c8b13aba22adf51a3dbb5e85ef835a1a9dc3d17967bb11"
MIN_MACOS="15.0"
ARCHS=(arm64 x86_64)

VENDOR="$PWD/build/vendor"
OUT="$VENDOR/lame"
WORK="$VENDOR/lame-work"          # 解開的原始碼與各架構的中間檔
LOG="$VENDOR/lame-build.log"
DYLIB="libmp3lame.dylib"
VERSION_TEXT="LAME $LAME_VERSION
sha256 $LAME_SHA256"

FORCE=0
case "${1:-}" in
  "") ;;
  --force) FORCE=1 ;;
  *) echo "用法：Scripts/build-lame.sh [--force]" >&2; exit 2 ;;
esac

if [ "$FORCE" = 0 ] && [ -f "$OUT/lib/$DYLIB" ] && [ -f "$OUT/include/lame/lame.h" ] && [ -f "$OUT/COPYING" ] \
   && [ "$(cat "$OUT/VERSION" 2>/dev/null)" = "$VERSION_TEXT" ]; then
  echo "LAME $LAME_VERSION 已經建好：build/vendor/lame"
  exit 0
fi

# 取得原始碼。快取裡已有正確的檔案就不重新下載。
command -v brew >/dev/null || { echo "找不到 Homebrew（用來下載 LAME 原始碼）：https://brew.sh" >&2; exit 1; }
export HOMEBREW_NO_AUTO_UPDATE=1
sha_of() { shasum -a 256 "$1" | cut -d' ' -f1; }
TARBALL="$(brew --cache --build-from-source lame)"
if [ ! -f "$TARBALL" ] || [ "$(sha_of "$TARBALL")" != "$LAME_SHA256" ]; then
  brew fetch --build-from-source lame
fi
[ -f "$TARBALL" ] || { echo "Homebrew 沒有取得 LAME 原始碼：$TARBALL" >&2; exit 1; }
ACTUAL="$(sha_of "$TARBALL")"
if [ "$ACTUAL" != "$LAME_SHA256" ]; then
  echo "LAME 原始碼的 sha256 不符，停止建置（Homebrew 可能已換成別的版本）。" >&2
  echo "  檔案：$TARBALL" >&2
  echo "  預期：$LAME_SHA256" >&2
  echo "  實際：$ACTUAL" >&2
  exit 1
fi

rm -rf "$WORK"
mkdir -p "$WORK/src"
tar -xzf "$TARBALL" -C "$WORK/src" --strip-components 1

SDK="$(xcrun --sdk macosx --show-sdk-path)"
CLANG="$(xcrun --sdk macosx --find clang)"
JOBS="$(sysctl -n hw.ncpu)"
BUILD_TRIPLE="$(uname -m | sed 's/arm64/aarch64/')-apple-darwin"
: > "$LOG"

# 用乾淨的環境變數執行，PATH 只留系統工具，避免抓到 Homebrew 的函式庫或 nasm。
clean_env() { env -i HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" LC_ALL=C PATH=/usr/bin:/bin:/usr/sbin:/sbin "$@"; }

build_arch() {
  local arch="$1" dir="$WORK/$1" target="-arch $1 -mmacosx-version-min=$MIN_MACOS -isysroot $SDK"
  mkdir -p "$dir"
  cd "$dir"
  # ac_cv_prog_cc_c23=no：LAME 用到未宣告的舊 ID3 函式，以 C23 編譯會失敗（做法與 Homebrew 相同）。
  clean_env ac_cv_prog_cc_c23=no "$WORK/src/configure" \
    --build="$BUILD_TRIPLE" --host="${arch/arm64/aarch64}-apple-darwin" \
    --prefix="$dir/install" \
    --enable-shared --disable-static \
    --disable-decoder --disable-frontend \
    --disable-dependency-tracking \
    CC="$CLANG $target" CPP="$CLANG $target -E" \
    CFLAGS="-O2 -Wno-implicit-function-declaration"
  clean_env make -j"$JOBS"
  clean_env make install
}

for arch in "${ARCHS[@]}"; do
  echo "建置 LAME $LAME_VERSION（$arch）…"
  # 在獨立的 bash 裡執行，任何一步失敗都會中止。
  if ! ( export -f build_arch clean_env
         export WORK SDK CLANG JOBS BUILD_TRIPLE MIN_MACOS
         bash -euo pipefail -c 'build_arch "$1"' _ "$arch" ) >> "$LOG" 2>&1; then
    echo "LAME（$arch）建置失敗，記錄在 $LOG" >&2
    tail -20 "$LOG" >&2
    exit 1
  fi
done

# 先在暫存位置組好，全部檢查通過才換上，避免留下做到一半的成品。
STAGE="$WORK/stage"
mkdir -p "$STAGE/lib" "$STAGE/include/lame"
SLICES=()
for arch in "${ARCHS[@]}"; do SLICES+=("$WORK/$arch/install/lib/$DYLIB"); done
lipo -create "${SLICES[@]}" -output "$STAGE/lib/$DYLIB"
# 去掉除錯與區域符號、改成 App 內可用的路徑；改過內容後要重新做本機簽章。
strip -x "$STAGE/lib/$DYLIB" 2>> "$LOG"
install_name_tool -id "@rpath/$DYLIB" "$STAGE/lib/$DYLIB" 2>> "$LOG"
codesign --force --sign - --identifier libmp3lame "$STAGE/lib/$DYLIB" 2>> "$LOG"
cp "$WORK/arm64/install/include/lame/lame.h" "$STAGE/include/lame/lame.h"
cp "$WORK/src/COPYING" "$STAGE/COPYING"
printf '%s\n' "$VERSION_TEXT" > "$STAGE/VERSION"

fail() { echo "LAME 成品檢查沒通過：$1" >&2; exit 1; }
for arch in "${ARCHS[@]}"; do
  lipo "$STAGE/lib/$DYLIB" -verify_arch "$arch" || fail "缺少 $arch"
  [ "$(vtool -arch "$arch" -show-build "$STAGE/lib/$DYLIB" | awk '$1 == "minos" { print $2 }')" = "$MIN_MACOS" ] \
    || fail "$arch 的最低系統版本不是 $MIN_MACOS"
  # 除了自己的名稱，只能依賴系統函式庫。
  DEPS="$(otool -arch "$arch" -L "$STAGE/lib/$DYLIB" | awk '/compatibility version/ { print $1 }')"
  OTHERS="$(grep -v -E "^(@rpath/$DYLIB|/usr/lib/.*|/System/Library/.*)$" <<< "$DEPS" || true)"
  [ -z "$OTHERS" ] || fail "$arch 依賴了非系統函式庫：$OTHERS"
done

rm -rf "$OUT"
mv "$STAGE" "$OUT"
rm -rf "$WORK"
echo "已建置：build/vendor/lame（LAME $LAME_VERSION，${ARCHS[*]}，macOS $MIN_MACOS 以上）"
