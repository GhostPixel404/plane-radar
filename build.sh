#!/bin/bash
# Checks the model, then builds "Plane Radar.app" in the folder above.
set -euo pipefail
cd "$(dirname "$0")"
target="$(uname -m)-apple-macosx15.0"
app="../Plane Radar.app/Contents"
check="$(mktemp -d)/check"
mkdir -p "$app/MacOS" "$app/Resources"

swiftc -target "$target" -parse-as-library Model.swift ModelCheck.swift -o "$check" && "$check" &
checking=$!
swiftc -O -target "$target" -parse-as-library Model.swift Stage.swift App.swift -o "$app/MacOS/PlaneRadar"
wait $checking

cp Info.plist "$app/"
[ ! -f AppIcon.icns ] || cp AppIcon.icns "$app/Resources/"
xattr -cr "../Plane Radar.app"  # codesign refuses Finder metadata
codesign --force --sign - "../Plane Radar.app"
