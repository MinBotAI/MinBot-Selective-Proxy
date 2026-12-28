import SwiftUI
import AppKit
import Security

private let resources = Bundle.main.resourceURL!
struct Endpoint: Decodable { let node: String }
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
@MainActor final class Monitor: ObservableObject {
    @Published var current = Snapshot()
    @Published var domains = [String]()
    @Published var feedStatus = "读取中"
    @Published var speed = ["—", "—"]
    @Published var actionError = ""
    @Published var connecting = false
    let endpoint = try! JSONDecoder().decode(Endpoint.self, from: Data(contentsOf: resources.appendingPathComponent("endpoint.json")))
    private var previousTime: TimeInterval?
    @Published var editing = false
    private var revision = 0
    @Published private(set) var canManage = false
    @Published private(set) var accountRevision = 0

    func resetAccount(_ username: String?) {
        revision += 1
        canManage = false
        domains = []
        actionError = ""
        current.user = username
        accountRevision += 1
    }

    private func requestDomains(_ arguments: [String]) async throws -> [String] {
        try await Task.detached {
            let process = Process(), pipe = Pipe()
            process.executableURL = resources.appendingPathComponent("minbot-proxy")
            process.arguments = arguments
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
    }

    func refreshRules() async {
        guard !editing, let user = current.user, ["LQQ", "michelle"].contains(user) else { return }
        let started = revision
        do {
            let result = try await requestDomains(["list-domains"])
            guard started == revision else { return }
            domains = result
            canManage = true
            feedStatus = "更新于 " + Date().formatted(date: .omitted, time: .standard)
        } catch {
            guard started == revision else { return }
            canManage = false
            domains = []
            actionError = "无法验证网站管理权限"
        }
    }

    func apply(additions: [String], removals: [String]) async -> Bool {
        guard canManage, !editing else { return false }
        editing = true
        revision += 1
        let started = revision
        actionError = ""
        defer { editing = false }
        let changes = additions.map { ($0, false) } + removals.map { ($0, true) }
        for (index, change) in changes.enumerated() {
            let (domain, remove) = change
            feedStatus = "正在更新 " + String(index + 1) + " / " + String(changes.count)
            do {
                if remove && domains.contains(domain) && domains.count <= 1 {
                    throw NSError(domain: "Proxy", code: 1, userInfo: [NSLocalizedDescriptionKey: "列表至少保留一个网站"])
                }
                let result = try await requestDomains([remove ? "remove-domain" : "add-domain", domain])
                guard started == revision else { return false }
                domains = result
            } catch {
                guard started == revision else { return false }
                actionError = "已确认 " + String(index) + " 项，停在 " + domain + "：" + error.localizedDescription
                feedStatus = "更新中断"
                return false
            }
        }
        feedStatus = "已更新 " + String(changes.count) + " 项"
        return true
    }

    func sample() async {
        let account = accountRevision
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
        guard account == accountRevision else { return }
        if next.user != current.user { resetAccount(next.user) }
        current = next
        previousTime = now
    }

    func command(_ arguments: [String]) {
        guard !connecting else { return }
        connecting = true
        actionError = ""
        Task {
            defer { connecting = false }
            do {
                try await Task.detached {
                    let process = Process(), pipe = Pipe()
                    process.executableURL = resources.appendingPathComponent("minbot-proxy")
                    process.arguments = arguments
                    var env = ProcessInfo.processInfo.environment
                    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
                    env["MINBOT_GUI_AUTH"] = "1"
                    process.environment = env
                    process.standardInput = FileHandle.nullDevice
                    process.standardOutput = pipe
                    process.standardError = pipe
                    try process.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    if process.terminationStatus != 0 {
                        let detail = String(decoding: data.suffix(1000), as: UTF8.self)
                        if detail.contains("(-128)") { throw CancellationError() }
                        throw NSError(domain: "Proxy", code: Int(process.terminationStatus),
                                      userInfo: [NSLocalizedDescriptionKey: detail])
                    }
                }.value
            } catch is CancellationError {
                // Closing the authorization sheet leaves the current service alone.
            } catch { actionError = error.localizedDescription }
            await sample()
        }
    }
}

struct Panel: View {
    @StateObject private var monitor = Monitor()
    @State private var details = false
    @State private var chosenMode = "selective"
    private let accent = Color.indigo
    @State private var managing = false
    @State private var accountSettings = false
    @State private var connectAfterSaving: String?
    private var displayedNode: String? {
        monitor.current.pid == nil ? monitor.endpoint.node : monitor.current.node
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(nsImage: NSImage(contentsOf: resources.appendingPathComponent("ProxyMark.png"))!)
                        .resizable().scaledToFit().frame(width: 40, height: 40).accessibilityHidden(true)
                    Text("Selective Proxy").font(.system(size: 22, weight: .semibold))
                    Spacer()
                    Button { connectAfterSaving = nil; accountSettings = true } label: {
                        Label("账号设置", systemImage: "person.crop.circle")
                    }.buttonStyle(.link).disabled(monitor.connecting)
                }.padding(.horizontal, 24).padding(.vertical, 12)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if geometry.size.width >= 850 {
                            HStack(alignment: .top, spacing: 20) {
                                nodeCard.frame(maxWidth: .infinity)
                                modes.frame(maxWidth: .infinity)
                            }
                        } else {
                            nodeCard
                            modes
                        }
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
                    Link("打开美国 Google", destination: URL(string: "https://www.google.com/ncr")!)
                    Text("全局模式下，公网 TCP 走代理，局域网直连。公网 UDP/443 会回退到 TCP，其他公网 UDP 直连，对方可见本地网络的出口 IP。").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(5)
            }
                    }.padding(.horizontal, 24).padding(.vertical, 18)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            if monitor.canManage {
                Divider()
                HStack(spacing: 12) {
                    Image(systemName: "globe").font(.title2).foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("代理网站列表").font(.headline)
                        Text("共 " + String(monitor.domains.count) + " 个网站 · " + monitor.feedStatus)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { managing = true } label: { Label("管理网站", systemImage: "list.bullet") }
                }.padding(.horizontal, 24).padding(.vertical, 12)
            }
            }
        }.frame(minWidth: 560, minHeight: 400)
        .sheet(isPresented: $accountSettings) {
            AccountSettings(user: monitor.current.user ?? "") { username in
                monitor.resetAccount(username)
                if let mode = connectAfterSaving { monitor.command(["enable", mode]) }
            }
        }
        .sheet(isPresented: $managing) {
            if monitor.canManage { WebsiteManager(monitor: monitor) }
        }
        .onChange(of: monitor.canManage) { if !$0 { managing = false } }
        .task { while !Task.isCancelled { await monitor.sample(); try? await Task.sleep(nanoseconds: 2_000_000_000) } }
        .task(id: monitor.accountRevision) { while !Task.isCancelled { await monitor.refreshRules(); try? await Task.sleep(nanoseconds: 30_000_000_000) } }
    }
    private var nodeCard: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(monitor.current.pid == nil ? "配置节点" : "当前节点")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Circle().fill(monitor.current.pid == nil ? Color.secondary : .green)
                        .frame(width: 6, height: 6)
                    Text(monitor.current.pid == nil ? monitor.current.status :
                            (monitor.current.mode == "global" ? "全局代理中" : "按需代理中"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(displayedNode ?? "旧版服务未提供").font(.system(size: 22, weight: .medium, design: .monospaced))
                if displayedNode == "142.11.254.133" {
                    HStack(spacing: 6) {
                        Text("🇺🇸").font(.title3).accessibilityHidden(true)
                        Text("美国 · 加利福尼亚州 · 洛杉矶").font(.callout)
                    }.help("部署记录为洛杉矶。公网 IP 定位：美国 · 得克萨斯州 · 达拉斯")
                }
            }
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                connectionActions
                VStack(alignment: .trailing) { actionButtons }
            }
        }.padding(16)
            .background(RoundedRectangle(cornerRadius: 12).fill(accent.opacity(0.055)))
    }

    private var connectionActions: some View { HStack(spacing: 6) { actionButtons } }

    @ViewBuilder private var actionButtons: some View {
                if monitor.connecting {
                    ProgressView().controlSize(.small).accessibilityLabel("正在更改连接")
                } else if monitor.current.pid == nil || monitor.current.mode != chosenMode {
                    Button {
                        if monitor.current.user == nil {
                            connectAfterSaving = chosenMode
                            accountSettings = true
                        } else { monitor.command(["enable", chosenMode]) }
                    } label: {
                        Label(monitor.current.pid == nil ? "连接代理" : "切换模式",
                              systemImage: monitor.current.pid == nil ? "power" : "arrow.left.arrow.right")
                            .font(.body.weight(.semibold)).padding(.horizontal, 12)
                    }.buttonStyle(.borderedProminent).controlSize(.large).tint(accent)
                }
                if monitor.current.pid != nil && !monitor.connecting {
                    Button { monitor.command(["disable"]) } label: {
                        Label("断开连接", systemImage: "power")
                    }.controlSize(.large)
                }
    }

    private var modes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("代理模式").font(.headline)
            HStack(spacing: 10) {
                modeCard("selective", "按需代理", "指定应用和 IP", "point.3.connected.trianglepath.dotted")
                modeCard("global", "全局代理", "公网 TCP 走代理", "globe")
            }
        }.onChange(of: monitor.current.mode) { mode in
            if let mode { chosenMode = mode }
        }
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
private struct AccountSettings: View {
    @Environment(\.dismiss) private var dismiss
    @State var user: String
    @State private var password = ""
    @State private var error = ""
    var onSave: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("代理账号").font(.headline)
            TextField("用户名", text: $user)
            SecureField("代理密码", text: $password)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            }
        }.padding(20).frame(width: 320).textFieldStyle(.roundedBorder)
    }

    private func save() {
        let username = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "ai.minbot.selective-proxy",
                                    kSecAttrAccount as String: username]
        let attrs: [String: Any] = [kSecValueData as String: Data(password.utf8),
                                    kSecAttrLabel as String: "MinBot Selective Proxy"]
        var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            // The CLI reads this same login-keychain item with /usr/bin/security.
            var reader: SecTrustedApplication?
            var creator: SecTrustedApplication?
            var access: SecAccess?
            status = SecTrustedApplicationCreateFromPath("/usr/bin/security", &reader)
            if status == errSecSuccess { status = SecTrustedApplicationCreateFromPath(nil, &creator) }
            if let reader, let creator, status == errSecSuccess {
                status = SecAccessCreate("MinBot Selective Proxy" as CFString, [reader, creator] as CFArray, &access)
            }
            if let access, status == errSecSuccess {
                var item = query.merging(attrs) { _, value in value }
                item[kSecAttrAccess as String] = access
                status = SecItemAdd(item as CFDictionary, nil)
            }
        }
        guard status == errSecSuccess else {
            error = SecCopyErrorMessageString(status, nil) as String? ?? "钥匙串保存失败"
            return
        }
        do {
            let fm = FileManager.default
            let base = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
                ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".config")
            let dir = base.appendingPathComponent("minbot-selective-proxy")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = dir.appendingPathComponent("username")
            try (username + "\n").write(to: file, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            password = ""
            dismiss()
            onSave(username)
        } catch { self.error = error.localizedDescription }
    }
}

