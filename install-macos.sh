#!/bin/bash
# MinBot Selective Proxy macOS installer and launcher
# Keep the exact marker above so older installations can verify Wayline updates.

set -euo pipefail

readonly SCRIPT_REPOSITORY="${MINBOT_PROXY_GIT_URL:-https://github.com/MinBotAI/MinBot-Selective-Proxy.git}"
readonly VERSION="1.5.10"
ROUTING_MODE=selective
readonly KEYCHAIN_SERVICE="ai.minbot.selective-proxy"
readonly MANAGEMENT_API_URL="https://minbot-egress.local:31528/api/domains"
readonly MANAGEMENT_API_RESOLVE="minbot-egress.local:31528:142.11.254.133"
readonly MANAGEMENT_API_PUBLIC_KEY="sha256//2HGoXxSoaE3HNrzMSMQclnrhQHss0+3ZDa9Axhcfdt8="
# A system LaunchDaemon can start without HOME. Bash resolves ~ via the
# account database in that case, while honoring HOME for interactive users.
readonly LOGIN_HOME=~
readonly CONFIG_DIR="${XDG_CONFIG_HOME:-${LOGIN_HOME}/.config}/minbot-selective-proxy"
readonly USERNAME_FILE="${CONFIG_DIR}/username"
readonly INSTALL_NAME="minbot-proxy"
readonly LAUNCHD_LABEL="ai.minbot.selective-proxy"
readonly DAEMON_DIR="/Library/Application Support/MinBot Selective Proxy"
readonly DAEMON_CONFIG="${DAEMON_DIR}/config.json"
readonly DAEMON_PLIST="/Library/LaunchDaemons/${LAUNCHD_LABEL}.plist"
readonly DAEMON_LOG="/var/log/minbot-selective-proxy.log"
# The GUI has native helpers and prebuilt templates. The standalone CLI stays independent.
readonly RESOURCE_DIR="${BASH_SOURCE[0]%/*}"
readonly GUI_RUNTIME="${RESOURCE_DIR}/../MacOS/ProxyRuntime"
readonly BUNDLED_CORE="${RESOURCE_DIR}/../MacOS/sing-box"
RUNTIME_CONFIG=""
LAUNCHD_PLIST_TEMP=""

usage() {
  cat <<'EOF'
Usage:
  minbot-proxy install     Install or update the CLI, sing-box, and credentials
  minbot-proxy configure   Change the proxy username or Keychain password
  minbot-proxy list-domains  List shared domains (admin only)
  minbot-proxy add-domain <domain>  Add a root domain (admin only)
  minbot-proxy remove-domain <domain>  Remove a shared allowlist rule
  minbot-proxy check       Validate the generated sing-box configuration
  minbot-proxy run         Run the all-app TUN proxy in the foreground
  minbot-proxy enable [selective|global]  Enable and start automatic background operation
  minbot-proxy disable     Stop and disable automatic background operation
  minbot-proxy status      Live status monitor (q to quit; refreshes every 2s)
  minbot-proxy status --once  Print one readable status snapshot
  minbot-proxy status --raw   Print the original launchd diagnostic output
  minbot-proxy logs        Show recent important background logs
  minbot-proxy update      Download the latest script from GitHub
  minbot-proxy version     Show the installed CLI version
EOF
}

require_macos() {
  if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "This installer supports macOS only." >&2
    exit 1
  fi
}

require_homebrew() {
  if ! command -v brew >/dev/null 2>&1; then
    echo "Homebrew is required. Install it from https://brew.sh/ and retry." >&2
    exit 1
  fi
}

cleanup_runtime_config() {
  if [[ -n "${RUNTIME_CONFIG}" && -f "${RUNTIME_CONFIG}" ]]; then
    rm -f -- "${RUNTIME_CONFIG}"
  fi
  if [[ -n "${LAUNCHD_PLIST_TEMP}" && -f "${LAUNCHD_PLIST_TEMP}" ]]; then
    rm -f -- "${LAUNCHD_PLIST_TEMP}"
  fi
}

emit_launchd_plist() {
  local sing_box_path="$1"
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LAUNCHD_LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>${DAEMON_DIR}/launcher.sh</string>
    <string>_run-service</string>
    <string>${sing_box_path}</string>
    <string>${DAEMON_CONFIG}</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict><key>MINBOT_ROUTING_MODE</key><string>${ROUTING_MODE}</string></dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>WorkingDirectory</key>
  <string>${DAEMON_DIR}</string>
  <key>StandardOutPath</key>
  <string>${DAEMON_LOG}</string>
  <key>StandardErrorPath</key>
  <string>${DAEMON_LOG}</string>
</dict>
</plist>
EOF
}

emit_sing_box_config() {
  if [[ "${ROUTING_MODE}" == global ]]; then
    emit_selective_config | python3 -c 'import json,sys
c=json.load(sys.stdin)
r=c["route"]
# Global TCP has a single public egress. TLS inspection adds no routing information.
r["rules"] = [
    rule for rule in r["rules"]
    if rule["action"] == "hijack-dns" or rule.get("port") == 853
    or rule.get("ip_is_private")
    or (rule.get("outbound") == "direct" and "ip_cidr" in rule)
] + [
    {"network": "udp", "port": 443, "action": "reject", "no_drop": True},
    {"network": "udp", "process_path_regex": [r"/(ChatGPT|Codex|Antigravity)\.app/Contents/"], "action": "reject", "no_drop": True},
    {"network": "udp", "process_name": ["codex", "antigravity"], "action": "reject", "no_drop": True},
    {"network": "udp", "action": "route", "outbound": "direct"},
]
r.pop("rule_set")
r["final"]="minbot-egress"
print(json.dumps(c))'
  else
    emit_selective_config
  fi
}

