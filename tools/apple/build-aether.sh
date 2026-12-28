#!/bin/bash
# tools/apple/build-aether.sh: AetherEngine and Origin's bridge to it (tools/apple/aether) for an Apple TV, into $IB/aether:
# OriginAether.framework, every framework it loads (the engine's FFmpeg, AetherLib*), and the engine's resource bundle.
# Run on a Mac with Xcode 26.3 or later, before packaging/tvos/pack.sh.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../paths.sh"
O="$IB/aether"; DD="$IB/aether-build"; rm -rf "$O"; mkdir -p "$O"
cd "$ROOT/tools/apple/aether"
xcodebuild build -scheme OriginAether -destination 'generic/platform=tvOS' -configuration Release \
  -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO -quiet
P="$DD/Build/Products/Release-appletvos"
take() { # a framework and what it links, until nothing is new
  local n="$1" s l
  [ -d "$O/$n.framework" ] && return 0
  s="$(find "$P" -type d -name "$n.framework" | head -1)"
  [ -n "$s" ] || { echo "STOPPED: $n.framework was not built"; ls -R "$P" | head -60; exit 1; }
  cp -RL "$s" "$O/"; chmod -R u+w "$O/$n.framework"
  rm -rf "$O/$n.framework/Headers" "$O/$n.framework/Modules" "$O/$n.framework/_CodeSignature"
  for l in $(otool -L "$O/$n.framework/$n" | awk '/@rpath\/.*\.framework/ {print $1}' | sed -E 's#.*/([^/]+)\.framework/.*#\1#' | sort -u); do
    [ "$l" = "$n" ] || take "$l"
  done
}
take OriginAether
find "$P" -maxdepth 1 -type d -name '*.bundle' -exec cp -RL {} "$O/" \;
ls -d "$O"/AetherEngine*.bundle >/dev/null
nm -gU "$O/OriginAether.framework/OriginAether" | grep -c ' _oa_' | grep -qx 13 || { echo "STOPPED: the bridge's functions are not exported"; nm -gU "$O/OriginAether.framework/OriginAether" | grep oa_; exit 1; }
cp "$(find "$DD/SourcePackages/checkouts/AetherEngine" -maxdepth 1 -name LICENSE)" "$O/AetherEngine-LICENSE.txt"
du -sh "$O"/*
