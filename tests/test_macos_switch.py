"""Run the Mac switch protocol without touching system launchd or the Keychain."""
import os
from pathlib import Path
import plistlib
import socket
import subprocess
import sys
import time

import pytest

pytestmark = pytest.mark.skipif(sys.platform != "darwin", reason="macOS Unix peer credentials")
ROOT = Path(__file__).resolve().parents[1]
MAC = ROOT / "clients/macos"


def test_local_switch(tmp_path):
    # Substitute a temporary socket and an unprivileged recorder for the system job.
    # A short path is necessary for sockaddr_un.
    import tempfile
    with tempfile.TemporaryDirectory(dir="/tmp") as short:
        address = Path(short) / "s"
        launcher = tmp_path / "test launcher"
        record = tmp_path / "actions"
        launcher.write_text(f'echo "$1 $2" >> "{record}"\n')
        source = (MAC / "ProxySwitch.c").read_text()
        source = source.replace("/var/run/ai.minbot.selective-proxy.switch", str(address))
        source = source.replace("/Library/Application Support/MinBot Selective Proxy/control/launcher.sh", str(launcher))
        source = source.replace("geteuid() || !owner", "!owner")
        source = source.replace("chown(SOCKET_PATH, owner, (gid_t)-1)", "0")
        binary = tmp_path / "ProxySwitch"
        subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-Wall", "-Werror", "-x", "c", "-", "-o", binary],
                       input=source, text=True, check=True)

        def request(action, revision="123"):
            return subprocess.run([binary, action, revision], timeout=5).returncode

        assert request("selective") == 78
        for owner in [os.getuid() + 1, os.getuid()]:
            server = subprocess.Popen([binary, "serve", str(owner), "123"])
            try:
                for _ in range(100):
                    if address.exists():
                        break
                    time.sleep(.01)
                assert address.exists()
                if owner != os.getuid():
                    assert request("global") != 0
                    assert not record.exists()
                    continue
                assert request("selective", "456") == 78
                assert request("invalid") == 1
                with socket.socket(socket.AF_UNIX) as client:
                    client.connect(str(address))
                    client.sendall(b"\xff" + bytes(64))
                    assert client.recv(1) == b"\x01"
                assert not record.exists()
                for action in ["selective", "off", "global", "off"]:
                    assert request(action, "off" if action == "off" else "123") == 0
                assert record.read_text().splitlines() == [
                    "_switch-service " + name for name in ["selective", "off", "global", "off"]
                ]
            finally:
                server.terminate()
                server.wait(timeout=5)
                address.unlink(missing_ok=True)


@pytest.mark.parametrize("initial", ["new", "connected", "old_templates"])
def test_one_approval_for_repeated_gui_actions(tmp_path, initial):
    res = tmp_path / "Mac App/Resources"
    exe = res.parent / "MacOS"
    res.mkdir(parents=True)
    exe.mkdir()
    config = tmp_path / "minbot-selective-proxy"
    config.mkdir()
    (config / "username").write_text("guest\n")
    if initial == "old_templates":
        # The same account was enrolled before the Google Search routing update.
        previous = subprocess.check_output(
            ["/usr/bin/stat", "-f", "132-%i-%m-%c", config / "username"]
        )
        (tmp_path / "revision").write_bytes(previous)
    for path, text in {
        exe / "ProxySwitch": """[[ -f "$HOME/revision" ]] || exit 78
[[ "$1" == off || "$2" == "$(cat "$HOME/revision")" ]] || exit 78
echo "$1" >> "$HOME/actions"
""",
        exe / "sing-box": '[[ "$1" == check && -s "$3" ]]',
        exe / "ProxyRuntime": '[[ "$1" == render && -s "$2" ]]',
        res / "approval": """[[ "$2" == "$HOME/Mac App/Resources/minbot-proxy" && "$3" == _install-switch ]] || exit 9
echo "$4" >> "$HOME/installed"
echo "$5" > "$HOME/revision"
cp "$6"/*.plist "$HOME/"
""",
    }.items():
        path.write_text("#!/bin/bash\nset -eu\n" + text + "\n")
        path.chmod(0o755)
    for mode in ["selective", "global"]:
        (res / f"{mode}.json").write_text('{"outbounds":[{"server":"test.invalid"}]}')
    (res / "control.sh").write_bytes((MAC / "control.sh").read_bytes())
    script = (ROOT / "install-macos.sh").read_text().replace("/usr/bin/osascript", '"$HOME/Mac App/Resources/approval"')
    launcher = res / "minbot-proxy"
    launcher.write_text(script)
    env = dict(os.environ, XDG_CONFIG_HOME=str(tmp_path), HOME=str(tmp_path), MINBOT_GUI_AUTH="1")
    prefix = [["disable"]] if initial == "connected" else []
    for args in prefix + [["enable", "selective"], ["disable"], ["enable", "global"], ["disable"]]:
        subprocess.run(["/bin/bash", launcher, *args], env=env, check=True, timeout=10)
    assert (tmp_path / "installed").read_text().splitlines() == [str(os.getuid())]
    assert (tmp_path / "actions").read_text().splitlines() == (["off"] if prefix else []) + ["selective", "off", "global", "off"]
    for mode in ["global", "selective"]:
        plist = plistlib.loads((tmp_path / f"{mode}.plist").read_bytes())
        assert plist["EnvironmentVariables"]["MINBOT_ROUTING_MODE"] == mode
        assert plist["ProgramArguments"][3] == "/Library/Application Support/MinBot Selective Proxy/control/sing-box"


def test_setup_plist_and_copied_launcher(tmp_path):
    """Stage the install as a normal user with stand-ins for system utilities."""
    res = tmp_path / "App/Resources"
    exe = res.parent / "MacOS"
    work = tmp_path / "setup"
    for folder in (res, exe, work):
        folder.mkdir(parents=True)
    for mode in ("selective", "global"):
        for ext in ("plist", "json"):
            (work / f"{mode}.{ext}").write_text(mode)
    (exe / "ProxySwitch").write_text("test switch")
    (exe / "sing-box").write_text("test core")
    control = (MAC / "control.sh").read_text()
    control = control.replace("/Library/LaunchDaemons/", "$HOME/").replace("-o root -g wheel", "")
    control = control.replace("/usr/bin/codesign --verify --strict --all-architectures", "test -f")
    (res / "control.sh").write_text(control)
    launcher = res / "minbot-proxy"
    launcher.write_text("""set -euo pipefail
DAEMON_DIR="$HOME/Application Support/Test"
launchctl() {
    [[ "$1" != print ]] || return 1
    echo "$1" >> "$HOME/jobs"
}
source "${0%/*}/control.sh"
install_switch "$UID" 132-123 "$HOME/setup" "$HOME/App/MacOS/sing-box"
""")
    subprocess.run(["/bin/bash", launcher], env=dict(os.environ, HOME=str(tmp_path)), check=True)
    control_dir = tmp_path / "Application Support/Test/control"
    assert (control_dir / "launcher.sh").read_bytes() == launcher.read_bytes()
    assert (tmp_path / "jobs").read_text().splitlines() == ["enable", "bootstrap"]
    plist = plistlib.loads((tmp_path / "ai.minbot.selective-proxy.switch.plist").read_bytes())
    assert plist["ProgramArguments"] == [str(control_dir / "ProxySwitch"), "serve", str(os.getuid()), "132-123"]
    assert (control_dir / "global.json").stat().st_mode & 0o777 == 0o600
