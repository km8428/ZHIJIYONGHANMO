#!/bin/sh
# 出一支 6 秒的 16:9 4K 60fps 宣传片。
# 用法：make.sh <标题> [输出.mp4] [副标题]
#   make.sh "1.3 版本更新"
# 场景帧放在 .build/frames，只在 scene.swift 或图标图层变了的时候重渲（约 10 分钟）；只换标题约 25 秒。
# 依赖：swiftc、python3、rsvg-convert、ffmpeg（带 libx265）、node + Playwright + Microsoft Edge、SF Pro 字体。
set -e
[ -n "$1" ] || { sed -n '2,6p' "$0"; exit 1; }
TITLE=$1
SUBTITLE=${3:-翰墨 - 案头笔墨，纸上书法}
case "${2:-}" in
  "") OUT="" ;;
  /*) OUT=$2 ;;
  *) OUT=$PWD/$2 ;;
esac
cd "$(dirname "$0")"
B=.build
OUT=${OUT:-$PWD/$B/promo.mp4}
LAST=312        # 之后画面静止
mkdir -p "$B/frames"

if [ ! -x "$B/venv/bin/python" ]; then
  python3 -m venv "$B/venv"
  "$B/venv/bin/pip" -q install numpy pillow scipy
fi

python3 ../icon/layers.py "$B" round >/dev/null
KEY=$(cat scene.swift "$B/paper.svg" "$B/inkmask.svg" | shasum | cut -d' ' -f1)
if [ "$(cat "$B/frames.key" 2>/dev/null)" != "$KEY" ] || [ ! -f "$B/frames/$LAST.rgb" ]; then
  echo "渲染场景…"
  rm -f "$B"/frames/*.rgb "$B/frames.key"
  rsvg-convert -w 2048 "$B/paper.svg" -o "$B/paper.png"
  rsvg-convert -w 2048 "$B/inkmask.svg" -o "$B/inkmask.png"
  swiftc -O scene.swift -o "$B/scene"
  "$B/scene" "$B/paper.png" "$B/inkmask.png" "$B/frames" 867 16 $(seq 0 $LAST)
  echo "$KEY" > "$B/frames.key"
fi

node title.mjs "$TITLE" "$SUBTITLE" "$B/title.png"
echo "合成…"
VECLIB_MAXIMUM_THREADS=1 "$B/venv/bin/python" compose.py video "$B/frames" "$B/title.png" "$OUT"
echo "$OUT"
