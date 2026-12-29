"""Exercise the actual Swift monitor with a fake bundled CLI on macOS."""
from pathlib import Path
import subprocess
import sys

import pytest


@pytest.mark.skipif(sys.platform != "darwin", reason="Requires macOS SwiftUI")
def test_management_follows_authenticated_account(tmp_path):
    source = Path(__file__).parents[1] / "clients/macos/Panel.swift"
    monitor = source.read_text().split("struct Panel: View")[0]
    (tmp_path / "endpoint.json").write_text('{"node":"test"}')
    cli = tmp_path / "minbot-proxy"
    cli.write_text("""#!/bin/bash
test "$1" = list-domains || exit 2
sleep 0.2
echo '["admin.example"]'
""")
    cli.chmod(0o755)
    test = tmp_path / "Permissions.swift"
    test.write_text(monitor + source.with_name("snapshot.swift").read_text() + """
@main struct Check {
    @MainActor static func main() async throws {
        let model = Monitor()
        model.resetAccount("guest")
        await model.refreshRules()
        precondition(!model.canManage && model.domains.isEmpty)
        let edited = await model.apply(additions: ["blocked.example"], removals: [])
        precondition(!edited)
        for user in ["LQQ", "michelle"] {
            model.resetAccount(user)
            precondition(!model.canManage)
            await model.refreshRules()
            precondition(model.canManage && model.domains == ["admin.example"])
        }
        let pending = Task { await model.refreshRules() }
        try await Task.sleep(nanoseconds: 100_000_000)
        model.resetAccount("guest")
        await pending.value
        precondition(!model.canManage && model.domains.isEmpty)
        model.resetAccount("LQQ")
        await model.refreshRules()
        precondition(model.canManage)
        try FileManager.default.removeItem(at: resources.appendingPathComponent("minbot-proxy"))
        let failed = await model.apply(additions: ["private.example"], removals: [])
        precondition(!failed && !model.canManage && model.domains.isEmpty)
        precondition(model.domainError.isEmpty && model.actionError.isEmpty)
        await model.refreshRules()
        precondition(!model.canManage && model.domains.isEmpty)
    }
}
""")
    binary = tmp_path / "Permissions"
    subprocess.run(["swiftc", "-parse-as-library", test, "-o", binary], check=True)
    subprocess.run([binary], cwd=tmp_path, check=True, timeout=15)


@pytest.mark.skipif(sys.platform != "darwin", reason="Requires macOS SwiftUI")
def test_account_save_reconnects_only_when_requested_or_running(tmp_path):
    source = Path(__file__).parents[1] / "clients/macos/Panel.swift"
    monitor = source.read_text().split("private enum AppAppearance")[0]
    (tmp_path / "endpoint.json").write_text('{"node":"test"}')
    cli = tmp_path / "minbot-proxy"
    cli.write_text("""#!/bin/bash
echo "$*" >> calls
if [[ -f cancel ]]; then echo '(-128)' >&2; exit 1; fi
""")
    cli.chmod(0o755)
    test = tmp_path / "Account.swift"
    snapshot = source.with_name("snapshot.swift").read_text()
    traffic = snapshot[snapshot.index("struct Traffic {"):]
    test.write_text(monitor + traffic + """
func readSnapshot(endpoint: Endpoint) -> Snapshot { Snapshot(user: "demo") }
func tunnelCounters(_ name: String) -> (up: Int64, down: Int64)? { nil }
@main struct Check {
    @MainActor static func main() async throws {
        let model = Monitor()
        model.accountSaved("demo", requestedMode: nil, fallbackMode: "global")
        precondition(!model.connecting && model.current.user == "demo")
        precondition(!FileManager.default.fileExists(atPath: "calls"))
        for mode in ["global", "selective"] {
            model.current = Snapshot(user: "demo", mode: mode, pid: "42")
            model.accountSaved("demo", requestedMode: nil, fallbackMode: "selective")
            precondition(model.connecting && !model.canManage)
            while model.connecting { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(model.actionError.isEmpty)
        }
        FileManager.default.createFile(atPath: "cancel", contents: nil)
        model.accountSaved("demo", requestedMode: "global", fallbackMode: "selective")
        while model.connecting { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(model.actionError.contains("已取消授权"))
    }
}
""")
    binary = tmp_path / "Account"
    subprocess.run(["swiftc", "-parse-as-library", test, "-o", binary], check=True)
    subprocess.run([binary], cwd=tmp_path, check=True, timeout=15)
    assert (tmp_path / "calls").read_text().splitlines() == [
        "enable global", "enable selective", "enable global"
    ]


