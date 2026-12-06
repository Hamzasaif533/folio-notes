#!/bin/bash
# Boots an iPad simulator, runs Folio in demo mode and saves screenshots of the
# fountain pen test page, the pen picker, the PDF test notebook and Settings to ./shots.
set -u
APP="build-sim/Build/Products/Release-iphonesimulator/Folio.app"
BUNDLE="com.personal.folio"
mkdir -p shots

DEVICE=$(xcrun simctl list devices available | grep -E "iPad Pro 13-inch" | tail -1 | grep -oE "[0-9A-F-]{36}")
if [ -z "$DEVICE" ]; then
  DEVICE=$(xcrun simctl list devices available | grep -E "iPad" | tail -1 | grep -oE "[0-9A-F-]{36}")
fi
echo "Using simulator $DEVICE"
xcrun simctl boot "$DEVICE"
xcrun simctl bootstatus "$DEVICE" -b
xcrun simctl status_bar "$DEVICE" override --time "9:41" --batteryState charged --batteryLevel 100 || true
xcrun simctl install "$DEVICE" "$APP"
xcrun simctl ui "$DEVICE" appearance light

shot() {
  local name=$1; shift
  xcrun simctl terminate "$DEVICE" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$DEVICE" "$BUNDLE" -FolioDemo "$@"
  sleep ${SHOT_WAIT:-8}
  xcrun simctl io "$DEVICE" screenshot "shots/$name.png"
  echo "saved $name"
}

shot "01-library"
SHOT_WAIT=10 shot "02-review-list" -FolioReviewList
SHOT_WAIT=10 shot "03-review-panel" -FolioOpenFirst -FolioReview
SHOT_WAIT=10 shot "04-review-start" -FolioOpenTitle "Sketchbook" -FolioReview
for t in "T Engineering" "T Blueprint" "T Drawing Sheet" "T Isometric" "T Weekly" "T Term" "T Todo" "T Music" "T Cornell" "T Dark Weekly"; do
  n=$(echo "$t" | tr ' ' '-' | tr 'A-Z' 'a-z')
  SHOT_WAIT=9 shot "05-$n" -FolioOpenTitle "$t"
done
SHOT_WAIT=10 shot "06-snap-pages" -FolioOpenFirst -FolioSnap
SHOT_WAIT=10 shot "07-import-sheet" -FolioImportSheet
SHOT_WAIT=8 shot "08-lasso-menu" -FolioOpenFirst -FolioLassoMenu
SHOT_WAIT=8 shot "09-screenshot-mode" -FolioOpenFirst -FolioShotMode
SHOT_WAIT=10 shot "10-screenshot-panel" -FolioOpenFirst -FolioShot
SHOT_WAIT=10 shot "11-screenshot-pdf" -FolioPDFTest -FolioShot
SHOT_WAIT=8 shot "12-more-menu" -FolioOpenFirst -FolioShowMore
shot "13-settings" -FolioSettings
shot "14-paper-sheet" -FolioFeatures -FolioPaper
SHOT_WAIT=25 shot "15-browser" -FolioOpenFirst -FolioBrowser
shot "16-pdf-test" -FolioPDFTest
xcrun simctl ui "$DEVICE" appearance dark
SHOT_WAIT=10 shot "17-review-list-dark" -FolioReviewList
SHOT_WAIT=10 shot "18-review-panel-dark" -FolioOpenFirst -FolioReview
ls -la shots
