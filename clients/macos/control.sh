# Sourced by the Mac app's minbot-proxy launcher. Never source this from a
# user-controlled directory in response to a switch request.
readonly SWITCH_LABEL="ai.minbot.selective-proxy.switch"
readonly SWITCH_PLIST="/Library/LaunchDaemons/$SWITCH_LABEL.plist"
readonly CONTROL_DIR="$DAEMON_DIR/control"
readonly SWITCH_BIN="${BASH_SOURCE[0]%/*}/../MacOS/ProxySwitch"

account_revision() {
  # The panel atomically replaces this file even on a password-only save.
  # Bump the prefix when the saved root-owned routing templates change.
  /usr/bin/stat -f '139-%i-%m-%c' "$USERNAME_FILE"
}

switch_proxy() {
  local action="$1" revision=off result
  if [[ "$action" != off ]]; then
    revision="$(account_revision)"
  fi
  if "$SWITCH_BIN" "$action" "$revision"; then
    return 0
  else
    result=$?
  fi
  if [[ "$result" != 78 ]]; then
    echo "代理切换失败，请检查后台服务。" >&2
    return 1
  fi
  # First installation, a different Mac user, or newly saved credentials.
  if [[ "$action" == off ]]; then
    # Upgrading while connected: enroll during the first disconnect too.
    if [[ ! -s "$USERNAME_FILE" ]] || ! command -v sing-box >/dev/null; then
      daemon_admin _stop-service
      return
    fi
    revision="$(account_revision)"
  fi
  prepare_switch "$revision"
  # launchctl bootstrap can return before bind/listen. Only retry an explicit
  # 'not installed' response, never a timeout or a failed state transition.
  local attempt
  for ((attempt=0; attempt<50; attempt++)); do
    if "$SWITCH_BIN" "$action" "$revision"; then return 0; else result=$?; fi
    [[ "$result" == 78 ]] || break
    sleep 0.1
  done
  echo "后台服务未就绪，请检查代理设置。" >&2
  return 1
}

prepare_switch() (
  local revision="$1" work mode node core SWITCH_SETUP=1
  umask 077
  work="$(mktemp -d "${TMPDIR:-/tmp}/minbot-setup.XXXXXXXX")"
  trap 'cleanup_runtime_config; /bin/rm -f "$work"/{selective,global}.{json,plist}; /bin/rmdir "$work"' EXIT
  core="$(command -v sing-box)"
  for mode in selective global; do
    ROUTING_MODE="$mode"
    render_private_config
    "$core" check -c "$RUNTIME_CONFIG"
    node="$(/usr/bin/plutil -extract outbounds.0.server raw "$RUNTIME_CONFIG")"
    mv "$RUNTIME_CONFIG" "$work/$mode.json"
    emit_launchd_plist "$CONTROL_DIR/sing-box" > "$work/$mode.plist"
    /usr/bin/plutil -insert EnvironmentVariables.MINBOT_PROXY_NODE -string "$node" "$work/$mode.plist"
    /usr/bin/plutil -lint "$work/$mode.plist" >/dev/null
  done
  [[ "$(account_revision)" == "$revision" ]] || exit 1
  daemon_admin _install-switch "$UID" "$revision" "$work" "$core"
)

install_switch() {
  local owner="$1" revision="$2" work="$3" core="$4" mode
  [[ "$owner" =~ ^[1-9][0-9]*$ && "$revision" =~ ^[0-9-]+$ ]] || return 1
  umask 077
  for dir in "$DAEMON_DIR" "$CONTROL_DIR"; do
    [[ ! -L "$dir" && ( ! -e "$dir" || ( -d "$dir" && -O "$dir" ) ) ]] || return 1
    install -d -m 0700 -o root -g wheel "$dir"
  done
  if launchctl print "system/$SWITCH_LABEL" >/dev/null 2>&1; then
    launchctl bootout "system/$SWITCH_LABEL"
  fi
  install -m 0700 -o root -g wheel "$SWITCH_BIN" "$CONTROL_DIR/ProxySwitch"
  install -m 0700 -o root -g wheel "$core" "$CONTROL_DIR/sing-box.new"
  /usr/bin/codesign --verify --strict --all-architectures "$CONTROL_DIR/sing-box.new"
  mv -f "$CONTROL_DIR/sing-box.new" "$CONTROL_DIR/sing-box"
  install -m 0700 -o root -g wheel "${BASH_SOURCE[1]}" "$CONTROL_DIR/launcher.sh"
  for mode in selective global; do
    install -m 0600 -o root -g wheel "$work/$mode.json" "$CONTROL_DIR/$mode.json"
    install -m 0600 -o root -g wheel "$work/$mode.plist" "$CONTROL_DIR/$mode.plist"
  done
  cat > "$CONTROL_DIR/switch.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>$SWITCH_LABEL</string>
<key>ProgramArguments</key><array>
<string>$CONTROL_DIR/ProxySwitch</string><string>serve</string>
<string>$owner</string><string>$revision</string></array>
<key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
</dict></plist>
PLIST
  /usr/bin/plutil -lint "$CONTROL_DIR/switch.plist" >/dev/null
  install -m 0644 -o root -g wheel "$CONTROL_DIR/switch.plist" "$SWITCH_PLIST"
  launchctl enable "system/$SWITCH_LABEL"
  launchctl bootstrap system "$SWITCH_PLIST"
}
