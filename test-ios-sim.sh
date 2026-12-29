#!/bin/bash
# Runs an integration test on an iOS 18 simulator (Apple Silicon).
#
# ML Kit has no arm64 simulator build, so the app only runs on the simulator
# as x86_64 under Rosetta. `flutter drive` cannot ask Xcode for that, so this
# builds the x86_64 app itself, with the test as its entry point, and hands
# it to `flutter drive`.
#
#   ./test-ios-sim.sh                                   # offline smoke test
#   ./test-ios-sim.sh integration_test/sign_in_test.dart \
#       --dart-define=API_HOST=... --dart-define=MAILPIT=...
#
# SIM_ID picks the simulator (default: the first iOS 18 iPhone).
# Screenshots land in build/e2e (or SCREENSHOT_DIR).
set -euo pipefail
cd "$(dirname "$0")"

TARGET="${1:-integration_test/app_smoke_test.dart}"
shift || true
DEFINES=("$@")

SIM_ID="${SIM_ID:-$(xcrun simctl list devices available \
  | awk '/^-- iOS 18/{f=1;next} /^--/{f=0} f && /iPhone/' \
  | head -1 | grep -oE '[0-9A-F-]{36}')}"
[[ -n "$SIM_ID" ]] || { echo "No iOS 18 iPhone simulator found; set SIM_ID." >&2; exit 1; }
xcrun simctl boot "$SIM_ID" 2>/dev/null || true

DD=build/ios_sim_dd
APP="$DD/Build/Products/Debug-iphonesimulator/Runner.app"

echo "▶ Building x86_64 simulator app for $TARGET"
flutter build ios --simulator --debug --config-only -t "$TARGET" ${DEFINES[@]+"${DEFINES[@]}"} >/dev/null
(cd ios && xcodebuild -workspace Runner.xcworkspace -scheme Runner \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  ARCHS=x86_64 ONLY_ACTIVE_ARCH=NO -derivedDataPath "../$DD" build -quiet)

echo "▶ Running $TARGET on $SIM_ID"
xcrun simctl terminate "$SIM_ID" com.techinorm.metafter 2>/dev/null || true
flutter drive -d "$SIM_ID" \
  --driver test_driver/integration_test.dart --target "$TARGET" \
  --use-application-binary "$APP" ${DEFINES[@]+"${DEFINES[@]}"}
