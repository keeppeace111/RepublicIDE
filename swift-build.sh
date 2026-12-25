#!/bin/bash
set -eu
cache="$(cd "$(dirname "$0")" && pwd)/.build/swift"
mkdir -p "$cache"
flags=(-swift-version 5 -target arm64-apple-macosx14.0 -module-cache-path "$cache/modules")
sdk="$(xcode-select -p)/usr/include/swift"
if [[ -f "$sdk/module.modulemap" && -f "$sdk/bridging.modulemap" ]] && grep -q 'module SwiftBridging ' "$sdk/module.modulemap" && grep -q 'module SwiftBridging ' "$sdk/bridging.modulemap"; then
  : > "$cache/empty.modulemap"
  printf '{"version":0,"roots":[{"type":"file","name":"%s/module.modulemap","external-contents":"%s/empty.modulemap"}]}\n' "$sdk" "$cache" > "$cache/overlay.$$.json"
  mv "$cache/overlay.$$.json" "$cache/overlay.json"
  flags+=(-vfsoverlay "$cache/overlay.json" -Xcc -ivfsoverlay -Xcc "$cache/overlay.json")
fi
exec xcrun swiftc "${flags[@]}" "$@"