# Offline defaults. The running daemon also tracks the authenticated shared feed.
readonly BUILTIN_WEB_DOMAINS=(
  google.com google.com.hk google.com.sg google.co.jp google.co.uk google.com.tw
  googleapis.com gstatic.com googleusercontent.com ggpht.com
  gmail.com googlemail.com googledrive.com
  google.dev ai.google deepmind.google labs.google notebooklm.google notebook.google
  about.google blog.google safety.google photos.google
  antigravity.google antigravity-unleash.goog ai.dev dns.google pki.goog g.co goo.gl
  youtube.com youtu.be youtube-nocookie.com googlevideo.com ytimg.com
  wikipedia.org wikimedia.org wikidata.org wikimediafoundation.org w.wiki
  reddit.com redd.it redditmedia.com redditstatic.com redditspace.com
  dash.cloudflare.com api.cloudflare.com challenges.cloudflare.com
  brighthorizons.com brighthorizons.co.uk brighthorizons.my.site.com
)

emit_selective_config() {
  cat <<'JSON'
{
  "log": {
    "level": "warn",
    "timestamp": true
  },
  "experimental": {
    "clash_api": {
      "external_controller": "127.0.0.1:19090",
      "secret": "REPLACE_WITH_RANDOM_STATUS_SECRET"
    }
  },
  "inbounds": [
    {
      "type": "tun",
      "tag": "tun-in",
      "address": ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
      "auto_route": true,
      "strict_route": true,
      "stack": "system"
    }
  ],
  "dns": {
    "servers": [
      {
        "type": "https",
        "tag": "alidns-doh",
        "server": "223.5.5.5",
        "server_port": 443,
        "path": "/dns-query",
        "tls": {
          "enabled": true,
          "server_name": "dns.alidns.com"
        }
      },
      {
        "type": "fakeip",
        "tag": "minbot-fakeip",
        "inet4_range": "198.18.0.0/15",
        "inet6_range": "fc00::/18"
      }
    ],
    "rules": [
      {
        "query_type": ["HTTPS", "SVCB"],
        "action": "predefined",
        "rcode": "NOERROR"
      },
      {
        "query_type": ["A", "AAAA"],
        "action": "route",
        "server": "minbot-fakeip"
      }
    ],
    "final": "alidns-doh",
    "independent_cache": true
  },
  "outbounds": [
    {
      "type": "http",
      "tag": "minbot-egress",
      "server": "142.11.254.133",
      "server_port": 31528,
      "tcp_keep_alive": "30s",
      "tcp_keep_alive_interval": "15s",
      "username": "REPLACE_WITH_USERNAME",
      "password": "REPLACE_WITH_PASSWORD",
      "tls": {
        "enabled": true,
        "server_name": "minbot-egress.local",
        "certificate_public_key_sha256": ["2HGoXxSoaE3HNrzMSMQclnrhQHss0+3ZDa9Axhcfdt8="]
      }
    },
    {
      "type": "direct",
      "tag": "direct"
    }
  ],
  "route": {
    "auto_detect_interface": true,
    "default_domain_resolver": "alidns-doh",
    "rules": [
      {
        "port": 53,
        "action": "hijack-dns"
      },
      {
        "port": 853,
        "action": "reject",
        "no_drop": true
      },
      {
        "network": "tcp",
        "ip_cidr": ["142.11.254.133/32"],
        "port": [31456, 31528],
        "action": "route",
        "outbound": "direct"
      },
      {
        "ip_is_private": true,
        "action": "route",
        "outbound": "direct"
      },
      {
        "type": "logical",
        "mode": "and",
        "rules": [
          {"network": "tcp", "port": 443},
          {"domain_regex": [".+"], "invert": true}
        ],
        "action": "sniff",
        "sniffer": ["tls"],
        "timeout": "300ms"
      },
      {
        "network": "udp",
        "port": 443,
        "rule_set": "builtin-web",
        "action": "reject",
        "no_drop": true
      },
      {
        "network": "udp",
        "rule_set": "minbot-domains",
        "action": "reject",
        "no_drop": true
      },
      {
        "network": "udp",
        "process_path_regex": ["/(ChatGPT|Codex|Antigravity)\\.app/Contents/"],
        "action": "reject",
        "no_drop": true
      },
      {
        "network": "udp",
        "process_name": ["codex", "antigravity"],
        "action": "reject",
        "no_drop": true
      },
      {
        "type": "logical",
        "mode": "and",
        "rules": [
          {"network": "udp", "port": 443},
          {"domain_regex": [".+"], "invert": true}
        ],
        "action": "reject",
        "no_drop": true
      },
      {
        "network": "udp",
        "action": "route",
        "outbound": "direct"
      },
      {
        "network": "tcp",
        "domain_suffix": ["feishu.cn", "feishucdn.com"],
        "action": "route",
        "outbound": "direct"
      },
      {
        "network": "tcp",
        "domain": ["register.appattest.apple.com"],
        "action": "route",
        "outbound": "direct"
      },
      {
        "network": "tcp",
        "port": [80, 443],
        "rule_set": "builtin-web",
        "action": "route",
        "outbound": "minbot-egress"
      },
      {
        "rule_set": "minbot-domains",
        "action": "route",
        "outbound": "minbot-egress"
      },
      {
        "network": "tcp",
        "process_path_regex": ["/(ChatGPT|Codex|Antigravity)\\.app/Contents/"],
        "action": "route",
        "outbound": "minbot-egress"
      },
      {
        "network": "tcp",
        "process_name": ["codex", "antigravity"],
        "action": "route",
        "outbound": "minbot-egress"
      }
    ],
    "final": "direct",
    "rule_set": [
      {
        "type": "inline",
        "tag": "minbot-domains",
        "rules": [{"ip_cidr": ["157.240.0.0/16"]}]
      },
      {
        "type": "inline",
        "tag": "builtin-web",
        "rules": [
          {
            "domain_suffix": [
JSON
  local separator="" domain
  for domain in "${BUILTIN_WEB_DOMAINS[@]}"; do
    printf '%s"%s"' "$separator" "$domain"
    separator=","
  done
  cat <<'JSON'
            ]
          }
        ]
      }
    ]
  }
}
JSON
}

install_sing_box() {
  require_homebrew
  if command -v sing-box >/dev/null 2>&1; then
    echo "sing-box is already installed: $(sing-box version | head -1)"
    return
  fi
  brew install sing-box
}

