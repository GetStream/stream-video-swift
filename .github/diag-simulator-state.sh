#!/usr/bin/env bash
# Temporary. Reproduces the Build Test App failures with full output.
set -uo pipefail
mode="$1"

state() {
  echo "::group::state: $1 ($(date -u +%T), $(uptime | sed 's/.*up/up/'))"
  xcrun simctl list devices | grep -vE "^    (iPad|Apple|iPhone (1[0-6]|SE|Air))" | head -60
  xcrun simctl list runtimes
  xcrun simctl runtime list
  pgrep -fl "CoreSimulator|simdiskimaged" || true
  echo "::endgroup::"
}

lane() {
  echo "::group::fastlane lane with device, verbose"
  bundle exec fastlane build_test_app_and_frameworks device:"$IOS_SIMULATOR_DEVICE" --verbose > lane.log 2>&1
  echo "exit status: $?"
  grep -nE "simulator|Simulator|simctl|-destination|rror|\*\* |finished" lane.log | cut -c1-400 | head -80
  grep -hnE "error:|No simulator runtime" "$HOME"/Library/Logs/scan/*.log 2>/dev/null | cut -c1-600 | head -40
  echo "::endgroup::"
}

case "$mode" in
  lane-cold)
    lane
    ;;
  lane-settled*)
    # First CoreSimulator use makes the runner remount the iOS 26.5 runtime.
    start=$(date +%s)
    xcrun simctl list devices > /dev/null
    for _ in $(seq 1 60); do
      xcrun simctl runtime list | grep -q "Cryptex Mount Preferred" && break
      sleep 2
    done
    echo "settled after $(( $(date +%s) - start ))s"
    xcrun simctl runtime list | grep "iOS 26.5"
    lane
    ;;
  generic-cold)
    # Same command order as scan: resolve, build settings, build.
    touch TestTools/Credentials.xcconfig
    args=(-scheme DemoApp -project StreamVideo.xcodeproj -configuration Test
      -derivedDataPath derived_data -clonedSourcePackagesDirPath spm_cache
      -destination "generic/platform=iOS Simulator")
    echo "::group::raw xcodebuild, generic destination"
    xcodebuild -resolvePackageDependencies "${args[@]}" > resolve.log 2>&1
    echo "resolve exit status: $?"
    xcodebuild -showBuildSettings "${args[@]}" > settings.log 2>&1
    echo "settings exit status: $?"
    xcodebuild "${args[@]}" -resultBundlePath ./DemoApp.xcresult \
      -testPlan SwiftUIDemoApp build-for-testing > generic.log 2>&1
    echo "build exit status: $?"
    grep -nE "error:|No simulator runtime|\*\* " generic.log | cut -c1-900 | head -40
    echo "::endgroup::"
    ;;
esac

state "after"
