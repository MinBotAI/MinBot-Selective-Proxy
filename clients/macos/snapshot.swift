import Foundation
import Darwin
import SystemConfiguration

// NET_RT_IFLIST2 returns 64-bit interface counters, even after 4 GB of traffic.
func tunnelCounters(_ name: String) -> (up: Int64, down: Int64)? {
    let index = if_nametoindex(name)
    guard index != 0 else { return nil }
    var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(index)]
    var count = 0
    guard sysctl(&mib, 6, nil, &count, nil, 0) == 0, count >= MemoryLayout<if_msghdr2>.size else { return nil }
    var data = Data(count: count)
    return data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> (Int64,Int64)? in
        guard sysctl(&mib, 6, buffer.baseAddress, &count, nil, 0) == 0,
              count >= MemoryLayout<if_msghdr2>.size else { return nil }
        let header = buffer.loadUnaligned(as: if_msghdr2.self)
        guard header.ifm_type == RTM_IFINFO2, header.ifm_index == index else { return nil }
        return (Int64(header.ifm_data.ifi_obytes), Int64(header.ifm_data.ifi_ibytes))
    }
}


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

func readSnapshot(endpoint: Endpoint) -> Snapshot {
    let name = "ai.minbot.selective-proxy"
    let service = output("/bin/launchctl", ["print", "system/" + name])
    var value = Snapshot(status: service.isEmpty ? "未启动" : "等待启动")
    if let store = SCDynamicStoreCreate(nil, "Wayline" as CFString, nil, nil) {
        func settings(_ key: String) -> [String: Any]? {
            SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any]
        }
        value.primaryInterface = settings("State:/Network/Global/IPv4")?["PrimaryInterface"] as? String
            ?? settings("State:/Network/Global/IPv6")?["PrimaryInterface"] as? String
        let dns = settings("State:/Network/Service/" + name + "/DNS")
        value.dnsServers = dns?["ServerAddresses"] as? [String] ?? []
    }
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
    value.uptime = output("/bin/ps", ["-p", String(pid), "-o", "etime="])
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if value.node == endpoint.node, let port = endpoint.port {
        let counts = nodeConnections(output("/usr/sbin/netstat", ["-anW", "-p", "tcp"]),
                                     node: endpoint.node, port: port)
        value.connections = counts?.established
        value.opening = counts?.opening
    }
    let rows = output("/usr/sbin/netstat", ["-ibn"]).split(separator: "\n").map { $0.split(whereSeparator: { $0.isWhitespace }) }
    guard let header = rows.first, let up = header.firstIndex(of:"Obytes"), let down = header.firstIndex(of:"Ibytes") else { return value }
    for row in rows.dropFirst() where row.count > max(3,up,down) && row[0].hasPrefix("utun") && row[3] == "172.19.0.1" {
        value.interface = String(row[0])
        value.mtu = String(row[1])
        value.up = Int64(row[up])
        value.down = Int64(row[down])
        break
    }
    return value
}

func nodeConnections(_ table: String, node: String, port: Int) -> (established: Int, opening: Int)? {
    guard table.contains("Foreign Address") else { return nil }
    let remote = "\(node).\(port)"
    var established = 0, opening = 0
    for line in table.split(separator: "\n") where line.contains(remote) {
        let fields = line.split(whereSeparator: { $0.isWhitespace })
        guard fields.count >= 6, fields[4] == remote else { continue }
        if fields[5] == "ESTABLISHED" { established += 1 }
        if fields[5] == "SYN_SENT" { opening += 1 }
    }
    return (established, opening)
}

struct Traffic {
    static let interval: TimeInterval = 0.25
    struct Point {
        let time: TimeInterval
        let down, up: Double
    }
    private(set) var points: [Point] = []
    private var last: (snapshot: Snapshot, time: TimeInterval)?

    // Three overlapping intervals damp short bursts without delaying the first reading.
    private var window: [(time: TimeInterval, up: Int64, down: Int64)] = []

    mutating func record(_ next: Snapshot, at now: TimeInterval) {
        defer { last = (next, now) }
        guard let last, next.pid != nil, next.pid == last.snapshot.pid,
              next.interface != nil, next.interface == last.snapshot.interface,
              next.mode == last.snapshot.mode, next.node == last.snapshot.node,
              let up = next.up, let down = next.down,
              let oldUp = last.snapshot.up, let oldDown = last.snapshot.down,
              up >= oldUp, down >= oldDown, now > last.time, now - last.time < 6 else {
            window.removeAll()
            points.removeAll()
            return
        }
        window.append((last.time, oldUp, oldDown))
        while window.count > 3 || (window.count > 1 && now - window[0].time > 4 * Self.interval) {
            window.removeFirst()
        }
        let baseline = window[0]
        let elapsed = now - baseline.time
        // Keep the segment crossing the left edge at the start of the scroll,
        // even when the sampling interval drifts slightly.
        while points.count > 1, points[1].time <= last.time - 60 {
            points.removeFirst()
        }
        points.append(Point(time: now, down: Double(down-baseline.down)/elapsed, up: Double(up-baseline.up)/elapsed))
    }
}