install_cli() {
  local mode="${1:-install}"
  require_homebrew
  if ! command -v git >/dev/null 2>&1; then
    brew install git
  fi
  local install_dir install_path current_source download_dir checkout_dir source_path
  install_dir="$(brew --prefix)/bin"
  install_path="${install_dir}/${INSTALL_NAME}"
  current_source="${BASH_SOURCE[0]}"

  if [[ "${mode}" == "install" && -f "${current_source}" ]] &&
    grep -q '^# MinBot Selective Proxy macOS installer and launcher$' "${current_source}"; then
    mkdir -p "${install_dir}"
    if [[ -e "${install_path}" && "${current_source}" -ef "${install_path}" ]]; then
      echo "Wayline CLI is already installed: ${install_path}"
    else
      install -m 0755 "${current_source}" "${install_path}"
      echo "Installed ${install_path} from the current script"
    fi
    return
  fi

  echo "Downloading the latest Wayline CLI from GitHub..."
  download_dir="$(mktemp -d)"
  checkout_dir="${download_dir}/repository"
  if ! GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never git \
    -c credential.interactive=never \
    clone --progress --depth 1 "${SCRIPT_REPOSITORY}" "${checkout_dir}"; then
    find "${download_dir}" -type f -delete
    find "${download_dir}" -type l -delete
    find "${download_dir}" -depth -type d -exec rmdir {} +
    echo "Unable to download the private repository without GitHub access." >&2
    echo "Authenticate Git first, or run a local copy of install-macos.sh." >&2
    exit 1
  fi
  source_path="${checkout_dir}/install-macos.sh"
  if ! grep -q '^# MinBot Selective Proxy macOS installer and launcher$' "${source_path}"; then
    echo "GitHub repository does not contain the expected Wayline installer." >&2
    find "${download_dir}" -type f -delete
    find "${download_dir}" -type l -delete
    find "${download_dir}" -depth -type d -exec rmdir {} +
    exit 1
  fi
  mkdir -p "${install_dir}"
  install -m 0755 "${source_path}" "${install_path}"
  find "${download_dir}" -type f -delete
  find "${download_dir}" -type l -delete
  find "${download_dir}" -depth -type d -exec rmdir {} +
  echo "Installed ${install_path}"
}

configure_credentials() {
  if [[ ! -r /dev/tty ]]; then
    echo "An interactive terminal is required to enter proxy credentials." >&2
    exit 1
  fi
  mkdir -p "${CONFIG_DIR}"
  chmod 700 "${CONFIG_DIR}"

  local default_username username
  default_username=""
  if [[ -f "${USERNAME_FILE}" ]]; then
    default_username="$(<"${USERNAME_FILE}")"
  fi
  if [[ -n "${default_username}" ]]; then
    read -r -p "Proxy username [${default_username}]: " username </dev/tty
    username="${username:-${default_username}}"
  else
    read -r -p "Proxy username: " username </dev/tty
  fi
  if [[ -z "${username}" || "${username}" == *$'\n'* ]]; then
    echo "A valid username is required." >&2
    exit 1
  fi
  printf '%s\n' "${username}" > "${USERNAME_FILE}"
  chmod 600 "${USERNAME_FILE}"

  echo "Enter the proxy password in the secure macOS Keychain prompt:"
  security add-generic-password \
    -U \
    -a "${username}" \
    -s "${KEYCHAIN_SERVICE}" \
    -l "Wayline" \
    -w </dev/tty
}

render_private_config() {
  require_macos
  if ! command -v sing-box >/dev/null 2>&1; then
    echo "sing-box is not installed. Run: ${INSTALL_NAME} install" >&2
    exit 1
  fi
  if [[ ! -f "${USERNAME_FILE}" ]]; then
    echo "Credentials are not configured. Run: ${INSTALL_NAME} configure" >&2
    exit 1
  fi

  RUNTIME_CONFIG="$(mktemp "${TMPDIR:-/tmp}/minbot-sing-box.XXXXXX")"
  if [[ -z "${SWITCH_SETUP:-}" ]]; then trap cleanup_runtime_config EXIT; fi
  if [[ "${MINBOT_GUI_AUTH:-0}" == 1 && -x "$GUI_RUNTIME" ]]; then
    cat "${RESOURCE_DIR}/${ROUTING_MODE}.json" > "${RUNTIME_CONFIG}"
    "$GUI_RUNTIME" render "$RUNTIME_CONFIG" "$USERNAME_FILE" "$KEYCHAIN_SERVICE"
    return
  fi
  emit_sing_box_config > "${RUNTIME_CONFIG}"
  /usr/bin/python3 - "${RUNTIME_CONFIG}" "${USERNAME_FILE}" "${KEYCHAIN_SERVICE}" <<'PY_CONFIG'
import json
import re
import secrets
import subprocess
import sys
from pathlib import Path

path = Path(sys.argv[1])
username = Path(sys.argv[2]).read_text().rstrip("\n")
password = subprocess.check_output([
    "/usr/bin/security", "find-generic-password", "-a", username, "-s", sys.argv[3], "-w",
]).decode().removesuffix("\n")
config = json.loads(path.read_text())
outbound = config["outbounds"][0]
outbound.update(username=username, password=password)
version = subprocess.check_output(["sing-box", "version"], text=True).splitlines()[0]
match = re.search(r"version (\d+)\.(\d+)", version)
if match and tuple(map(int, match.groups())) < (1, 13):
    # Older installations use the system keepalive defaults.
    outbound.pop("tcp_keep_alive", None)
    outbound.pop("tcp_keep_alive_interval", None)
config["experimental"]["clash_api"]["secret"] = secrets.token_hex(32)
path.write_text(json.dumps(config))
PY_CONFIG
}

