import SwiftUI
import AppKit

private let resources = Bundle.main.resourceURL!
struct Endpoint: Decodable { let node: String; let rules: URL }
struct Snapshot: Decodable {
    var status = "读取中"
    var user: String?
    var node: String?
    var mode: String?
    var pid: String?
    var interface: String?
    var up: Int64?
    var down: Int64?
}
struct Feed: Decodable {
    struct Rule: Decodable { let domain_suffix: [String]? }
    let rules: [Rule]
}

@MainActor final class Monitor: ObservableObject {
    @Published var current = Snapshot()
    @Published var domains = [String]()
    @Published var feedStatus = "读取中"
    @Published var speed = ["—", "—"]
    @Published var actionError = ""
    let endpoint = try! JSONDecoder().decode(Endpoint.self, from: Data(contentsOf: resources.appendingPathComponent("endpoint.json")))
    private var previousTime: TimeInterval?
    @Published var editing = false
    private var revision = 0
    private var fetching = false

    func refreshRules() async {
        let started = revision
        guard !editing, !fetching else { return }
        fetching = true
        defer { fetching = false }
        do {
            var request = URLRequest(url: endpoint.rules, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            request.httpMethod = "GET"
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let feed = try JSONDecoder().decode(Feed.self, from: data)
            guard started == revision else { return }
            domains = Set(feed.rules.flatMap { $0.domain_suffix ?? [] }).sorted()
            feedStatus = "更新于 " + Date().formatted(date: .omitted, time: .standard)
        } catch { guard started == revision else { return }; feedStatus = domains.isEmpty ? "规则读取失败" : "更新失败 · 显示上次结果" }
    }

    func editDomain(_ domain: String, remove: Bool) async -> Bool {
        guard !editing else { return false }
        guard current.user != nil else {
            actionError = "请先点击「账号设置」，保存代理账号和密码。"
            return false
        }
        editing = true
        revision += 1
        actionError = ""
        defer { editing = false }
        do {
            domains = try await Task.detached {
                let process = Process(), pipe = Pipe()
                process.executableURL = resources.appendingPathComponent("minbot-proxy")
                process.arguments = [remove ? "remove-domain" : "add-domain", domain]
                var env = ProcessInfo.processInfo.environment
                env["MINBOT_DOMAINS_JSON"] = "1"
                process.environment = env
                process.standardOutput = pipe
                process.standardError = pipe
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    let detail = String(decoding: data.prefix(500), as: UTF8.self)
                    throw NSError(domain: "Proxy", code: Int(process.terminationStatus),
                                  userInfo: [NSLocalizedDescriptionKey: detail])
                }
                return try JSONDecoder().decode([String].self, from: data).sorted()
            }.value
            feedStatus = remove ? "已删除域名" : "已添加域名"
            return true
        } catch {
            actionError = error.localizedDescription
            return false
        }
    }

    func sample() async {
        let value: Snapshot? = await Task.detached {
            let task = Process(), pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            task.arguments = [resources.appendingPathComponent("snapshot.py").path]
            task.standardOutput = pipe
            do {
                try task.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                return try JSONDecoder().decode(Snapshot.self, from: data)
            } catch { return nil }
        }.value
        let now = ProcessInfo.processInfo.systemUptime
        let next = value ?? Snapshot(status: "状态读取失败")
        speed = ["—", "—"]
        if next.pid == current.pid, next.interface == current.interface, let before = previousTime,
           let a = next.up, let b = current.up, let c = next.down, let d = current.down,
           a >= b, c >= d, now > before {
            speed = [a-b,c-d].map { ByteCountFormatter.string(fromByteCount: Int64(Double($0)/(now-before)), countStyle: .file) + "/s" }
        }
        current = next
        previousTime = now
    }

    func command(_ name: String) {
        let url = resources.appendingPathComponent(name + ".command")
        if !NSWorkspace.shared.open(url) { actionError = "无法打开终端操作窗口" }
    }
}

