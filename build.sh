#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

arch="$(uname -m)"
output="$PWD/dist"
stage="$(mktemp -d "${TMPDIR:-/tmp}/blip-build.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/blip.app"
zip="blip-macOS-$arch.zip"
mkdir -p "$app/Contents/MacOS" "$output"
cp Info.plist "$app/Contents/Info.plist"
resources="$app/Contents/Resources"
mkdir -p "$resources"
xcrun actool blip.icon --compile "$resources" --platform macosx --minimum-deployment-target 13.0 \
    --app-icon blip --output-partial-info-plist "$stage/icon.plist"
/usr/libexec/PlistBuddy -c "Merge $stage/icon.plist" "$app/Contents/Info.plist"
sources=(AppIndex.swift Launcher.swift main.swift)
flags=(-target "$arch-apple-macos13.0" -O -whole-module-optimization -warnings-as-errors)

xcrun swiftc "${flags[@]}" "${sources[@]}" -o "$app/Contents/MacOS/blip"
xcrun strip -x "$app/Contents/MacOS/blip"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ditto -c -k --keepParent "$app" "$stage/$zip"

if [[ ${1:-} == --verify ]]; then
    ditto -x -k "$stage/$zip" "$stage/extracted"
    codesign --verify --strict "$stage/extracted/blip.app"
    test -s "$stage/extracted/blip.app/Contents/Resources/blip.icns"
    test -s "$stage/extracted/blip.app/Contents/Resources/Assets.car"
    xcrun swiftc "${flags[@]}" -D BLIP_SMOKE "${sources[@]}" Smoke.swift -o "$stage/smoke"
    "$stage/smoke" "$stage" "$output"
fi

mv -f "$stage/$zip" "$output/$zip"
ditto "$app" "$output/blip.app"
file "$output/blip.app/Contents/MacOS/blip"
wc -c "$output/$zip"
