#!/bin/bash
set -eu
cd "$(dirname "$0")"
app="${1:-$HOME/Applications/Selective Proxy.app}"
contents="$app/Contents"
res="$contents/Resources"
mkdir -p "$contents/MacOS" "$res"
swiftc -target "$(uname -m)-apple-macos13.0" -O -parse-as-library Panel.swift snapshot.swift -o "$contents/MacOS/SelectiveProxy"
install -m 755 ../../install-macos.sh "$res/minbot-proxy"
cp control.sh "$res/"
xcrun --sdk macosx clang -Wall -Wextra -Werror -Os -mmacosx-version-min=13.0 ProxySwitch.c -o "$contents/MacOS/ProxySwitch"
codesign --force --sign - "$contents/MacOS/ProxySwitch"
icon_tmp="$(mktemp -d)"
trap 'rm -rf "$icon_tmp"' EXIT
iconset="$icon_tmp/Proxy.iconset"
mkdir "$iconset"
swift make-icon.swift "$res/ProxyMark.png" BrandMark.png
for size in 16 32 128 256 512; do
  for scale in 1 2; do
    pixels=$((size * scale))
    suffix=""
    if [[ "$scale" == 2 ]]; then suffix="@2x"; fi
    sips -z "$pixels" "$pixels" "$res/ProxyMark.png" --out "$iconset/icon_${size}x${size}${suffix}.png" >/dev/null
  done
done
iconutil -c icns "$iconset" -o "$res/Proxy.icns"
"$res/minbot-proxy" _print-template | /usr/bin/python3 -c 'import json,sys;c=json.load(sys.stdin);print(json.dumps(dict(node=c["outbounds"][0]["server"])))' > "$res/endpoint.json"
for action in selective global stop configure; do
  rm -f "$res/$action.command"
done
/usr/bin/python3 - "$contents/Info.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1],"wb") as f:
    plistlib.dump(dict(CFBundleIdentifier="ai.minbot.selective-proxy.panel",CFBundleName="Selective Proxy",CFBundleIconFile="Proxy.icns",CFBundleExecutable="SelectiveProxy",CFBundlePackageType="APPL",CFBundleVersion="7",CFBundleShortVersionString="1.3.2"),f)
PY
codesign --force --sign - "$app"