struct Panel: View {
    @StateObject private var monitor = Monitor()
    @State private var details = false
    @State private var chosenMode = "selective"
    private let accent = Color.indigo
    @State private var search = ""
    @State private var selected: String?
    @State private var adding = false
    @State private var removing = false
    @State private var draft = ""
    private var displayedNode: String? {
        monitor.current.pid == nil ? monitor.endpoint.node : monitor.current.node
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Image(nsImage: NSImage(contentsOf: resources.appendingPathComponent("ProxyMark.png"))!)
                    .resizable().interpolation(.high).scaledToFit().frame(width: 56, height: 56)
                    .accessibilityLabel("敏矩阵代理")
                VStack(alignment: .leading) {
                    Text("Selective Proxy").font(.title.bold())
                    Text(monitor.current.pid == nil ? "配置节点  " + monitor.endpoint.node : "当前节点  " + (monitor.current.node ?? "旧版服务未提供")).font(.system(.body, design: .monospaced))
                    if displayedNode == "142.11.254.133" {
                        Label("美国 · 加利福尼亚州 · 洛杉矶", systemImage: "mappin")
                            .font(.caption).foregroundStyle(.secondary)
                            .help("部署记录为洛杉矶。公网 IP 定位：美国 · 得克萨斯州 · 达拉斯")
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 8) {
                    HStack(spacing: 5) {
                        Circle().fill(monitor.current.pid == nil ? Color.secondary : Color.green).frame(width: 7, height: 7)
                        Text(monitor.current.pid == nil ? monitor.current.status : (monitor.current.mode == "global" ? "全局代理中" : "按需代理中"))
                    }.font(.callout.weight(.medium))
                    Button { monitor.command("configure") } label: {
                        Label("账号设置", systemImage: "person.crop.circle")
                    }.buttonStyle(.link)
                }
            }
            HStack(spacing: 10) {
                modeCard("selective", "按需代理", "指定网站和应用", "point.3.connected.trianglepath.dotted")
                modeCard("global", "全局代理", "公网 TCP 走代理", "globe")
            }
            .onChange(of: monitor.current.mode) { mode in
                if let mode { chosenMode = mode }
            }
            HStack(spacing: 10) {
                if monitor.current.pid == nil || monitor.current.mode != chosenMode {
                    Button { monitor.command(chosenMode) } label: {
                        Label(monitor.current.pid == nil ? "连接代理" : "切换模式",
                              systemImage: monitor.current.pid == nil ? "power" : "arrow.left.arrow.right")
                            .font(.body.weight(.semibold)).padding(.horizontal, 12)
                    }.buttonStyle(.borderedProminent).controlSize(.large).tint(accent)
                }
                if monitor.current.pid != nil {
                    Button { monitor.command("stop") } label: {
                        Label("断开连接", systemImage: "power")
                    }.controlSize(.large)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !monitor.actionError.isEmpty { Text(monitor.actionError).foregroundStyle(.red) }
            GroupBox {
                DisclosureGroup("连接详情", isExpanded: $details) {
                    VStack(alignment: .leading) {
                    HStack {
                        metric("Mac 用户", NSUserName())
                        metric("代理账号", monitor.current.user ?? "未配置")
                        metric("TUN 上传", monitor.speed[0])
                        metric("TUN 下载", monitor.speed[1])
                        metric("网络接口", monitor.current.interface ?? "—")
                    }.padding(.vertical, 8)
                    Text("全局模式下，公网 TCP 走代理，局域网直连。公网 UDP 默认直连，对方可见本地网络的出口 IP。").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(5)
            }
            HStack {
                Text("代理网站列表").font(.headline)
                Text(String(monitor.domains.count)).foregroundStyle(.secondary)
                Spacer()
                Text(monitor.feedStatus).font(.caption).foregroundStyle(.secondary)
                Button { Task { await monitor.refreshRules() } } label: { Image(systemName: "arrow.clockwise") }.help("刷新规则")
            }
            HStack {
                TextField("搜索网站", text: $search).textFieldStyle(.roundedBorder)
                Button { draft = ""; adding = true } label: { Label("添加网站", systemImage: "plus") }
                Button { removing = true } label: { Label("移除", systemImage: "minus") }
                    .disabled(selected == nil || !monitor.domains.contains(selected ?? "") || monitor.domains.count <= 1)
            }.disabled(monitor.editing)
            .onChange(of: search) { _ in selected = nil }
            .alert("添加到共享代理列表", isPresented: $adding) {
                TextField("example.com", text: $draft)
                Button("取消", role: .cancel) {}
                Button("添加") { let domain = draft; Task { _ = await monitor.editDomain(domain, remove: false) } }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .alert("从共享代理列表移除网站？", isPresented: $removing, presenting: selected) { domain in
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) { Task { if await monitor.editDomain(domain, remove: true) { selected = nil } } }
            } message: { domain in Text(domain) }
            List(monitor.domains.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self, selection: $selected) {
                Text($0).font(.system(.body, design: .monospaced)).tag($0)
            }.listStyle(.inset)
        }.padding(22).frame(minWidth: 560,minHeight: 480)
        .task { while !Task.isCancelled { await monitor.sample(); try? await Task.sleep(nanoseconds: 2_000_000_000) } }
        .task { while !Task.isCancelled { await monitor.refreshRules(); try? await Task.sleep(nanoseconds: 30_000_000_000) } }
    }
    private func modeCard(_ mode: String, _ title: String, _ subtitle: String, _ symbol: String) -> some View {
        let active = chosenMode == mode
        return Button { chosenMode = mode } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 21, weight: .medium))
                    .frame(width: 38, height: 38).foregroundStyle(active ? accent : .secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(active ? accent : Color.secondary.opacity(0.5))
            }.padding(11).frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 12).fill(active ? accent.opacity(0.09) : Color.secondary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(active ? accent : Color.secondary.opacity(0.2)))
                .contentShape(RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(active ? "已选择" : "未选择")
    }

    func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.body, design: .monospaced)).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
@main struct ProxyApp: App {
    var body: some Scene { WindowGroup("Selective Proxy") { Panel() }.defaultSize(width: 620,height: 580) }
}