edit_domain() {
  local operation="$1"
  shift
  require_macos
  if [[ "$#" -ne 1 ]]; then
    echo "Usage: minbot-proxy ${operation}-domain <domain>" >&2
    return 2
  fi
  if [[ ! -s "${USERNAME_FILE}" ]]; then
    echo "Credentials are not configured. Run: ${INSTALL_NAME} configure" >&2
    return 1
  fi
  if [[ "${MINBOT_GUI_AUTH:-0}" == 1 && -x "$GUI_RUNTIME" ]]; then
    local username password auth response
    username="$(cat "$USERNAME_FILE")"
    case "$username" in LQQ|michelle) ;; *) return 1 ;; esac
    if [[ "$operation" == list ]]; then
      password="$(/usr/bin/security find-generic-password -a "$username" -s "$KEYCHAIN_SERVICE" -w)" || return 1
      auth="$(printf '%s:%s' "$username" "$password" | /usr/bin/base64 | /usr/bin/tr -d '\r\n')"
      response="$(printf 'header = "Authorization: Basic %s"\n' "$auth" | /usr/bin/curl -q --config - --silent --fail --proto '=https' --connect-timeout 8 --max-time 15 --noproxy '*' --resolve "$MANAGEMENT_API_RESOLVE" --insecure --pinnedpubkey "$MANAGEMENT_API_PUBLIC_KEY" "$MANAGEMENT_API_URL")" || return 1
      [[ "$(printf '%s' "$response" | /usr/bin/plutil -extract can_manage raw -)" == true ]] || return 1
      printf '%s' "$response" | /usr/bin/plutil -extract domains json -o - -
      return
    fi
    "$GUI_RUNTIME" edit "$1" "$USERNAME_FILE" "$KEYCHAIN_SERVICE" "$MANAGEMENT_API_RESOLVE" \
      "$operation" "$MANAGEMENT_API_PUBLIC_KEY" "$MANAGEMENT_API_URL"
    return
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    echo "Adding a domain requires Python 3. Install with: brew install python" >&2
    return 1
  fi

  python3 - \
    "$1" \
    "${USERNAME_FILE}" \
    "${KEYCHAIN_SERVICE}" \
    "${MANAGEMENT_API_URL}" \
    "${MANAGEMENT_API_RESOLVE}" \
    "$operation" "${MANAGEMENT_API_PUBLIC_KEY}" <<'PY_ADD_DOMAIN'
import json
import re
import shutil
import os
import subprocess
import sys


def fail(message, code=1):
    print(message, file=sys.stderr)
    raise SystemExit(code)


def curl_config_quote(value):
    replacements = {
        "\\": "\\\\",
        '"': '\\"',
        "\r": "\\r",
        "\n": "\\n",
        "\t": "\\t",
    }
    return "".join(replacements.get(character, character) for character in value)


raw_domain, username_path, keychain_service, api_url, api_resolve, operation, public_key = sys.argv[1:]
if operation != "list":
    domain = raw_domain.strip().casefold().rstrip(".").removeprefix("*.")
    try:
        domain = domain.encode("idna").decode("ascii")
    except UnicodeError:
        fail("Invalid domain. Enter a root domain such as example.com.", 2)
    labels = domain.split(".")
    label_pattern = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")
    if (
        not domain
        or len(domain) > 253
        or any(not label_pattern.fullmatch(label) for label in labels)
    ):
        fail("Invalid domain. Enter a root domain such as example.com.", 2)

try:
    username = open(username_path, encoding="utf-8").read().strip()
except OSError as exc:
    fail(f"Unable to read the saved proxy username: {exc}")
if not username:
    fail("Credentials are not configured. Run: minbot-proxy configure")

if username not in ("LQQ", "michelle"):
    fail("Domain management requires an administrator account.")

security = shutil.which("security")
curl = shutil.which("curl")
if security is None or curl is None:
    fail("The macOS security and curl commands are required.")
credentials = subprocess.run(
    [security, "find-generic-password", "-a", username, "-s", keychain_service, "-w"],
    capture_output=True,
    text=True,
)
if credentials.returncode:
    fail("Unable to read the proxy password from Keychain. Run: minbot-proxy configure")
password = credentials.stdout.rstrip("\n")
curl_config = f'user = "{curl_config_quote(username)}:{curl_config_quote(password)}"\n'
method_args = ([api_url] if operation == "list" else ["--data", json.dumps({"domain": domain}, separators=(",", ":")), api_url]
               if operation == "add" else ["--request", "DELETE", api_url + "/" + domain])
request = subprocess.run(
    [
        curl,
        "--disable",
        "--config",
        "-",
        "--silent",
        "--show-error",
        "--fail-with-body",
        "--proto",
        "=https",
        "--connect-timeout",
        "10",
        "--max-time",
        "30",
        "--noproxy",
        "*",
        "--resolve",
        api_resolve,
        "--insecure",
        "--pinnedpubkey",
        public_key,
        "--header",
        "Content-Type: application/json",
        *method_args,
    ],
    input=curl_config,
    capture_output=True,
    text=True,
)
password = ""
curl_config = ""
if request.returncode:
    detail = request.stderr.strip() or request.stdout.strip() or "unknown error"
    fail(f"Unable to update the proxy allowlist: {detail}")
try:
    response = json.loads(request.stdout)
    domains = response["domains"]
except (json.JSONDecodeError, KeyError, TypeError):
    fail("The proxy returned an invalid allowlist response.")
if response.get("can_manage") is not True or not isinstance(domains, list):
    fail("Domain management is unavailable for this account.")
if operation != "list" and ((domain in domains) != (operation == "add")):
    fail("The proxy did not confirm the requested change.")
if operation == "list" or os.environ.get("MINBOT_DOMAINS_JSON") == "1":
    print(json.dumps(domains))
    raise SystemExit(0)
print(f"Allowlist updated: {domain} ({len(domains)} domains)")

PY_ADD_DOMAIN
}

check_config() {
  render_private_config
  trap cleanup_runtime_config EXIT INT TERM
  sing-box check -c "${RUNTIME_CONFIG}"
  echo "Configuration is valid."
}

emit_scoped_dns() {
  cat <<SCOPED_DNS
d.init
d.add ServerAddresses * 172.19.0.2
d.add SupplementalMatchDomains * openai.com chatgpt.com oaistatic.com oaistatsig.com oaiusercontent.com instagram.com cdninstagram.com fbcdn.net run.app ${BUILTIN_WEB_DOMAINS[*]}
d.add SupplementalMatchDomainsNoSearch # 1
add State:/Network/Service/ai.minbot.selective-proxy/DNS temporary
SCOPED_DNS
}