private struct WebsiteManager: View {
    @ObservedObject var monitor: Monitor
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var selected: Set<String> = []
    @State private var originals: Set<String> = []
    @State private var draft = ""
    @State private var stage = Stage.browse
    @State private var deleting = false
    private enum Stage { case browse, edit, review }

    private var matches: [String] {
        monitor.domains.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }
    }
    private var entries: [String] {
        draft.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "，" }).map(String.init)
    }
    private var desired: Set<String> { Set(entries.compactMap(normalized)) }
    private var invalid: String? { entries.first { normalized($0) == nil } }
    private var additions: [String] { desired.subtracting(monitor.domains).sorted() }
    private var removals: [String] { originals.intersection(monitor.domains).subtracting(desired).sorted() }
    private var valid: Bool {
        invalid == nil && (!additions.isEmpty || !removals.isEmpty)
            && monitor.domains.count + additions.count > removals.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(stage == .browse ? "管理网站" : stage == .review ? "确认共享列表变更" :
                      (originals.isEmpty ? "添加网站" : "编辑所选网站"),
                      systemImage: stage == .browse ? "globe" : "square.and.pencil").font(.title2.bold())
                Spacer()
                if stage == .browse { Button("完成") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
            if stage == .browse { browser }
            if stage == .edit {
                Text("每行一个域名或网址").font(.callout).foregroundStyle(.secondary)
                TextEditor(text: $draft).font(.system(.body, design: .monospaced))
                    .accessibilityLabel("待编辑的网站")
                    .border(Color.secondary.opacity(0.3))
                if let bad = invalid { Text("无效网址：" + bad).foregroundStyle(.red) }
                else if !draft.isEmpty && additions.isEmpty && removals.isEmpty { Text("网站已在列表中").foregroundStyle(.secondary) }
                if monitor.domains.count + additions.count <= removals.count { Text("列表至少保留一个网站").foregroundStyle(.red) }
                HStack { Spacer(); Button("取消") { stage = .browse }
                    Button("预览更改") { stage = .review }.keyboardShortcut(.defaultAction).disabled(!valid)
                }
            }
            if stage == .review {
                List {
                    if !additions.isEmpty {
                        Section("添加 · " + String(additions.count)) {
                            ForEach(additions, id: \.self) { Text($0) }
                        }
                    }
                    if !removals.isEmpty {
                        Section("移除 · " + String(removals.count)) {
                            ForEach(removals, id: \.self) { Text($0) }
                        }
                    }
                }
                if monitor.editing { Text(monitor.feedStatus) }
                if !monitor.actionError.isEmpty { Text(monitor.actionError).foregroundStyle(.red).textSelection(.enabled) }
                HStack { Spacer(); Button("返回") { stage = deleting ? .browse : .edit }
                    Button("应用更改") {
                        let add = additions, remove = removals
                        Task {
                            if await monitor.apply(additions: add, removals: remove) {
                                selected.removeAll()
                                stage = .browse
                            }
                        }
                    }.buttonStyle(.borderedProminent).disabled(!valid)
                }
            }
        }.padding(22).frame(width: 540, height: 420)
            .disabled(monitor.editing).interactiveDismissDisabled(monitor.editing)
    }

    private var browser: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("搜索网站", text: $search).textFieldStyle(.roundedBorder).accessibilityLabel("搜索网站")
                Button { start([], remove: false) } label: { Label("添加", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
            }
            HStack {
                if selected.isEmpty { Text("共 " + String(matches.count) + " 项").foregroundStyle(.secondary) }
                else {
                    Text("已选 " + String(selected.count) + " 项")
                    Button("编辑") { start(selected, remove: false) }
                    Button("移除") { start(selected, remove: true) }
                        .disabled(selected.count >= monitor.domains.count)
                }
                Spacer()
                Button("全选结果") { selected = Set(matches) }.disabled(matches.isEmpty)
                if !selected.isEmpty { Button("取消选择") { selected.removeAll() } }
            }.controlSize(.small)
            List(matches, id: \.self) { domain in
                Toggle(domain, isOn: Binding(get: { selected.contains(domain) }, set: { checked in
                    if checked { selected.insert(domain) } else { selected.remove(domain) }
                })).toggleStyle(.checkbox)
            }.overlay { if matches.isEmpty { Text(search.isEmpty ? monitor.feedStatus : "没有匹配的网站").foregroundStyle(.secondary) } }
        }.onChange(of: search) { _ in selected.removeAll() }
            .onChange(of: monitor.domains) { list in selected.formIntersection(list) }
    }

    private func start(_ targets: Set<String>, remove: Bool) {
        originals = targets
        deleting = remove
        draft = remove ? "" : targets.sorted().joined(separator: "\n")
        monitor.actionError = ""
        stage = remove ? .review : .edit
    }

    private func normalized(_ draft: String) -> String? {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = value.contains("://") ? value : "https://" + value
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()),
              url.user == nil, url.password == nil, let host = url.host?.lowercased() else { return nil }
        var domain = host.hasPrefix("*.") ? String(host.dropFirst(2)) : host
        if domain.hasSuffix(".") { domain.removeLast() }
        let labels = domain.components(separatedBy: ".")
        guard domain.utf8.count <= 253, labels.allSatisfy({
            $0.range(of: #"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#, options: .regularExpression) != nil
        }) else { return nil }
        return domain
    }

}
@main struct ProxyApp: App {
    var body: some Scene { WindowGroup("Selective Proxy") { Panel() }.defaultSize(width: 650, height: 430) }
}
