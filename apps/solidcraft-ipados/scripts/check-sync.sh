#!/bin/sh
# Focused native sync checks. Never launches a CAD app, device or simulator.
# --network additionally exercises real Bonjour discovery and TLS sockets.
set -eu
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
sync_dir="$script_dir/../AppleSync"
check_dir=$(mktemp -d "${TMPDIR:-/tmp}/solidcraft-sync-check.XXXXXX")
trap 'rm -rf "$check_dir"' EXIT HUP INT TERM
case "${1:-}" in
  ""|--network) ;;
  *) echo 'Usage: check-sync.sh [--network]' >&2; exit 2 ;;
esac
xcrun --sdk macosx swiftc -warnings-as-errors \
  -module-cache-path "$check_dir/module-cache" \
  "$sync_dir/ProjectSyncStore.swift" "$sync_dir/ProjectSyncStoreTests.swift" \
  -o "$check_dir/store-check"
"$check_dir/store-check"
xcrun --sdk macosx swiftc -warnings-as-errors \
  -module-cache-path "$check_dir/module-cache" \
  "$sync_dir/ProjectSyncIdentity.swift" "$sync_dir/ProjectSyncCloudPairing.swift" \
  "$sync_dir/ProjectSyncStore.swift" "$sync_dir/ProjectSyncNetwork.swift" \
  "$sync_dir/ProjectSyncCoordinator.swift" "$sync_dir/Tests/CoordinatorMain.swift" \
  -o "$check_dir/coordinator-check"
"$check_dir/coordinator-check"
xcrun --sdk macosx swiftc -warnings-as-errors \
  -module-cache-path "$check_dir/module-cache" \
  "$sync_dir/ProjectSyncIdentity.swift" "$sync_dir/ProjectSyncCloudPairing.swift" "$sync_dir/Tests/IdentityMain.swift" \
  -o "$check_dir/identity-check"
"$check_dir/identity-check"
xcrun --sdk macosx swiftc -warnings-as-errors -D PROJECT_SYNC_HELPER_TESTS \
  -module-cache-path "$check_dir/module-cache" \
  "$sync_dir/ProjectSyncIdentity.swift" "$sync_dir/ProjectSyncCloudPairing.swift" "$sync_dir/ProjectSyncStore.swift" \
  "$sync_dir/ProjectSyncNetwork.swift" "$sync_dir/ProjectSyncCoordinator.swift" \
  "$sync_dir/MacSyncHelper.swift" "$sync_dir/MacSyncHelperTests.swift" \
  -o "$check_dir/helper-check"
"$check_dir/helper-check"
if [ "${1:-}" = --network ]; then
  xcrun --sdk macosx swiftc -warnings-as-errors \
    -module-cache-path "$check_dir/module-cache" \
    "$sync_dir/ProjectSyncNetwork.swift" "$sync_dir/Tests/NetworkMain.swift" \
    -o "$check_dir/network-check"
  "$check_dir/network-check"
fi
