#!/bin/bash
# Records Docs/demo.gif on a throwaway simulator, using only the app's invented demo data.
# Needs ffmpeg and xcodegen.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d)
# An iPhone without Apple Intelligence, which would put a banner over the recording.
SIM=$(xcrun simctl create "Money Demo" "iPhone 15")
trap 'xcrun simctl shutdown "$SIM" 2>/dev/null || true; xcrun simctl delete "$SIM"; rm -rf "$WORK"' EXIT
xcodegen generate >/dev/null
xcrun simctl boot "$SIM"
xcrun simctl bootstatus "$SIM" >/dev/null
xcrun simctl status_bar "$SIM" override --time "9:41" --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4
DEST="platform=iOS Simulator,id=$SIM"
xcodebuild build-for-testing -project Money.xcodeproj -scheme DemoTour -destination "$DEST" -derivedDataPath DerivedData -quiet
xcrun simctl io "$SIM" recordVideo --codec h264 --force "$WORK/tour.mov" 2> "$WORK/rec.log" & REC=$!
until grep -q "Recording started" "$WORK/rec.log"; do sleep 0.2; done
T0=$(python3 -c "import time; print(time.time())")
STATUS=0
xcodebuild test-without-building -project Money.xcodeproj -scheme DemoTour -destination "$DEST" -derivedDataPath DerivedData > "$WORK/test.log" 2>&1 || STATUS=$?
kill -INT $REC; wait $REC || true
if [ $STATUS -ne 0 ]; then grep -E "error|failed" "$WORK/test.log" | head -20; exit $STATUS; fi
# The test prints when the tour begins and ends; everything outside is cut. Plays at 1.6x.
read -r START LENGTH < <(python3 - "$T0" "$WORK/test.log" <<'EOF2'
import re, sys
log = open(sys.argv[2]).read()
begin, end = (float(re.search(w + r" ([\d.]+)", log).group(1)) for w in ("TOUR_START", "TOUR_END"))
print(begin - float(sys.argv[1]), end - begin)
EOF2
)
ffmpeg -v error -y -ss "$START" -t "$LENGTH" -i "$WORK/tour.mov" -vf "setpts=PTS/1.6,fps=12,scale=320:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=128[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" Docs/demo.gif
ls -lh Docs/demo.gif
