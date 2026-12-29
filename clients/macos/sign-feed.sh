#!/bin/bash
# Generate one full, signed update per GitHub release. The private key stays in Keychain.
set -euo pipefail
tag="${1:?Expected release tag, e.g. v1.5.9}"
archive="${2:?Path to the release DMG}"
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ "$archive" == /* ]] || archive="$PWD/$archive"
cd "$(dirname "$0")"
source ./sparkle.sh
prepare_sparkle
tools="$sparkle_dir/bin"
if [[ "$("$tools/generate_keys" --account "$sparkle_account" -p)" != "$sparkle_pubkey" ]]; then
  echo 'The release signing key is missing from this login Keychain.' >&2
  exit 1
fi
name="Wayline-$mac_version.dmg"
[[ -f "$archive" && "${archive##*/}" == "$name" ]]
work="$(mktemp -d)"
trap 'rm -f "$work/$name" "$work/$sparkle_feed" "$work/appcast.xml"; rmdir "$work"' EXIT
cp "$archive" "$work/$name"
"$tools/generate_appcast" --account "$sparkle_account" --maximum-deltas 0 -o "$work/$sparkle_feed" \
  --download-url-prefix "$releases/download/$tag/" "$work"
"$tools/sign_update" --account "$sparkle_account" --verify "$work/$sparkle_feed"
signature="$(python3 - "$work/$sparkle_feed" "$releases/download/$tag/$name" "$mac_build" "$mac_version" "$bundle_id" <<'PY'
import sys, xml.etree.ElementTree as ET
path, url, build, version, identifier = sys.argv[1:]
ns = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
item, = ET.parse(path).findall('./channel/item')
assert item.findtext(ns+'version') == build
assert item.findtext(ns+'shortVersionString') == version
assert identifier in ET.parse(path).findall('.//'+ns+'bundleIdentifier')[0].text.split()
enclosure = item.find('enclosure')
assert enclosure.get('url') == url
print(enclosure.attrib[ns+'edSignature'])
PY
)"
"$tools/sign_update" --account "$sparkle_account" --verify "$archive" "$signature"
# Clients through 1.4.1 require the original signature at the original URL.
curl -fsSL --proto '=https' --retry 3 "$releases/download/v1.5.8/appcast.xml" -o "$work/appcast.xml"
echo "7b42d1becb3552d4e75e68f680dadde6a02fef712dd757954e966b7b8552bab2  $work/appcast.xml" | shasum -a 256 -c -
cp "$work/$sparkle_feed" "$work/appcast.xml" "${archive%/*}/"
(cd "${archive%/*}" && shasum -a 256 "$name" "$sparkle_feed" appcast.xml > SHA256SUMS)
