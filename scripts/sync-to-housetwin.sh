#!/bin/bash
# Room Scan 스캔 기능을 하우스트윈 iOS 앱(apps/ios/HouseTwin/RoomScan/)에 복사한다.
# Room Scan이 원본이다. 하우스트윈 쪽 복사본은 고치지 말고, Room Scan에서 고친 뒤 이 스크립트로 다시 복사한다.
#
# 복사하는 것: RoomScanCore 소스, Capture/(스캔·저장·하우스트윈 파일 만들기), 스캔 화면, 기기 지원 확인
# 복사하지 않는 것: Room Scan 첫 화면·결과 화면, 물체 인식 모델(Models/*.mlmodel, 사용 허가 확인 전)
#   모델이 없으면 물체 인식만 꺼지고 스캔은 그대로 된다(ObjectReader.load가 false).
#
# 쓰기: scripts/sync-to-housetwin.sh [하우스트윈 저장소 경로]
set -euo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd)"
HT="${1:-$HOME/Desktop/하우스트윈 모바일 앱/HouseTwin-mobile}"
DEST="$HT/apps/ios/HouseTwin/RoomScan"

if [ ! -d "$HT/apps/ios/HouseTwin.xcodeproj" ]; then
    echo "하우스트윈 iOS 프로젝트를 찾지 못했습니다: $HT/apps/ios" >&2
    exit 1
fi

mkdir -p "$DEST/Core" "$DEST/Capture" "$DEST/Views"
rsync -a --delete --include='*.swift' --exclude='*' "$SRC/Packages/RoomScanCore/Sources/RoomScanCore/" "$DEST/Core/"
rsync -a --delete --include='*.swift' --exclude='*' "$SRC/Capture/" "$DEST/Capture/"
rsync -a --delete "$SRC/Views/ScanView.swift" "$SRC/App/DeviceSupport.swift" "$DEST/Views/"

COMMIT="$(git -C "$SRC" rev-parse --short HEAD)"
DIRTY=""
if [ -n "$(git -C "$SRC" status --porcelain -- Packages/RoomScanCore/Sources Capture Views/ScanView.swift App/DeviceSupport.swift)" ]; then
    DIRTY=" (커밋 안 된 변경 포함)"
fi

cat > "$DEST/README.md" <<EOF
# Room Scan 스캔 기능 (복사본)

이 폴더는 Room Scan 저장소에서 \`scripts/sync-to-housetwin.sh\`로 복사한 것이다. **여기서 고치지 않는다.**
고칠 일이 있으면 Room Scan에서 고치고 스크립트로 다시 복사한다.

- 복사한 Room Scan 커밋: \`$COMMIT\`$DIRTY
- \`Core/\`: RoomScanCore (점 모으기·분석·저장, 카메라 없는 순수 계산)
- \`Capture/\`: RoomPlan + LiDAR 동시 수집, 하우스트윈 파일 만들기(\`HouseTwinExport.make(scanID:store:)\`)
- \`Views/ScanView.swift\`: 스캔 화면. 끝나면 \`onFinished(스캔 번호)\`, 취소하면 \`onCancel()\`
- \`Views/DeviceSupport.swift\`: LiDAR 기기 확인, 카메라 권한

물체 인식 모델(YOLOv3)은 사용 허가 확인 전이라 넣지 않았다. 모델이 없으면 물체 인식만 꺼진다.
스캔 원본은 앱 Documents/Scans에 기기 안에만 남고, 서버에는 하우스트윈용 RoomPlan.usdz만 올린다.
EOF

echo "복사함: $DEST (Room Scan $COMMIT$DIRTY)"
find "$DEST" -name '*.swift' | wc -l | xargs echo "Swift 파일 수:"