# Only domain suffixes cross the network. Never accept an entire sing-box
# configuration or scutil commands, even from the authenticated endpoint.
compile_routing() {
  LC_ALL=C /usr/bin/awk '
    BEGIN { print "{\"version\":3,\"rules\":[{\"ip_cidr\":[\"157.240.0.0/16\"]},{\"domain_suffix\":[" }
    {
      if (NR > 4096 || length($0) > 254 || !/^\.[a-z0-9.-]+$/) exit 1
      domain = substr($0, 2)
      n = split(domain, labels, ".")
      if (n < 2 || labels[n] !~ /[a-z]/) exit 1
      for (i = 1; i <= n; i++)
        if (!length(labels[i]) || length(labels[i]) > 63 || labels[i] ~ /^-|-$/) exit 1
      print (NR == 1 ? "" : ",") "\"" domain "\""
    }
    END { if (!NR) exit 1; print "]}]}" }
  '
}

download_routing() {
  local auth
  auth="$({
    /usr/bin/plutil -extract outbounds.0.username raw -n "$1" || exit 1
    printf ':'
    /usr/bin/plutil -extract outbounds.0.password raw -n "$1" || exit 1
  } | /usr/bin/base64 | /usr/bin/tr -d '\r\n')" || return 1
  printf 'header = "Authorization: Basic %s"\n' "$auth" |
    /usr/bin/curl -q --config - --silent --fail --proto '=https' --noproxy '*' \
      --connect-timeout 4 --max-time 8 --max-filesize 1048576 --insecure \
      --resolve "$MANAGEMENT_API_RESOLVE" --pinnedpubkey "$MANAGEMENT_API_PUBLIC_KEY" \
      "${MANAGEMENT_API_URL%/domains}/routing"
}

refresh_routing() {
  local config="$1" file="$2" tmp
  tmp="$(mktemp "$file.XXXXXXXX")" || return 1
  if ! download_routing "$config" | compile_routing > "$tmp"; then
    /bin/rm "$tmp"
    echo "Wayline: 共享规则同步失败，保留上次可用的规则。" >&2
    return 1
  fi
  if /usr/bin/cmp -s "$tmp" "$file"; then
    /bin/rm "$tmp"
    return 2
  fi
  # sing-box watches the file. Only complete snapshots become visible.
  /bin/mv -f "$tmp" "$file"
}

