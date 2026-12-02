"""Nonprivileged status snapshot. Counters are for the installed TUN only."""
import json
import os
import plistlib
import re
import subprocess
from pathlib import Path

def output(*args):
    result = subprocess.run(args, capture_output=True, text=True, timeout=3)
    return result.stdout if result.returncode == 0 else ""

label = "ai.minbot.selective-proxy"
service = output("/bin/launchctl", "print", "system/" + label)
pid = re.search(r"^\s*pid = (\d+)\s*$", service, re.M)
result = {"status": "运行中" if pid else ("等待启动" if service else "未启动")}
config = Path(os.getenv("XDG_CONFIG_HOME", Path.home() / ".config")) / "minbot-selective-proxy" / "username"
if config.is_file():
    result["user"] = config.read_text().strip()
if pid:
    result["pid"] = pid[1]
    plist = Path("/Library/LaunchDaemons") / (label + ".plist")
    if plist.is_file():
        env = plistlib.loads(plist.read_bytes()).get("EnvironmentVariables", {})
        result["mode"] = env.get("MINBOT_ROUTING_MODE", "selective")
        result["node"] = env.get("MINBOT_PROXY_NODE")
    rows = output("/usr/sbin/netstat", "-ibn").splitlines()
    if rows:
        headers = rows[0].split()
        for row in rows[1:]:
            cols = row.split()
            if len(cols) >= len(headers) and cols[0].startswith("utun") and cols[3] == "172.19.0.1":
                result.update(interface=cols[0], up=int(cols[headers.index("Obytes")]), down=int(cols[headers.index("Ibytes")]))
                break
print(json.dumps(result))
