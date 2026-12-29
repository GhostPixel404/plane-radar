#!/bin/bash
# Checks the model, then builds "Plane Radar.app" in the folder above.
set -euo pipefail
cd "$(dirname "$0")"
target="$(uname -m)-apple-macosx15.0"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
app="$work/Plane Radar.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

swiftc -target "$target" -parse-as-library Model.swift ModelCheck.swift -o "$work/check" && "$work/check" &
checking=$!
swiftc -O -target "$target" -parse-as-library Model.swift Stage.swift App.swift -o "$app/Contents/MacOS/PlaneRadar"
wait $checking

cp Info.plist "$app/Contents/"
cp AppIcon.icns "$app/Contents/Resources/"
# Signed here, not in place: Finder tags apps in folders it shows, and codesign refuses those.
xattr -cr "$app"
codesign --force --sign - "$app"
rm -rf "../Plane Radar.app"
mv "$app" ..