# scutil limits the number of arguments per command. Keep each chunk short
# and own all temporary DNS entries through one pipe for the life of the TUN.
emit_shared_dns() {
  LC_ALL=C /usr/bin/awk -v old="$2" '
    function flush(  key) {
      if (!count) return
      key = "State:/Network/Service/ai.minbot.selective-proxy.shared-" ++batch "/DNS"
      print "d.init"
      print "d.add ServerAddresses * 172.19.0.2"
      print "d.add SupplementalMatchDomains *" line
      print "d.add SupplementalMatchDomainsNoSearch # 1"
      if (batch <= old) print "remove " key
      print "add " key " temporary"
      count = 0
      line = ""
    }
    /^,?"[a-z0-9.-]+"$/ {
      gsub(/[",]/, "")
      if (count >= 48 || length(line) + length($0) > 900) flush()
      line = line " " $0
      count++
    }
    END {
      flush()
      for (i = batch + 1; i <= old; i++)
        print "remove State:/Network/Service/ai.minbot.selective-proxy.shared-" i "/DNS"
    }
  ' "$1"
}

watch_routing() {
  local parent="$1" config="$2" file="$3" batches=0 commands
  emit_scoped_dns
  while kill -0 "$parent" 2>/dev/null; do
    if [[ -s "$file" ]]; then
      commands="$(emit_shared_dns "$file" "$batches")"
      printf '%s\n' "$commands"
      batches="$(grep -c '^add ' <<< "$commands" || true)"
    fi
    while :; do
      # The core holds the write end. EOF releases the DNS session immediately.
      IFS= read -r -t 60 _ || true
      kill -0 "$parent" 2>/dev/null || return 0
      if refresh_routing "$config" "$file"; then break; fi
    done
  done
}

run_with_scoped_dns() {
  local core="$1" config="$2" file="$DAEMON_DIR/routing.json"
  umask 077
  # Bootstrap once before the first connection. Reconnects use the last good
  # snapshot and refresh in the background, even when the GUI is closed.
  if [[ ! -s "$file" ]] && ! refresh_routing "$config" "$file"; then
    printf '%s\n' '{"version":3,"rules":[{"ip_cidr":["157.240.0.0/16"]}]}' > "$file"
  fi
  exec 3> >(watch_routing "$$" "$config" "$file" | /usr/sbin/scutil)
  if [[ "$(/usr/bin/plutil -extract route.final raw "$config")" == direct ]]; then
    # plutil -replace can insert a duplicate array entry on macOS. Delete
    # then insert, and stream the private configuration without a second copy.
    exec "$core" run -c stdin < <(
      /usr/bin/plutil -remove route.rule_set.0 -o - "$config" |
        /usr/bin/plutil -insert route.rule_set.0 -json \
          '{"type":"local","tag":"minbot-domains","format":"source","path":"/Library/Application Support/MinBot Selective Proxy/routing.json"}' -o - -
    )
  fi
  exec "$core" run -c "$config"
}

run_proxy() {
  render_private_config
  trap cleanup_runtime_config EXIT INT TERM
  sudo install -d -m 0700 "${DAEMON_DIR}"
  sudo sing-box check -c "${RUNTIME_CONFIG}"
  echo "Wayline is running. Press Ctrl-C to stop."
  sudo /bin/bash "${BASH_SOURCE[0]}" _run-service "$(command -v sing-box)" "${RUNTIME_CONFIG}"
}

enable_daemon() {
  require_macos
  render_private_config
  trap cleanup_runtime_config EXIT INT TERM

  local sing_box_path
  sing_box_path="$(command -v sing-box)"
  sing-box check -c "${RUNTIME_CONFIG}"
  LAUNCHD_PLIST_TEMP="$(mktemp "${TMPDIR:-/tmp}/minbot-launchd.XXXXXX")"
  if [[ "$sing_box_path" == "$BUNDLED_CORE" ]]; then
    sing_box_path="${DAEMON_DIR}/sing-box"
  fi
  emit_launchd_plist "${sing_box_path}" > "${LAUNCHD_PLIST_TEMP}"
  local node
  node="$(/usr/bin/plutil -extract outbounds.0.server raw "${RUNTIME_CONFIG}")"
  /usr/bin/plutil -insert EnvironmentVariables.MINBOT_PROXY_NODE -string "$node" "${LAUNCHD_PLIST_TEMP}"
  /usr/bin/plutil -lint "${LAUNCHD_PLIST_TEMP}" >/dev/null
  if [[ "$sing_box_path" == "${DAEMON_DIR}/sing-box" ]]; then
    daemon_admin _start-bundled-service "${RUNTIME_CONFIG}" "${LAUNCHD_PLIST_TEMP}"
  else
    daemon_admin _start-service "${RUNTIME_CONFIG}" "${LAUNCHD_PLIST_TEMP}"
  fi
  echo "Wayline is enabled and running in the background."
  echo "Check it with: ${INSTALL_NAME} status"
}

# Prepare credentials as the login user. Elevate only the launchd installation.
daemon_admin() {
  if [[ "${MINBOT_GUI_AUTH:-0}" == 1 ]]; then
    local script_path
    script_path="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/$(basename "${BASH_SOURCE[0]}")"
    /usr/bin/osascript - "${script_path}" "$@" <<'APPLESCRIPT'
on run argv
  set cmd to "/bin/bash"
  repeat with arg in argv
    set cmd to cmd & " " & quoted form of (contents of arg)
  end repeat
  do shell script cmd with administrator privileges with prompt "授权此 Mac 用户控制代理。安装后，日常连接、断开和切换模式无需再次授权。"
end run
APPLESCRIPT
  else
    sudo /bin/bash "${BASH_SOURCE[0]}" "$@"
  fi
}

start_service() {
  install -d -m 0700 "${DAEMON_DIR}"
  if [[ "${3:-}" == bundled ]]; then
    # launchd must never run an executable inside a user-writable app or mounted image.
    install -m 0700 -o root -g wheel "$BUNDLED_CORE" "${DAEMON_DIR}/sing-box.new"
    /usr/bin/codesign --verify --strict --all-architectures "${DAEMON_DIR}/sing-box.new"
    mv -f "${DAEMON_DIR}/sing-box.new" "${DAEMON_DIR}/sing-box"
  fi
  install -m 0700 -o root -g wheel "${BASH_SOURCE[0]}" "${DAEMON_DIR}/launcher.sh"
  install -m 0600 -o root -g wheel "$1" "${DAEMON_CONFIG}"
  install -m 0644 -o root -g wheel "$2" "${DAEMON_PLIST}"

  if launchctl print "system/${LAUNCHD_LABEL}" >/dev/null 2>&1; then
    launchctl bootout "system/${LAUNCHD_LABEL}"
  fi
  rm -f -- \
    "${DAEMON_DIR}/cache.db" \
    "${DAEMON_DIR}/cache.db-shm" \
    "${DAEMON_DIR}/cache.db-wal"
  install -m 0600 -o root -g wheel /dev/null "${DAEMON_LOG}"
  launchctl enable "system/${LAUNCHD_LABEL}"
  launchctl bootstrap system "${DAEMON_PLIST}"
  # bootstrap registers the job even if its executable immediately exits.
  # Verify that this job owns its listener, including when another VPN is up.
  local state pid controller attempt
  controller="$(/usr/bin/plutil -extract experimental.clash_api.external_controller raw "${DAEMON_CONFIG}")"
  for ((attempt=0; attempt<60; attempt++)); do
    state="$(launchctl print "system/${LAUNCHD_LABEL}" 2>/dev/null || true)"
    pid="$(awk '$1 == "pid" && $2 == "=" {print $3; exit}' <<< "$state")"
    if [[ -n "$pid" ]] && /usr/sbin/lsof -nP -a -p "$pid" -i"TCP@$controller" -sTCP:LISTEN >/dev/null 2>&1; then
      return 0
    fi
    if [[ -z "$pid" ]] && grep -Eq 'last exit code = [1-9][0-9]*' <<< "$state"; then
      break
    fi
    sleep 0.5
  done
  echo "后台服务尚未就绪。请运行 minbot-proxy logs 查看启动错误。" >&2
  return 1
}

stop_service() {
  if launchctl print "system/${LAUNCHD_LABEL}" >/dev/null 2>&1; then
    launchctl bootout "system/${LAUNCHD_LABEL}"
  fi
  launchctl disable "system/${LAUNCHD_LABEL}"
  echo "Wayline background service is disabled."
}

daemon_status() {
  require_macos
  local mode="${1:-}"
  if [[ "$#" -gt 1 || ( -n "${mode}" && "${mode}" != "--once" && "${mode}" != "--raw" ) ]]; then
    echo "Usage: minbot-proxy status [--once|--raw]" >&2
    return 2
  fi
  if [[ "${mode}" == "--raw" ]]; then
    sudo launchctl print "system/${LAUNCHD_LABEL}"
    return
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    echo "Status monitor requires Python 3. Install with: brew install python" >&2
    return 1
  fi
  sudo -v || return
  if [[ "${mode}" == "--once" || ! -t 0 || ! -t 1 || "${TERM:-dumb}" == "dumb" ]]; then
    mode="--once"
  fi
  exec python3 - "${mode}" "${DAEMON_CONFIG}" "${LAUNCHD_LABEL}" 3<&0 <<'PY_STATUS'
import datetime
import json
import os
import re
import select
import shutil
import signal
import subprocess
import sys
import termios
import time
import tty
import urllib.request


def command(*args):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=3)
    except (OSError, subprocess.TimeoutExpired):
        return None


def size(value):
    for unit in ('B', 'KiB', 'MiB', 'GiB', 'TiB'):
        if value < 1024 or unit == 'TiB':
            return f'{value:.1f} {unit}'
        value /= 1024


def clean(value):
    # Remote host/process names must not inject terminal control sequences.
    return ''.join(c for c in str(value) if c.isprintable())


def sample(config_path, label):
    service = command('sudo', '-n', 'launchctl', 'print', 'system/' + label)
    if service is None:
        return {'status': 'UNAVAILABLE', 'hint': '无法读取后台服务状态：minbot-proxy status --raw'}
    if service.returncode:
        missing = 'Could not find service' in service.stderr or 'service not found' in service.stderr
        return {'status': 'STOPPED' if missing else 'UNAVAILABLE',
                'hint': '启动代理：minbot-proxy enable' if missing else '无法读取后台服务状态：minbot-proxy status --raw'}
    match = re.search(r'^\s*pid = (\d+)\s*$', service.stdout, re.M)
    if not match:
        return {'status': 'WAITING', 'hint': '进程尚未运行，检查：minbot-proxy logs'}
    pid = match.group(1)
    process = command('ps', '-p', pid, '-o', 'etime=')
    if process is None or process.returncode or not process.stdout.strip():
        return {'status': 'WAITING', 'hint': '进程已退出，检查：minbot-proxy logs'}
    result = {'status': 'RUNNING', 'pid': pid, 'uptime': process.stdout.strip()}
    config = command('sudo', '-n', 'cat', config_path)
    try:
        api = json.loads(config.stdout)['experimental']['clash_api']
        # Never transmit the API credential to a remote or redirected endpoint.
        address = api['external_controller']
        if not re.fullmatch(r'127\.0\.0\.1:\d+', address) or not api.get('secret'):
            raise ValueError('invalid controller')
    except (AttributeError, KeyError, TypeError, ValueError):
        result['hint'] = '流量统计未启用：运行 minbot-proxy enable 更新配置并重启本机代理。'
        return result
    try:
        class NoRedirect(urllib.request.HTTPRedirectHandler):
            def redirect_request(self, req, fp, code, msg, headers, newurl):
                return None
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
        request = urllib.request.Request('http://' + address + '/connections',
                                         headers={'Authorization': 'Bearer ' + api['secret']})
        with opener.open(request, timeout=1.5) as response:
            data = json.load(response)
        if not isinstance(data.get('connections'), (list, type(None))):
            raise ValueError('invalid connections')
        for field in ('uploadTotal', 'downloadTotal'):
            if not isinstance(data.get(field), (int, float)) or data[field] < 0:
                raise ValueError('invalid counter')
        result.update(data=data, time=time.monotonic())
    except Exception:
        result['hint'] = '统计接口不可用，流量未知。检查：minbot-proxy logs（不会显示为 0）'
    return result


def render(current, previous=None):
    lines = ['Wayline | ' + datetime.datetime.now().strftime('%H:%M:%S'), '─' * 72]
    labels = {'RUNNING': '运行中', 'STOPPED': '未运行', 'WAITING': '等待启动', 'UNAVAILABLE': '状态不可读'}
    state = current['status']
    lines.append(f"代理服务  {labels[state]}")
    if 'pid' in current:
        lines.append(f"运行时长  {current['uptime']}   PID {current['pid']}")
    if 'data' not in current:
        lines.extend(['流量 / 连接  未知', current['hint']])
        return lines
    data = current['data']
    connections = data.get('connections') or []
    proxy = [c for c in connections if 'minbot-egress' in c.get('chains', [])]
    direct = [c for c in connections if 'direct' in c.get('chains', []) and c not in proxy]
    rates = None
    old_by_id = {}
    if previous and previous.get('pid') == current['pid'] and 'data' in previous:
        elapsed = current['time'] - previous['time']
        old = previous['data']
        if elapsed > 0 and all(data[f] >= old[f] for f in ('uploadTotal', 'downloadTotal')):
            rates = [(data[f] - old[f]) / elapsed for f in ('uploadTotal', 'downloadTotal')]
            old_by_id = {c['id']: c for c in old.get('connections') or []}
    if rates is None:
        speed = '采样中，等待下一次刷新'
    else:
        speed = f'↑ {size(rates[0])}/s   ↓ {size(rates[1])}/s'
    lines.extend([
        f'当前连接  {len(connections)}   代理 {len(proxy)} / 直连 {len(direct)} / 其他 {len(connections)-len(proxy)-len(direct)}',
        '', 'TUN 总流量（包含代理与直连）',
        '实时速率  ' + speed,
        f"累计流量  ↑ {size(data['uploadTotal'])}   ↓ {size(data['downloadTotal'])}（sing-box 本次运行）",
        '', '代理连接（minbot-egress，按本次采样流量排序）',
        '目标                                  上传/s       下载/s       连接累计↓',
    ])
    rows = []
    proxy_up = proxy_down = 0
    matched = 0
    for c in proxy:
        before = old_by_id.get(c.get('id'))
        # A newly observed connection has no complete sampling interval yet.
        up = down = None
        if before is not None and rates is not None:
            up = max(0, c.get('upload', 0) - before.get('upload', 0)) / elapsed
            down = max(0, c.get('download', 0) - before.get('download', 0)) / elapsed
            proxy_up += up
            proxy_down += down
            matched += 1
        metadata = c.get('metadata') or {}
        host = metadata.get('host') or metadata.get('destinationIP') or '?'
        target = clean(f"{host}:{metadata.get('destinationPort', '?')}")[:35]
        rows.append((0 if up is None else up + down,
                     f"{target:<35} {('--' if up is None else size(up)):>11} {('--' if down is None else size(down)):>11} {size(c.get('download', 0)):>13}"))
    if not proxy:
        activity = '空闲（当前没有代理连接）'
    elif not matched:
        activity = '采样中（已有代理连接）'
    else:
        activity = ('正在转发' if proxy_up + proxy_down > 0 else '本次未观测到传输')
        activity += f'   ↑ {size(proxy_up)}/s   ↓ {size(proxy_down)}/s'
    lines.insert(4, '代理转发  ' + activity)
    lines.insert(5, '          速率仅含持续连接，完整总量见下方 TUN 统计。')
    limit = max(1, shutil.get_terminal_size((100, 28)).lines - 20)
    lines.extend(row for _, row in sorted(rows, key=lambda row: row[0], reverse=True)[:limit])
    if not rows:
        lines.append('当前没有代理连接（空闲不代表故障）')
    elif len(rows) > limit:
        lines.append(f'另有 {len(rows) - limit} 条代理连接未显示')
    lines.extend(['', '连接速率仅统计相邻采样均存在的连接；新连接显示 --。',
                  '进程运行与有流量不代表所有目标可达；此面板不主动探测外网。'])
    return lines


def main():
    mode, config_path, label = sys.argv[1:]
    if mode == '--once':
        first = sample(config_path, label)
        if 'data' in first:
            time.sleep(1)
            current = sample(config_path, label)
        else:
            current = first
        print('\n'.join(render(current, first)))
        return 0 if current['status'] == 'RUNNING' else 1
    terminal = os.fdopen(3, 'rb', buffering=0)
    original = termios.tcgetattr(terminal)
    def stop(signum, frame):
        raise SystemExit(128 + signum)
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, stop)
    previous = None
    try:
        tty.setcbreak(terminal)
        sys.stdout.write('\033[?1049h\033[?25l')
        while True:
            current = sample(config_path, label)
            lines = render(current, previous)
            lines.append('每 2 秒刷新 | q / Ctrl-C 退出')
            columns, height = shutil.get_terminal_size((100, 28))
            # Keep each frame within the terminal, including when resized.
            import unicodedata
            def fit(line):
                width = 0
                out = ''
                for ch in line:
                    width += 2 if unicodedata.east_asian_width(ch) in 'WF' else 1
                    if width >= columns:
                        break
                    out += ch
                return out
            sys.stdout.write('\033[H\033[J' + '\n'.join(fit(line) for line in lines[:max(1, height-1)]))
            sys.stdout.flush()
            previous = current
            if select.select([terminal], [], [], 2)[0]:
                if terminal.read(1) in (b'q', b'Q', b'\x03', b''):
                    break
    finally:
        termios.tcsetattr(terminal, termios.TCSADRAIN, original)
        sys.stdout.write('\033[?25h\033[?1049l')
        sys.stdout.flush()
    return 0


if __name__ == '__main__':
    sys.exit(main())
PY_STATUS
}

