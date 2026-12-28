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
        try FileManager.default.removeItem(at: resources.appendingPathComponent("minbot-proxy"))
        await model.refreshRules()
        precondition(!model.canManage && model.domains.isEmpty)
    }
}
""")
    binary = tmp_path / "Permissions"
    subprocess.run(["swiftc", "-parse-as-library", test, "-o", binary], check=True)
    subprocess.run([binary], cwd=tmp_path, check=True, timeout=15)
