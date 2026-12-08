#!/usr/bin/env bash
# Temporary. Prints what fastlane's simulator lookup reads.
set -uo pipefail

dump() {
  echo "::group::$1 ($(date -u +%T))"
  echo "--- xcode-select: $(xcode-select -p)"
  xcodebuild -version
  echo "--- simulator SDKs"
  xcodebuild -showsdks -json | python3 -c 'import json,sys; [print(s["canonicalName"], s.get("sdkVersion"), s.get("productBuildVersion")) for s in json.load(sys.stdin) if "simulator" in s["platform"]]'
  echo "--- simctl runtime match list -j"
  xcrun simctl runtime match list -j
  echo "--- simctl runtime list"
  xcrun simctl runtime list
  echo "--- simctl list runtimes"
  xcrun simctl list runtimes
  echo "--- simctl list devices (headers and iPhone 17 Pro)"
  xcrun simctl list devices | grep -E "^--|^==|iPhone 17 Pro "
  echo "--- device count: $(xcrun simctl list devices | grep -cE '\([0-9A-F-]{36}\)')"
  echo "::endgroup::"
}

echo "uptime: $(uptime)"
ls -l /Applications | grep -i xcode
env | grep -iE "DEVELOPER_DIR|XCODE|SIMCTL|^HOME=|^USER=" || true
pgrep -fl "CoreSimulator|simdiskimaged|yeetd" || true

dump "default Xcode"
sudo xcode-select -s /Applications/Xcode_26.6.app
dump "Xcode 26.6, immediately"
for i in 1 2 3 4 5 6; do
  sleep 30
  dump "Xcode 26.6, +$((i * 30))s"
done
pgrep -fl "CoreSimulator|simdiskimaged|yeetd" || true