daemon_logs() {
  require_macos
  if [[ ! -f "${DAEMON_LOG}" ]]; then
    echo "No background log has been created yet."
    return
  fi
  sudo tail -n 100 "${DAEMON_LOG}"
}

install_all() {
  require_macos
  echo "[1/4] Checking sing-box..."
  install_sing_box
  if ! command -v python3 >/dev/null 2>&1; then
    brew install python
  fi
  echo "[2/4] Installing Wayline CLI..."
  install_cli install
  echo "[3/4] Checking proxy credentials..."
  if [[ -s "${USERNAME_FILE}" ]]; then
    echo "Existing proxy username found; keeping the current Keychain credentials."
  else
    configure_credentials
  fi
  echo "[4/4] Validating the generated configuration..."
  check_config
  echo
  echo "Setup complete. Enable automatic background operation with: ${INSTALL_NAME} enable"
}

case "${1:-install}" in
  enable|run|check|_print-template)
    ROUTING_MODE="${2:-selective}"
    case "$ROUTING_MODE" in selective|global) ;; *) echo "Expected selective or global" >&2; exit 2;; esac
    ;;
esac

case "${1:-install}" in
  install)
    install_all
    ;;
  configure)
    require_macos
    configure_credentials
    ;;
  list-domains)
    edit_domain list ""
    ;;
  add-domain|remove-domain)
    edit_domain "${1%-domain}" "${@:2}"
    ;;
  check)
    check_config
    ;;
  run)
    run_proxy
    ;;
  enable)
    if [[ "${MINBOT_GUI_AUTH:-0}" == 1 ]]; then
      if [[ -x "$BUNDLED_CORE" ]]; then
        export PATH="${RESOURCE_DIR}/../MacOS:/usr/bin:/bin:/usr/sbin:/sbin"
      elif ! command -v sing-box >/dev/null; then
        install_sing_box
      fi
    fi
    if [[ "${MINBOT_GUI_AUTH:-0}" == 1 && -f "$RESOURCE_DIR/control.sh" ]]; then
      source "$RESOURCE_DIR/control.sh"
      switch_proxy "$ROUTING_MODE"
    else
      enable_daemon
    fi
    ;;
  disable)
    require_macos
    if [[ "${MINBOT_GUI_AUTH:-0}" == 1 && -f "$RESOURCE_DIR/control.sh" ]]; then
      source "$RESOURCE_DIR/control.sh"
      if [[ -x "$BUNDLED_CORE" ]]; then
        export PATH="${RESOURCE_DIR}/../MacOS:/usr/bin:/bin:/usr/sbin:/sbin"
      fi
      switch_proxy off
    else
      daemon_admin _stop-service
    fi
    ;;
  _install-switch)
    [[ "$EUID" == 0 ]] || exit 1
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin
    source "$RESOURCE_DIR/control.sh"
    install_switch "$2" "$3" "$4" "$5"
    ;;
  _switch-service)
    [[ "$EUID" == 0 ]] || exit 1
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin
    case "$2" in
      off) stop_service ;;
      selective|global) start_service "$DAEMON_DIR/control/$2.json" "$DAEMON_DIR/control/$2.plist" ;;
      *) exit 2 ;;
    esac
    ;;
  status)
    daemon_status "${@:2}"
    ;;
  logs)
    daemon_logs
    ;;
  update)
    require_macos
    install_cli update
    ;;
  version)
    echo "${INSTALL_NAME} ${VERSION}"
    ;;
  _run-service)
    [[ "$EUID" == 0 ]] || exit 1
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin
    run_with_scoped_dns "$2" "$3"
    ;;
  _start-service|_start-bundled-service|_stop-service)
    [[ "$EUID" == 0 ]] || exit 1
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin
    case "$1" in
      _start-service) start_service "$2" "$3" ;;
      _start-bundled-service) start_service "$2" "$3" bundled ;;
      _stop-service) stop_service ;;
    esac
    ;;
  _install-cli-current)
    install_cli install
    ;;
  _print-template)
    emit_sing_box_config
    ;;
  _print-dns-template)
    emit_scoped_dns
    ;;
  _print-launchd-template)
    emit_launchd_plist "/opt/homebrew/bin/sing-box"
    ;;
  *)
    usage
    exit 1
    ;;
esac
