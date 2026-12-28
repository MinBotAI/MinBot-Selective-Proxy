import Foundation

func output(_ path: String, _ args: [String]) -> String {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : ""
}

func readSnapshot() -> Snapshot {
    let name = "ai.minbot.selective-proxy"
    let service = output("/bin/launchctl", ["print", "system/" + name])
    var value = Snapshot(status: service.isEmpty ? "未启动" : "等待启动")
    let base = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
    value.user = (try? String(contentsOf: base.appendingPathComponent("minbot-selective-proxy/username"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let line = service.split(separator: "\n").first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("pid = ") }),
          let pid = line.split(separator: " ").last, Int(pid) != nil else { return value }
    value.pid = String(pid)
    value.status = "运行中"
    if let data = try? Data(contentsOf: URL(fileURLWithPath: "/Library/LaunchDaemons/" + name + ".plist")),
       let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String:Any],
       let env = plist["EnvironmentVariables"] as? [String:Any] {
        value.mode = env["MINBOT_ROUTING_MODE"] as? String ?? "selective"
        value.node = env["MINBOT_PROXY_NODE"] as? String
    }
    let rows = output("/usr/sbin/netstat", ["-ibn"]).split(separator: "\n").map { $0.split(whereSeparator: { $0.isWhitespace }) }
    guard let header = rows.first, let up = header.firstIndex(of:"Obytes"), let down = header.firstIndex(of:"Ibytes") else { return value }
    for row in rows.dropFirst() where row.count > max(3,up,down) && row[0].hasPrefix("utun") && row[3] == "172.19.0.1" {
        value.interface = String(row[0])
        value.up = Int64(row[up])
        value.down = Int64(row[down])
        break
    }
    return value
}
