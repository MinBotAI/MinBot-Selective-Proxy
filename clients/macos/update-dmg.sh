#!/bin/bash
# Preserve the universal Feishu distribution's bundled runtime, licenses and Finder layout.
set -euo pipefail
base="${1:?Path to the verified Feishu 1.3.1 DMG}"
output="${2:?Path for the new DMG}"
[[ "$base" == /* ]] || base="$PWD/$base"
[[ "$output" == /* ]] || output="$PWD/$output"
[[ ! -e "$output" ]]
cd "$(dirname "$0")"
[[ "$(shasum -a 256 "$base" | awk '{print $1}')" == 8cd1a24596edda52a95089fe9fb48e0262601ab75b73b57c8eed7db80f45fb07 ]]
tmp="$(mktemp -d)"
mount="$tmp/mount"
mkdir "$mount"
cleanup() {
  if [[ -d "$mount/Selective Proxy.app" ]]; then hdiutil detach "$mount" || return 1; fi
  rm -f "$tmp"/{disk.dmg,panel-arm64,panel-x86_64}
  rmdir "$mount" "$tmp"
}
trap cleanup EXIT
for arch in arm64 x86_64; do
  swiftc -target "$arch-apple-macos13.0" -O -parse-as-library Panel.swift snapshot.swift -o "$tmp/panel-$arch"
done
hdiutil convert "$base" -format UDRW -o "$tmp/disk.dmg"
hdiutil attach -nobrowse -mountpoint "$mount" "$tmp/disk.dmg"
app="$mount/Selective Proxy.app"
contents="$app/Contents"
bin="$contents/MacOS"
res="$contents/Resources"
lipo -create "$tmp"/panel-* -output "$bin/SelectiveProxy"
xcrun --sdk macosx clang -Wall -Wextra -Werror -Os -arch arm64 -arch x86_64 -mmacosx-version-min=13.0 ProxySwitch.c -o "$bin/ProxySwitch"
codesign --force --sign - "$bin/ProxySwitch"
install -m 755 ../../install-macos.sh "$res/minbot-proxy"
install -m 644 control.sh "$res/control.sh"
plutil -replace CFBundleVersion -string 7 "$contents/Info.plist"
plutil -replace CFBundleShortVersionString -string 1.3.2 "$contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --deep --strict --all-architectures "$app"
for mode in global selective; do "$bin/sing-box" check -c "$res/$mode.json"; done
hdiutil detach "$mount"
hdiutil convert "$tmp/disk.dmg" -format UDZO -o "$output"
hdiutil verify "$output"
shasum -a 256 "$output"
