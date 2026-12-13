#!/bin/sh
# 기기 안 물체 탐지 모델(Apple Core ML YOLOv3 Int8, COCO 80종)을 Models/에 받는다.
# 앱 빌드에 필요하다. 받은 파일은 sha256으로 확인하고, 다르면 지운다.
set -eu
cd "$(dirname "$0")/.."
URL="https://ml-assets.apple.com/coreml/models/Image/ObjectDetection/YOLOv3/YOLOv3Int8LUT.mlmodel"
OUT="Models/YOLOv3Int8LUT.mlmodel"
SHA="0e32f297ad9cfc0ea8e67276867956488c7ee10dc87c057da4debc939e20b76d"
mkdir -p Models
if [ -f "$OUT" ] && [ "$(shasum -a 256 "$OUT" | cut -d' ' -f1)" = "$SHA" ]; then
  echo "이미 있음: $OUT"; exit 0
fi
curl -fL --retry 2 -o "$OUT.part" "$URL"
GOT="$(shasum -a 256 "$OUT.part" | cut -d' ' -f1)"
if [ "$GOT" != "$SHA" ]; then
  rm -f "$OUT.part"; echo "sha256 불일치: $GOT" >&2; exit 1
fi
mv "$OUT.part" "$OUT"
echo "받음: $OUT"
