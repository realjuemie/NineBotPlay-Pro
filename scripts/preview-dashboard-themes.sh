#!/bin/bash
# Render theme thumbnails with the app's drawing code, without a physical vehicle.
set -euo pipefail
cd "$(dirname "$0")/.."
udid="$(xcrun simctl list devices available -j | python3 -c 'import json, sys; d=json.load(sys.stdin)["devices"]; print(next((p["udid"] for key in sorted(d, reverse=True) if "iOS" in key for p in d[key] if p["name"].startswith("iPhone") and p.get("isAvailable", True)), ""))')"
[[ -n "$udid" ]] || { echo "No iPhone simulator runtime with an available device." >&2; exit 1; }
xcodegen generate
xcodebuild -project NineRide.xcodeproj -scheme NineRide -configuration Debug -sdk iphonesimulator \
  -destination "platform=iOS Simulator,id=$udid" -derivedDataPath build-preview CODE_SIGNING_ALLOWED=NO build
xcrun simctl bootstatus "$udid" -b
xcrun simctl uninstall "$udid" local.nineride.app || true
xcrun simctl install "$udid" build-preview/Build/Products/Debug-iphonesimulator/NineRide.app
xcrun simctl launch "$udid" local.nineride.app --export-themes
container="$(xcrun simctl get_app_container "$udid" local.nineride.app data)"
mkdir -p dist/dashboard-previews
previews="$container/Documents/ThemePreviews"
for _ in {1..35}; do
  if [[ -s "$previews/roadSign.png" && -s "$previews/nightRail.png" && -s "$previews/splitFlapBoard.png" ]]; then break; fi
  sleep 1
done
for theme in roadSign nightRail splitFlapBoard; do
  cp "$previews/$theme.png" "dist/dashboard-previews/$theme.png"
done
