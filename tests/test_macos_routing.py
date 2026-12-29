"""Exercise the actual routing compiler, DNS batching and daemon startup without root."""
import json
from pathlib import Path
import subprocess
import sys

import pytest

from minbot_selective_proxy.server import DEFAULT_PROXY_DOMAINS, DEFAULT_PROXY_IP_CIDRS

INSTALLER = Path(__file__).resolve().parents[1] / "install-macos.sh"


def launcher(tmp_path):
    p = tmp_path / "functions.sh"
    p.write_text(INSTALLER.read_text().split('case "${1:-install}" in')[0].replace(
        "/Library/Application Support/MinBot Selective Proxy", str(tmp_path)))
    return p


def run(tmp_path, script, data="", check=True):
    return subprocess.run(["/bin/bash", "-c", 'source "$1"; ' + script, "_", launcher(tmp_path)],
                          input=data, text=True, cwd=tmp_path, capture_output=True, timeout=12, check=check)


def test_full_list_and_dns_batch_replacement(tmp_path):
    domains = [*DEFAULT_PROXY_DOMAINS, "new.example"]
    feed = "".join(f".{d}\n" for d in domains)
    result = run(tmp_path, "compile_routing > rules; emit_shared_dns rules 0", feed)
    rules = json.loads((tmp_path / "rules").read_text())["rules"]
    assert rules == [{"ip_cidr": list(DEFAULT_PROXY_IP_CIDRS)}, {"domain_suffix": domains}]
    batches = [line.split()[3:] for line in result.stdout.splitlines()
               if line.startswith("d.add SupplementalMatchDomains * ")]
    assert [d for batch in batches for d in batch] == domains
    assert all(0 < len(batch) <= 48 for batch in batches)
    updated = run(tmp_path, f"compile_routing > rules; emit_shared_dns rules {len(batches)}", ".only.test\n")
    assert updated.stdout.count("remove State:") == len(batches)
    assert updated.stdout.count(" temporary") == 1
    assert "only.test" in updated.stdout and "new.example" not in updated.stdout


@pytest.mark.parametrize("data", ["", ".invalid\n", ".1.2.3.4\n", ".foo..net\n", ".bad-.com\n",
                                  ".test.example\nremove State:/Network\n", "." + "x" * 64 + ".com\n"])
def test_invalid_or_empty_feed_is_never_applied(tmp_path, data):
    assert run(tmp_path, "compile_routing", data, check=False).returncode != 0


def test_refresh_retains_last_valid_snapshot(tmp_path):
    run(tmp_path, '''
        download_routing() { printf '.one.test\\n'; }
        refresh_routing config rules
        refresh_routing config rules || test "$?" = 2
        download_routing() { printf '.partial.test\\n'; return 22; }
        refresh_routing config rules || test "$?" = 1
        download_routing() { printf '.bad;value\\n'; }
        refresh_routing config rules || test "$?" = 1
    ''')
    rules = tmp_path / "rules"
    assert rules.stat().st_mode & 0o777 == 0o600
    assert json.loads(rules.read_text())["rules"][1]["domain_suffix"] == ["one.test"]
    assert not list(tmp_path.glob("rules.*"))


@pytest.mark.skipif(sys.platform != "darwin", reason="requires macOS plutil")
def test_daemon_switches_to_local_rules_and_reloads_without_restart(tmp_path):
    config = subprocess.check_output(["bash", INSTALLER, "_print-template", "selective"])
    (tmp_path / "config.json").write_bytes(config)
    scutil = tmp_path / "scutil"
    scutil.write_text("#!/bin/bash\ncat > commands\n")
    scutil.chmod(0o755)
    core = tmp_path / "core"
    core.write_text("""#!/bin/bash
cat > active.json
echo .changed.test > feed
for i in {1..60}; do
    grep -q changed.test commands 2>/dev/null && exit 0
    sleep .1
done
exit 1
""")
    core.chmod(0o755)
    functions = launcher(tmp_path)
    functions.write_text(functions.read_text().replace("/usr/sbin/scutil", str(scutil)).replace(
        "read -r -t 60", "read -r -t 1") + """
download_routing() { cat feed; }
echo .initial.test > feed
run_with_scoped_dns ./core config.json
""")
    subprocess.run(["/bin/bash", functions], cwd=tmp_path, timeout=10, check=True)
    active = json.loads((tmp_path / "active.json").read_text())
    shared, builtin = active["route"]["rule_set"]
    assert shared == dict(tag="minbot-domains", type="local", format="source", path=str(tmp_path / "routing.json"))
    assert builtin["tag"] == "builtin-web"
    assert "changed.test" in (tmp_path / "routing.json").read_text()
