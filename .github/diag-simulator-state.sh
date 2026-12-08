#!/usr/bin/env bash
# Temporary. Reproduces the Build Test App failures with full output.
set -uo pipefail

sudo xcode-select -s /Applications/Xcode_26.6.app
touch TestTools/Credentials.xcconfig
echo "uptime: $(uptime)"

devices() {
  echo "::group::$1 ($(date -u +%T))"
  xcrun simctl list devices | grep -E "^--|iPhone 17 Pro "
  bundle exec ruby -e '
    require "fastlane"
    sims = FastlaneCore::DeviceManager.simulators("")
    hits = sims.select { |s| s.os_version == "26.5" }
    puts "fastlane sees #{sims.count} simulators, #{hits.count} at 26.5"
    puts hits.select { |s| s.name == "iPhone 17 Pro" }.map { |s| "#{s.name} #{s.os_type} #{s.os_version} #{s.udid}" }
  '
  echo "::endgroup::"
}

devices "devices before any build"

echo "::group::A. raw xcodebuild, generic destination"
xcodebuild -scheme DemoApp -project StreamVideo.xcodeproj -configuration Test \
  -derivedDataPath derived_data -clonedSourcePackagesDirPath spm_cache \
  -destination 'generic/platform=iOS Simulator' -testPlan SwiftUIDemoApp \
  build-for-testing > generic.log 2>&1
echo "exit status: $?"
grep -nE "error:|warning: .*runtime|No simulator runtime|actool|\*\* " generic.log | cut -c1-600 | head -60
echo "::endgroup::"

devices "devices after generic build"

echo "::group::B. fastlane lane with device, verbose"
bundle exec fastlane build_test_app_and_frameworks device:"iPhone 17 Pro (26.5)" --verbose > lane.log 2>&1
echo "exit status: $?"
grep -nE "simulator|Simulator|simctl|destination|error|\*\* |finished" lane.log | cut -c1-500 | head -120
echo "--- raw xcodebuild errors"
grep -hnE "error:|No simulator runtime" "$HOME"/Library/Logs/scan/*.log 2>/dev/null | cut -c1-600 | head -40
echo "::endgroup::"

devices "devices after lane"
