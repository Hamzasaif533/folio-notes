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
SHOT_WAIT=16 shot "30-layers-notebook" -FolioOpenTitle "Layers Demo"
SHOT_WAIT=16 shot "31-layers-panel" -FolioOpenTitle "Layers Demo" -FolioLayers
SHOT_WAIT=14 shot "32-reading-mode" -FolioOpenFirst -FolioReading
SHOT_WAIT=16 shot "20-annotated-pdf" -FolioOpenTitle "Annotated PDF"
SHOT_WAIT=16 shot "21-import-over-notebook" -FolioOpenFirst -FolioImportSheet
SHOT_WAIT=14 shot "22-more-menu" -FolioOpenFirst -FolioShowMore
ls -la shots
