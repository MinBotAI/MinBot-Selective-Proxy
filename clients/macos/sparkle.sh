# Sourced by both macOS build paths and the release signer from clients/macos.
# Official Sparkle distribution https://github.com/sparkle-project/Sparkle/releases/tag/2.11.1
readonly sparkle_version=2.11.1
readonly sparkle_digest=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
readonly sparkle_dir="$PWD/../../dist/Sparkle-$sparkle_version"
readonly bundle_id=ai.minbot.selective-proxy.panel
readonly sparkle_account=ai.minbot.wayline.sparkle
readonly sparkle_feed=wayline.xml
readonly sparkle_pubkey='M4bVbV//AQv5bXP4dz2ehPsBigWPY89AlTMDtpMUY4Q='
readonly releases=https://github.com/MinBotAI/MinBot-Selective-Proxy/releases
readonly mac_version=1.4.3 mac_build=13

prepare_sparkle() (
  mkdir -p "$sparkle_dir"
  cd "$sparkle_dir"
  if [[ ! -f archive.tar.xz ]]; then
    curl -fsSL --proto '=https' --retry 3 \
      "https://github.com/sparkle-project/Sparkle/releases/download/$sparkle_version/Sparkle-$sparkle_version.tar.xz" -o archive.tar.xz.part
    mv archive.tar.xz.part archive.tar.xz
  fi
  echo "$sparkle_digest  archive.tar.xz" | shasum -a 256 -c -
  tar -xf archive.tar.xz
  codesign --verify --deep --strict --all-architectures Sparkle.framework
)

compile_panel() {
  swiftc -target "$1-apple-macos13.0" -O -parse-as-library \
    -F "$sparkle_dir" -framework Sparkle -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' \
    Panel.swift Dashboard.swift WaylineLogo.swift snapshot.swift Updates.swift -o "$2"
}

embed_sparkle() {
  local dir="$1/Contents" plist="$1/Contents/Info.plist"
  local res="$dir/Resources"
  "$res/minbot-proxy" _print-template | /usr/bin/python3 -c 'import json,sys;c=json.load(sys.stdin);print(json.dumps(dict(port=c["outbounds"][0]["server_port"],node=c["outbounds"][0]["server"])))' > "$res/endpoint.json"
  plutil -replace CFBundleExecutable -string Wayline "$plist"
  plutil -replace CFBundleName -string Wayline "$plist"
  plutil -replace CFBundleDisplayName -string Wayline "$plist"
  plutil -replace NSHumanReadableCopyright -string "© $(date +%Y) MinBot AI" "$plist"
  mkdir -p "$dir/Frameworks"
  ditto "$sparkle_dir/Sparkle.framework" "$dir/Frameworks/Sparkle.framework"
  install -m 644 "$sparkle_dir/LICENSE" "$dir/Resources/Sparkle-LICENSE"
  plutil -replace CFBundleShortVersionString -string "$mac_version" "$plist"
  plutil -replace CFBundleVersion -string "$mac_build" "$plist"
  plutil -replace LSMinimumSystemVersion -string 13.0 "$plist"
  plutil -replace SUFeedURL -string "$releases/latest/download/$sparkle_feed" "$plist"
  plutil -replace SUPublicEDKey -string "$sparkle_pubkey" "$plist"
  plutil -replace SUScheduledCheckInterval -integer 21600 "$plist"
  for option in SUEnableAutomaticChecks SUAutomaticallyUpdate SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier; do
    plutil -replace "$option" -bool YES "$plist"
  done
  plutil -replace SUAllowsPackageUpdates -bool NO "$plist"
  plutil -replace SUAllowsKeyRotationBeforeExtraction -bool NO "$plist"
}
