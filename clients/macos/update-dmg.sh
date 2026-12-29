#!/bin/bash
# Reuse the verified universal runtime and licenses. Rebuild Finder layout for Wayline.
set -euo pipefail
base="${1:?Path to the verified v1.5.8 Mac 1.3.4 DMG}"
output="${2:?Path for the new DMG}"
[[ "$base" == /* ]] || base="$PWD/$base"
[[ "$output" == /* ]] || output="$PWD/$output"
[[ ! -e "$output" ]]
cd "$(dirname "$0")"
source ./sparkle.sh
prepare_sparkle
[[ "$(shasum -a 256 "$base" | awk '{print $1}')" == 3be4b74781c719c3a71fea9e7de364e124b6a1e539a78b5b62232e7152c237c5 ]]
command -v dmgbuild >/dev/null
tmp="$(mktemp -d)"
mount="$tmp/mount"
mkdir "$mount"
cleanup() {
  if [[ -d "$mount/Selective Proxy.app" ]]; then hdiutil detach "$mount" || return 1; fi
  rm -rf "$tmp"
}
trap cleanup EXIT
for arch in arm64 x86_64; do
  compile_panel "$arch" "$tmp/panel-$arch"
done
hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$base"
app="$tmp/Wayline.app"
ditto "$mount/Selective Proxy.app" "$app"
hdiutil detach "$mount"
contents="$app/Contents"
bin="$contents/MacOS"
res="$contents/Resources"
mv "$bin/SelectiveProxy" "$bin/Wayline"
lipo -create "$tmp"/panel-* -output "$bin/Wayline"
xcrun --sdk macosx clang -Wall -Wextra -Werror -Os -arch arm64 -arch x86_64 -mmacosx-version-min=13.0 ProxySwitch.c -o "$bin/ProxySwitch"
codesign --force --sign - "$bin/ProxySwitch"
install -m 755 ../../install-macos.sh "$res/minbot-proxy"
for mode in global selective; do
  "$res/minbot-proxy" _print-template "$mode" > "$res/$mode.json"
done
install -m 644 control.sh "$res/control.sh"
embed_sparkle "$app"
codesign --force --sign - "$app"
codesign --verify --deep --strict --all-architectures "$app"
for mode in global selective; do "$bin/sing-box" check -c "$res/$mode.json"; done
swift dmg-background.swift "$tmp/background.png"
cat > "$tmp/layout.py" <<'PYTHON'
files = [defines["app"]]
symlinks = {"Applications": "/Applications"}
icon = defines["app"] + "/Contents/Resources/Proxy.icns"
background = defines["background"]
window_rect = ((160, 160), (600, 316))
icon_size = 104
icon_locations = {"Wayline.app": (145, 150), "Applications": (455, 150)}
format = "UDZO"
PYTHON
dmgbuild -s "$tmp/layout.py" -Dapp="$app" -Dbackground="$tmp/background.png" Wayline "$output"
hdiutil verify "$output"
shasum -a 256 "$output"