@pytest.mark.skipif(sys.platform != "darwin", reason="Requires macOS SwiftUI")
def test_traffic_samples_and_node_counts(tmp_path):
    source = Path(__file__).parents[1] / "clients/macos/Panel.swift"
    models = source.read_text().split("@MainActor final class Monitor")[0]
    test = tmp_path / "Traffic.swift"
    test.write_text(models + source.with_name("snapshot.swift").read_text() + """
@main struct Check {
    static func main() {
        var log = Traffic()
        var s = Snapshot(mode: "global", pid: "2", interface: "utun3", up: 10, down: 20)
        log.record(s, at: 1)
        precondition(log.points.isEmpty)
        s.up = 30
        s.down = 120
        log.record(s, at: 3)
        precondition(log.points.last?.up == 10 && log.points.last?.down == 50)
        for i in 4...100 { log.record(s, at: Double(i)) }
        precondition(log.points.first?.time == 39 && log.points.last?.up == 0)
        var live = Traffic()
        var sample = s
        sample.down = 0
        live.record(sample, at: 0)
        sample.down = 750
        for i in 1...4 { live.record(sample, at: Double(i) * Traffic.interval) }
        precondition(live.points.map { $0.down } == [3000, 1500, 1000, 0])
        sample.down = 20
        live.record(sample, at: 1.25)
        sample.down = 120
        live.record(sample, at: 1.5)
        precondition(live.points.count == 1 && live.points.last?.down == 400)
        for i in 7...1000 { live.record(sample, at: Double(i) * Traffic.interval) }
        precondition(live.points.count == 242)
        precondition(tunnelCounters("no_such_tunnel") == nil)
        var uneven = Traffic()
        for i in 0...40 { uneven.record(s, at: 2.05 * Double(i)) }
        let edge = 2.05 * 39 - 60
        precondition(uneven.points[0].time <= edge && uneven.points[1].time > edge)
        s.up = 0
        log.record(s, at: 101)
        precondition(log.points.isEmpty)
        s.pid = "3"
        log.record(s, at: 102)
        precondition(log.points.isEmpty)
        s.interface = "utun2"
        log.record(s, at: 103)
        precondition(log.points.isEmpty)
        log.record(s, at: 205)
        precondition(log.points.isEmpty)
        log.record(Snapshot(), at: 206)
        precondition(log.points.isEmpty)
        let rows = \"\"\"
        Proto Recv-Q Send-Q Local Address Foreign Address (state)
        tcp4 0 0 local 192.0.2.1.123 ESTABLISHED
        tcp4 0 0 local 192.0.2.1.123 SYN_SENT
        tcp4 0 0 local 192.0.2.1.1234 ESTABLISHED
        \"\"\"
        precondition(nodeConnections(rows, node: "192.0.2.1", port: 123)?.established == 1)
        precondition(nodeConnections(rows, node: "192.0.2.1", port: 123)?.opening == 1)
        precondition(nodeConnections(rows, node: "192.0.2.2", port: 123)?.established == 0)
        precondition(nodeConnections("", node: "192.0.2.1", port: 123) == nil)
    }
}
""")
    binary = tmp_path / "Traffic"
    subprocess.run(["swiftc", "-parse-as-library", test, "-o", binary], check=True)
    subprocess.run([binary], check=True)
