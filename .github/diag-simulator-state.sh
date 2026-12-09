#!/usr/bin/env bash
# Temporary. Records how the runner remounts the iOS 26.5 runtime.
set -uo pipefail

snap() {
  echo "::group::$1 ($(date -u +%T), $(uptime | sed 's/.*up/up/'))"
  echo "--- runtime list -j"
  xcrun simctl runtime list -j
  echo "--- image directories"
  sudo ls -la /Library/Developer/CoreSimulator/Images /Library/Developer/CoreSimulator/Cryptex/Images \
    /Library/Developer/CoreSimulator/Cryptex/Images/bundle 2>&1 | head -80
  sudo du -sh /Library/Developer/CoreSimulator/Images /Library/Developer/CoreSimulator/Cryptex 2>&1
  echo "--- mounts"
  mount | grep -iE "CoreSimulator|simruntime|Cryptex" || true
  echo "--- images.plist"
  sudo plutil -p /Library/Developer/CoreSimulator/Images/images.plist 2>&1 | head -120
  echo "::endgroup::"
}

echo "boot: $(sysctl -n kern.boottime)"
cat /etc/stream-image-info* 2>/dev/null | head -20 || true
echo "::group::simdiskimaged log before first use"
sudo log show --last 15m --style compact --predicate 'process == "simdiskimaged"' 2>&1 | tail -60 | cut -c1-400
echo "::endgroup::"

# No simctl call yet: read the files only.
echo "::group::files before first simulator use"
sudo ls -la /Library/Developer/CoreSimulator/Images /Library/Developer/CoreSimulator/Cryptex/Images 2>&1 | head -60
mount | grep -iE "CoreSimulator|simruntime|Cryptex" || true
echo "::endgroup::"

snap "first simulator use"
for i in 1 2 3 4 5 6 7 8; do
  sleep 6
  echo "$(date -u +%T) $(xcrun simctl runtime list | grep 'iOS 26.5' | tr '\n' '|')"
done
snap "after remount"

echo "::group::simdiskimaged log after"
sudo log show --last 5m --style compact --predicate 'process == "simdiskimaged"' 2>&1 | grep -viE "debug" | tail -150 | cut -c1-500
echo "::endgroup::"
