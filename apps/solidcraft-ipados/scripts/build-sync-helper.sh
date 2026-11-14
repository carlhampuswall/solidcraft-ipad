#!/bin/sh
set -eu
# A standalone Apple-services adapter; the Rust application owns CAD and UI.
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
output=${1:?output executable path required}
mkdir -p "$(dirname -- "$output")"
arch=${2:-$(uname -m)}
case "$arch" in aarch64) arch=arm64 ;; esac
/usr/bin/xcrun swiftc -parse-as-library -O -swift-version 5 -target "$arch-apple-macosx11.0" -module-cache-path "$root/../../target/apple-sync-module-cache" \
  "$root/AppleSync/ProjectSyncCloudPairing.swift" \
  "$root/AppleSync/ProjectSyncIdentity.swift" \
  "$root/AppleSync/ProjectSyncStore.swift" \
  "$root/AppleSync/ProjectSyncNetwork.swift" \
  "$root/AppleSync/ProjectSyncCoordinator.swift" \
  "$root/AppleSync/MacSyncHelper.swift" \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$root/AppleSync/MacSyncHelper-Info.plist" \
  -o "$output"
