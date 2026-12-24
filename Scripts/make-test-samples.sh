#!/bin/bash
# 產生自我測試用的音訊樣本（需要 ffmpeg）。
# 用法：Scripts/make-test-samples.sh <輸出資料夾>
set -euo pipefail
OUT="${1:?用法：make-test-samples.sh <輸出資料夾>}"
command -v ffmpeg >/dev/null || { echo "找不到 ffmpeg，請先安裝：brew install ffmpeg" >&2; exit 1; }
mkdir -p "$OUT"
cd "$OUT"
ff() { ffmpeg -hide_banner -loglevel error -y "$@"; }

# 1 kHz 正弦波，−20 dBFS，立體聲（整體響度 −20 LUFS）
ff -f lavfi -i "aevalsrc='0.1*sin(2*PI*1000*t)|0.1*sin(2*PI*1000*t)':d=5:s=48000" -c:a pcm_s16le "tone_-20dBFS_stereo.wav"
# 粉紅噪音，8 秒，24-bit（約 −30.3 LUFS）
ff -f lavfi -i "anoisesrc=color=pink:d=8:a=0.25:r=44100" -af "tremolo=f=2:d=0.8,aformat=channel_layouts=stereo" -c:a pcm_s24le pink_44k_24bit.wav
# 0.25 秒的短音效（短到量不出標準的整體響度）
ff -f lavfi -i "aevalsrc='0.6*sin(2*PI*(400+3000*t)*t)*exp(-12*t)':d=0.25:s=44100" -c:a pcm_s16le sfx_short_250ms.wav
# 96 kHz、32-bit 浮點
ff -f lavfi -i "aevalsrc='0.5*sin(2*PI*220*t)*exp(-1.5*t)|0.5*sin(2*PI*330*t)*exp(-1.5*t)':d=3:s=96000" -c:a pcm_f32le pluck_96k_f32.wav
# 影片（只會播放音軌）與系統不支援的格式
ff -f lavfi -i "testsrc=d=8:s=320x240:r=24" -i pink_44k_24bit.wav -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest video.mp4
ff -i pink_44k_24bit.wav -c:a libopus pink_opus.webm
ff -i pink_44k_24bit.wav -c:a libmp3lame -b:a 192k pink.mp3
echo "樣本已產生：$OUT"
