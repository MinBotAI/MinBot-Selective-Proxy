import SwiftUI
import AppKit
import Security

private let resources = Bundle.main.resourceURL!
struct Endpoint: Decodable { let node: String; let port: Int? }
struct Snapshot: Decodable {
    var status = "读取中"
    var user: String?
    var node: String?
    var mode: String?
    var pid: String?
    var interface: String?
    var uptime: String?
    var connections: Int?
    var opening: Int?
    var mtu: String?
    var primaryInterface: String?
    var dnsServers: [String]?
    var up: Int64?
    var down: Int64?
}
@MainActor final class Monitor: ObservableObject {
    private(set) static var activeChanges = 0
    @Published var current = Snapshot()
    @Published var domains = [String]()
    @Published var feedStatus = "读取中"
    @Published private(set) var traffic = Traffic()
    @Published var actionError = ""
    @Published private(set) var pendingAction: String?
    var connecting: Bool { pendingAction != nil }
    let endpoint = try! JSONDecoder().decode(Endpoint.self, from: Data(contentsOf: resources.appendingPathComponent("endpoint.json")))
    private var sampleID = 0
    @Published var editing = false
    private var revision = 0
    @Published private(set) var accountRevision = 0
    @Published private var authorizedUser: String?
    @Published var domainError = ""
    var canManage: Bool { authorizedUser != nil && authorizedUser == current.user }

    func drawerVisible(_ visible: Bool) {
        Self.activeChanges += visible ? 1 : -1
    }

    func resetAccount(_ username: String?) {
        revision += 1
        authorizedUser = nil
        domains = []
        domainError = ""
        actionError = ""
        current.user = username
        accountRevision += 1
    }

    func accountSaved(_ username: String, requestedMode: String?, fallbackMode: String) {
        let runningMode = current.pid == nil ? nil : (current.mode ?? fallbackMode)
        resetAccount(username)
        if let mode = runningMode ?? requestedMode {
            command(["enable", mode], applyingAccount: true)
        }
    }

    private func requestDomains(_ arguments: [String]) async throws -> [String] {
        try await Task.detached {
            let process = Process(), pipe = Pipe()
            process.executableURL = resources.appendingPathComponent("minbot-proxy")
            process.arguments = arguments
            var env = ProcessInfo.processInfo.environment
            env["MINBOT_DOMAINS_JSON"] = "1"
            env["MINBOT_GUI_AUTH"] = "1"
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
        guard !editing else { return }
        await verifyAccess()
    }

    private func verifyAccess() async {
        guard let user = current.user, ["LQQ", "michelle"].contains(user) else {
            authorizedUser = nil
            domains = []
            domainError = ""
            return
        }
        let started = revision
        do {
            let result = try await requestDomains(["list-domains"])
            guard started == revision, current.user == user else { return }
            domains = result
            authorizedUser = user
            feedStatus = "上次更新 " + Date().formatted(date: .omitted, time: .shortened)
        } catch {
            guard started == revision, current.user == user else { return }
            authorizedUser = nil
            domains = []
            domainError = ""
        }
    }

    func apply(additions: [String], removals: [String]) async -> Bool {
        guard canManage, !editing else { return false }
        Self.activeChanges += 1
        editing = true
        revision += 1
        let started = revision
        actionError = ""
        defer { editing = false; Self.activeChanges -= 1 }
        domainError = ""
        let changes = additions.map { ($0, false) } + removals.map { ($0, true) }
        for (index, change) in changes.enumerated() {
            let (domain, remove) = change
            feedStatus = "正在更新 " + String(index + 1) + " / " + String(changes.count)
            do {
                if remove && domains.contains(domain) && domains.count <= 1 {
                    throw NSError(domain: "Proxy", code: 1, userInfo: [NSLocalizedDescriptionKey: "请至少保留一个网站"])
                }
                let result = try await requestDomains([remove ? "remove-domain" : "add-domain", domain])
                guard started == revision else { return false }
                domains = result
            } catch {
                guard started == revision else { return false }
                domainError = "未能更新 \(domain)，请检查列表后重试。"
                await verifyAccess()
                return false
            }
        }
        feedStatus = "已更新 " + String(changes.count) + " 项"
        return true
    }

    func sample() async {
        let account = accountRevision
        sampleID += 1
        let id = sampleID, target = endpoint
        var next = await Task.detached { readSnapshot(endpoint: target) }.value
        guard account == accountRevision, id == sampleID, !Task.isCancelled else { return }
        // A slow status read can finish after a newer counter sample.
        if let name = next.interface, next.pid == current.pid, name == current.interface,
           next.mode == current.mode, next.node == current.node, !connecting,
           tunnelCounters(name) != nil {
            next.up = current.up
            next.down = current.down
        } else {
            traffic.record(next, at: ProcessInfo.processInfo.systemUptime)
        }
        if next.user != current.user { resetAccount(next.user) }
        current = next
    }

    func sampleTraffic() {
        guard !connecting, let name = current.interface, let totals = tunnelCounters(name) else { return }
        var next = current
        next.up = totals.up
        next.down = totals.down
        traffic.record(next, at: ProcessInfo.processInfo.systemUptime)
        current = next
    }

    func command(_ arguments: [String], applyingAccount: Bool = false) {
        guard !connecting else { return }
        Self.activeChanges += 1
        sampleID += 1
        pendingAction = arguments.first
        actionError = ""
        Task {
            defer { pendingAction = nil; Self.activeChanges -= 1 }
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
                if applyingAccount { actionError = "已取消授权，账号已保存但尚未应用。请重新连接。" }
            } catch {
                actionError = applyingAccount ? "账号已保存，连接失败。请检查账号后重试。" : error.localizedDescription
            }
            await sample()
        }
    }
}

private enum AppAppearance: String, CaseIterable {
    case light, system, dark

    var title: String {
        switch self {
        case .light: return "浅色"
        case .dark: return "深色"
        case .system: return "跟随系统"
        }
    }

    var symbol: String {
        switch self {
        case .light: return "sun.max"
        case .system: return "desktopcomputer"
        case .dark: return "moon"
        }
    }

    @MainActor func apply() {
        switch self {
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .system: NSApp.appearance = nil
        }
    }
}

struct Panel: View {
    var checkForUpdates: (() -> Void)?
    @State private var hoveringPower = false
    @AppStorage("Wayline.appearance") private var appearance = AppAppearance.system
    @StateObject private var monitor = Monitor()
    @State private var details = false
    @State private var visibleAction: String?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var chosenMode = "selective"
    @Environment(\.colorScheme) private var scheme
    private var accent: Color { TrafficPalette(scheme).incoming }
    @State private var managing = false
    @State private var showSettings = false
    @State private var connectAfterSaving: String?
    private var drawerAnimation: Animation? {
        reduced ? nil : .spring(response: 0.36, dampingFraction: 0.92)
    }

    private func closeDrawer() {
        guard !monitor.editing else { return }
        withAnimation(drawerAnimation) { managing = false }
    }

    private var displayedNode: String? {
        monitor.current.pid == nil ? monitor.endpoint.node : monitor.current.node
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { size in
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            nodeCard
                            TrafficChart(snapshot: monitor.current, traffic: monitor.traffic, plotHeight: max(112, min(280, size.size.height - 320)))
                            if !monitor.actionError.isEmpty {
                                Label(monitor.actionError, systemImage: "exclamationmark.triangle")
                            }
                            VStack(spacing: 0) {
                                Button {
                                    withAnimation(reduced ? nil : .easeInOut(duration: 0.22)) {
                                        details.toggle()
                                    }
                                } label: {
                                    HStack {
                                        Label("连接详情", systemImage: "info.circle")
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .rotationEffect(.degrees(details ? 90 : 0))
                                            .foregroundStyle(.secondary)
                                    }
                                }.buttonStyle(PanelRowStyle())
                                    .accessibilityValue(details ? "已展开" : "已收起")
                                if details {
                                    ConnectionDetails(snapshot: monitor.current, endpoint: monitor.endpoint)
                                        .transition(.opacity)
                                        .id("diagnostics")
                                        .task {
                                            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                                            withAnimation(reduced ? nil : .easeInOut(duration: 0.25)) {
                                                proxy.scrollTo("diagnostics", anchor: .bottom)
                                            }
                                        }
                                }
                            }.background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
                        }.padding(.horizontal, 24).padding(.vertical, 18)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }
            if monitor.canManage {
                Divider()
                Button {
                    guard monitor.canManage else { return }
                    withAnimation(drawerAnimation) { managing = true }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "globe").font(.title2).foregroundStyle(accent)
                        Text("代理网站").font(.headline)
                        Text(String(monitor.domains.count)).monospacedDigit().foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.up").foregroundStyle(.secondary)
                    }
                }.buttonStyle(PanelRowStyle())
                    .accessibilityLabel("管理代理网站")
                    .accessibilityValue("共 \(monitor.domains.count) 个网站")
                    .help(monitor.feedStatus)
                    .padding(.horizontal, 10).padding(.vertical, 3)
            }
        }.frame(minWidth: 600, minHeight: 550)
        .disabled(managing)
        .accessibilityHidden(managing)
        .overlay(alignment: .bottom) {
            if monitor.canManage && managing {
                Color.black.opacity(0.16).transition(.opacity)
                WebsiteManager(monitor: monitor, close: closeDrawer)
                    .transition(reduced ? .opacity : .move(edge: .bottom))
            }
        }
        .clipped()
        .toolbar {
            ToolbarItem(placement: .navigation) {
                WaylineLogo(connected: monitor.current.interface != nil && !monitor.connecting)
                    .frame(width: 34, height: 34).accessibilityHidden(true)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { connectAfterSaving = nil; showSettings = true } label: {
                    Image(systemName: "gearshape").font(.title2)
                }.help("设置").accessibilityLabel("设置").keyboardShortcut(",", modifiers: .command)
                    .disabled(managing || monitor.connecting)
            }
        }
        .onAppear { appearance.apply() }
        .onChange(of: appearance) { $0.apply() }
        .sheet(isPresented: $showSettings) {
            SettingsMenu(appearance: $appearance, savedUser: monitor.current.user ?? "",
                         connectOnSave: connectAfterSaving != nil, connected: monitor.current.pid != nil,
                         checkForUpdates: checkForUpdates) { username in
                monitor.accountSaved(username, requestedMode: connectAfterSaving, fallbackMode: chosenMode)
                connectAfterSaving = nil
            }
        }
        .onChange(of: monitor.canManage) { if !$0 { managing = false } }
        .task {
            let clock = ContinuousClock()
            while !Task.isCancelled {
                let deadline = clock.now.advanced(by: .seconds(2))
                if !monitor.connecting { await monitor.sample() }
                try? await clock.sleep(until: deadline, tolerance: .milliseconds(8))
            }
        }
        .task(id: monitor.current.interface) {
            guard monitor.current.interface != nil else { return }
            let clock = ContinuousClock()
            while !Task.isCancelled {
                do { try await clock.sleep(for: .seconds(Traffic.interval), tolerance: .milliseconds(3)) }
                catch { return }
                monitor.sampleTraffic()
            }
        }
        .task(id: monitor.accountRevision) { while !Task.isCancelled { await monitor.refreshRules(); try? await Task.sleep(nanoseconds: 30_000_000_000) } }
    }
    private var nodeCard: some View {
        Grid(horizontalSpacing: 20, verticalSpacing: 10) {
            GridRow {
                Button {
                    if monitor.current.pid != nil { monitor.command(["disable"]) }
                    else { connect(chosenMode) }
                } label: {
                    TunnelStatus(snapshot: monitor.current, pending: monitor.connecting ? visibleAction : nil,
                                 hovering: hoveringPower && !monitor.connecting)
                }.buttonStyle(PowerStyle(hovering: $hoveringPower))
                    .disabled(monitor.connecting || monitor.current.status == "读取中")
                    .accessibilityHint(monitor.current.pid == nil ? "连接" : "断开连接")
                RouteView(snapshot: monitor.current, node: displayedNode,
                          running: monitor.pendingAction.map { $0 == "enable" } ?? (monitor.current.interface != nil))
                    .frame(height: 66)
            }
            GridRow {
                modeSwitch
            }
        }.padding(.horizontal, 16)
            .task(id: monitor.pendingAction) {
                // Avoid flashing the ring for changes that finish within a few frames.
                if monitor.pendingAction != nil {
                    do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                }
                visibleAction = monitor.pendingAction
            }
    }

    private var activeMode: String {
        monitor.connecting ? chosenMode : (monitor.current.mode ?? chosenMode)
    }

    private var modeBinding: Binding<Bool> {
        Binding(get: { activeMode == "global" }, set: { global in
            let mode = global ? "global" : "selective"
            guard !monitor.connecting, mode != activeMode else { return }
            chosenMode = mode
            if monitor.current.pid != nil { connect(mode) }
        })
    }

    private func connect(_ mode: String) {
        if monitor.current.user == nil {
            connectAfterSaving = mode
            showSettings = true
        } else {
            monitor.command(["enable", mode])
        }
    }

    private var modeSwitch: some View {
        Toggle("全局模式", isOn: modeBinding)
            .toggleStyle(.switch).controlSize(.mini).tint(accent)
            .font(.system(size: 11, weight: .medium))
            .fixedSize()
            .accessibilityLabel("全局模式")
            .help("关闭后按需代理，开启后代理所有公网 TCP 连接。")
            .disabled(monitor.connecting || monitor.current.status == "读取中")
            .onChange(of: monitor.current.mode) { mode in
                if let mode { chosenMode = mode }
            }
            .onChange(of: monitor.connecting) { busy in
                if !busy, let mode = monitor.current.mode { chosenMode = mode }
            }
    }

}

private struct PanelRowStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .background(Color.primary.opacity(configuration.isPressed ? 0.09 : hovering ? 0.055 : 0),
                        in: RoundedRectangle(cornerRadius: 10))
            .onHover { hovering = $0 }
    }
}

private struct ConnectionDetails: View {
    let snapshot: Snapshot
    let endpoint: Endpoint
    @State private var copied = false

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    private var mode: String {
        switch snapshot.mode {
        case "global": return "全局模式"
        case "selective": return "按需模式"
        default: return "—"
        }
    }

    private var node: String {
        let address = snapshot.pid == nil ? endpoint.node : snapshot.node
        guard let address else { return "未知" }
        if address == endpoint.node, let port = endpoint.port { return "\(address):\(port)" }
        return address
    }

    private var tunnel: String {
        guard let name = snapshot.interface else { return snapshot.pid == nil ? "未连接" : "正在建立" }
        return "\(name) · 172.19.0.1"
    }

    private var dns: String {
        guard let addresses = snapshot.dnsServers else { return "未知" }
        return addresses.isEmpty ? "未启用" : addresses.joined(separator: "、")
    }

    private var connections: String {
        guard let count = snapshot.connections else { return "—" }
        let pending = snapshot.opening ?? 0
        return pending > 0 ? "已建立 \(count) 条，正在连接 \(pending) 条" : "已建立 \(count) 条"
    }

    private var report: String {
        // Include only approved diagnostic fields. Never copy identities, raw
        // launchctl output, URLs visited, credentials or command error text.
        [
            "Wayline \(version) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "检查时间 \(Date().ISO8601Format())",
            "代理服务 \(snapshot.status) · \(mode) · \(snapshot.uptime ?? "—")",
            "节点 \(node) · TCP \(connections)",
            "主接口 \(snapshot.primaryInterface ?? "—") · 隧道 \(tunnel) · MTU \(snapshot.mtu ?? "—")",
            "分流 DNS \(dns)",
            "累计下载 \(snapshot.down.map(String.init) ?? "—") B · 上传 \(snapshot.up.map(String.init) ?? "—") B"
        ].joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                row("代理服务", snapshot.status, "模式", mode)
                row("运行时长", snapshot.uptime ?? "—", "应用版本", version)
                row("Mac 用户", NSUserName(), "代理账号", snapshot.user ?? "未设置")
                Divider()
                row(snapshot.pid == nil ? "默认节点" : "节点", node, "TCP 连接", connections)
                row("主接口", snapshot.primaryInterface ?? "—", "隧道接口", tunnel)
                row("分流 DNS", dns, "隧道 MTU", snapshot.mtu ?? "—")
            }.textSelection(.enabled)
            if snapshot.mode == "global" {
                Text("公网 TCP 走代理。除 UDP/443 外，公网 UDP 直连，可能暴露本机出口 IP。")
                    .font(.caption).foregroundStyle(.secondary)
                    .help("UDP/443 被阻止后，支持回退的应用会改用 TCP。")
            }
            HStack {
                Link("打开 Google", destination: URL(string: "https://www.google.com/ncr")!)
                Spacer()
                Button {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    copied = pasteboard.setString(report, forType: .string)
                } label: {
                    Label(copied ? "已复制" : "复制诊断信息", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(minWidth: 96)
                }.buttonStyle(.bordered).help("包含节点地址和网络状态，不含用户名、账号或密码。")
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(2))
                        copied = false
                    }
            }
        }.padding(.horizontal, 14).padding(.bottom, 14)
    }

    private func row(_ left: String, _ value: String, _ right: String, _ other: String) -> some View {
        GridRow {
            Text(left).foregroundStyle(.secondary)
            Text(value).frame(maxWidth: .infinity, alignment: .leading)
            Text(right).foregroundStyle(.secondary)
            Text(other).frame(maxWidth: .infinity, alignment: .leading)
        }.font(.system(size: 14)).monospacedDigit()
    }
}

private struct AppearancePicker: View {
    @Binding var selection: AppAppearance
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack {
            Label("显示模式", systemImage: "desktopcomputer").font(.system(size: 14))
            Spacer()
            HStack(spacing: 2) {
                ForEach(AppAppearance.allCases, id: \.self) { option in
                    let selected = selection == option
                    Button { selection = option } label: {
                        Image(systemName: option.symbol)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(selected ? Color.primary : Color.secondary)
                            .frame(width: 32, height: 26)
                            .background(Color.primary.opacity(selected ? 0.11 : 0),
                                        in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel(option.title).help(option.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(3)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
                .animation(reduced ? nil : .easeInOut(duration: 0.16), value: selection)
        }
    }
}

private struct SettingsMenu: View {
    @Binding var appearance: AppAppearance
    let savedUser: String
    let connectOnSave: Bool
    let connected: Bool
    let checkForUpdates: (() -> Void)?
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    private enum Field { case account, password, done }
    @FocusState private var focus: Field?
    @State private var user = ""
    @State private var password = ""
    @State private var revealed = false
    @State private var error = ""

    private var username: String { user.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !username.isEmpty && !password.isEmpty }
    private var editing: Bool { connectOnSave || username != savedUser || !password.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !connectOnSave { general }
            group("代理账号") { credentials }
            if !error.isEmpty {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if let copyright = Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String {
                    Text(copyright).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button(editing ? "取消" : "完成") { dismiss() }
                    .focused($focus, equals: .done).keyboardShortcut(.cancelAction)
                if editing {
                    Button(connected ? "保存并重连" : connectOnSave ? "保存并连接" : "保存") { save() }
                        .keyboardShortcut(.defaultAction).disabled(!canSave)
                }
            }.controlSize(.large).buttonStyle(.bordered).frame(height: 32)
        }.font(.system(size: 14)).frame(width: 360).padding(22)
            .onAppear {
                user = savedUser
                focus = connectOnSave ? .account : .done
            }
            .onChange(of: user) { _ in error = "" }
            .onChange(of: password) { value in
                error = ""
                if value.isEmpty { revealed = false }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                revealed = false
            }
    }

    private var general: some View {
        group("通用") {
            AppearancePicker(selection: $appearance)
                .padding(.horizontal, 14).frame(height: 48)
            Divider().padding(.leading, 44)
            Button {
                dismiss()
                checkForUpdates?()
            } label: {
                HStack {
                    Label("检查更新", systemImage: "arrow.down.circle")
                    Spacer()
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        Text(version).foregroundStyle(.secondary)
                    }
                }
            }.buttonStyle(PanelRowStyle()).disabled(checkForUpdates == nil || editing)
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0, content: content)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var credentials: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "person").frame(width: 20).foregroundStyle(.secondary)
                TextField("用户名", text: $user)
                    .textContentType(.username).focused($focus, equals: .account)
                    .onSubmit { focus = .password }
            }.frame(height: 44)
            Divider()
            HStack(spacing: 10) {
                Image(systemName: "lock").frame(width: 20).foregroundStyle(.secondary)
                Group {
                    if revealed { TextField("密码", text: $password) }
                    else { SecureField("密码", text: $password).textContentType(.password) }
                }.focused($focus, equals: .password).onSubmit { save() }
                Button {
                    revealed.toggle()
                    focus = .password
                } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel(revealed ? "隐藏密码" : "显示密码")
                    .help(revealed ? "隐藏密码" : "显示密码")
                    .disabled(password.isEmpty)
            }.frame(height: 44)
        }.font(.system(size: 15)).textFieldStyle(.plain).padding(.horizontal, 14)
    }

    private func save() {
        guard canSave else { return }
        revealed = false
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
            error = status == errSecUserCanceled ? "已取消钥匙串授权" : (SecCopyErrorMessageString(status, nil) as String? ?? "钥匙串保存失败")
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

private struct DomainRow: View {
    let domain: String
    let selected: Bool
    let select: () -> Void
    let edit: () -> Void
    let remove: (() -> Void)?
    let batch: Bool
    @State private var hovering = false
    @FocusState private var removeFocused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let showActions = enabled && (hovering || removeFocused)
        HStack(spacing: 0) {
            Button(action: batch ? select : edit) {
                HStack(spacing: 10) {
                    if batch {
                        Image(systemName: selected ? "checkmark.square.fill" : "square")
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    }
                    Text(domain).font(.system(size: 15)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if !batch {
                        Text("编辑").font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.accentColor).opacity(showActions ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                }.padding(.horizontal, 12).frame(height: 38).contentShape(Rectangle())
            }
            .accessibilityLabel(batch ? domain : "编辑 " + domain)
            .accessibilityValue(batch ? (selected ? "已选" : "未选") : "")
            if !batch, let remove {
                Button(action: remove) {
                    Image(systemName: "trash").font(.system(size: 14, weight: .medium))
                        .frame(width: 36, height: 38).contentShape(Rectangle())
                }
                .focused($removeFocused)
                .foregroundStyle(.secondary)
                .accessibilityLabel("移除 " + domain).help("移除域名")
                .opacity(showActions ? 1 : 0)
                .allowsHitTesting(showActions)
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .background(selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(showActions ? 0.055 : 0),
                    in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
        .animation(reduced ? nil : .easeOut(duration: 0.13), value: showActions)
    }
}

private struct WebsiteManager: View {
    @ObservedObject var monitor: Monitor
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @FocusState private var focus: Field?
    @GestureState private var drag: CGFloat = 0
    @State private var search = ""
    @State private var batch = false
    @State private var selected: Set<String> = []
    @State private var confirmation = ""
    @State private var operation: Operation?
    @State private var drafts: [Draft] = []
    @State private var originals: Set<String> = []
    @State private var submitting = false

    private enum Operation { case add, rename, remove }
    private enum Field: Hashable { case search, domain(String) }
    private struct Draft: Identifiable {
        let id: String
        var value: String
        init(_ domain: String = "") {
            id = domain.isEmpty ? UUID().uuidString : domain
            value = domain
        }
    }

    private var matches: [String] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? monitor.domains : monitor.domains.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private var desired: Set<String> { Set(drafts.compactMap { normalized($0.value) }) }
    private var additions: [String] { desired.subtracting(monitor.domains).sorted() }
    private var removals: [String] { originals.intersection(monitor.domains).subtracting(desired).sorted() }
    private var valid: Bool {
        if operation == .remove {
            return !removals.isEmpty && removals.count < monitor.domains.count
        }
        let names = desired
        guard !names.isEmpty, names.count == drafts.count,
              names.isDisjoint(with: Set(monitor.domains).subtracting(originals)) else { return false }
        return names != originals
    }

    @Environment(\.colorScheme) private var scheme
    private var removalColor: Color {
        scheme == .dark ? Color(red: 1, green: 0.55, blue: 0.52) : Color(red: 0.73, green: 0.12, blue: 0.14)
    }

    private var canDismiss: Bool { operation == nil && !batch && !submitting }
    private var header: some View {
        HStack(spacing: 10) {
            Text("代理网站").font(.system(size: 20, weight: .semibold))
            Text(search.isEmpty ? String(monitor.domains.count) : "\(matches.count) / \(monitor.domains.count)")
                .foregroundStyle(.secondary).monospacedDigit().help(monitor.feedStatus)
            if !confirmation.isEmpty { Text(confirmation).foregroundStyle(.secondary) }
            Spacer()
            Button(action: cancel) {
                Image(systemName: "chevron.down").frame(width: 28, height: 26)
            }.buttonStyle(.plain).disabled(!canDismiss).accessibilityLabel("收起网站列表")
                .keyboardShortcut(canDismiss ? .cancelAction : nil)
        }.padding(.top, 10)
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索域名", text: $search).textFieldStyle(.plain).focused($focus, equals: .search)
                if !search.isEmpty {
                    Button { search = ""; focus = .search } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel("清空搜索")
                }
            }.padding(.horizontal, 10).frame(height: 32)
                .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
                .disabled(operation != nil)
            if operation == .add || operation == .rename {
                Button("取消", action: cancel).keyboardShortcut(.cancelAction)
                Button("保存", action: save).buttonStyle(.borderedProminent)
                    .tint(.accentColor).disabled(!valid)
                    .help("更改会同步给使用此列表的所有人")
            } else if batch {
                Button("完成", action: cancel)
                    .keyboardShortcut(operation == nil ? .cancelAction : nil)
            } else {
                Button("多选") { batch = true }
                Button { start(.add) } label: {
                    Image(systemName: "plus").frame(width: 18)
                }.accessibilityLabel("添加域名").help("添加域名")
            }
        }.buttonStyle(.bordered).controlSize(.large)
            .disabled(operation == .remove)
    }

    private var removalActions: some View {
        HStack(spacing: 8) {
            Button(role: .destructive, action: save) {
                Text("确认移除").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(removalColor)
                    .padding(.horizontal, 14).frame(height: 28)
                    .background(Color.red.opacity(0.11), in: Capsule())
            }.buttonStyle(.plain).disabled(!valid)
            Button("取消", action: cancel).keyboardShortcut(.cancelAction)
        }.buttonStyle(.bordered).controlSize(.large).fixedSize()
    }

    private var drawer: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            toolbar
            domainList
            if submitting {
                ProgressView(monitor.feedStatus).controlSize(.small)
            } else {
                if !monitor.domainError.isEmpty {
                    Text(monitor.domainError).lineLimit(2).textSelection(.enabled)
                }
                if operation == .remove && batch {
                    HStack {
                        Text("从共享列表移除 \(removals.count) 个域名？").foregroundStyle(.secondary)
                        Spacer()
                        removalActions
                    }.frame(height: 32)
                } else if batch && operation == nil {
                    selectionBar
                }
            }
        }
        .font(.system(size: 15))
        .padding(.horizontal, 22).padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 20).fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.10), radius: 12, y: -3)
        }
        .overlay(alignment: .top) {
            Capsule().fill(.secondary.opacity(0.4)).frame(width: 38, height: 4)
                .frame(width: 180, height: 26).contentShape(Rectangle())
                .gesture(DragGesture().updating($drag) { value, state, _ in
                    if canDismiss { state = max(0, value.translation.height) }
                }.onEnded { value in
                    if canDismiss && value.predictedEndTranslation.height > 90 { close() }
                })
        }
    }

    var body: some View {
        drawer
            .offset(y: reduced ? 0 : drag)
            .padding(.top, 16)
            .overlay(alignment: .top) {
                Color.clear.frame(height: 16).contentShape(Rectangle())
                    .onTapGesture { if canDismiss { close() } }
            }
            .disabled(submitting || monitor.editing)
            .onAppear { monitor.drawerVisible(true); focus = .search; monitor.domainError = "" }
            .onDisappear { monitor.drawerVisible(false) }
            .onChange(of: search) { _ in selected.removeAll() }
            .task(id: confirmation) {
                guard !confirmation.isEmpty else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                confirmation = ""
            }
            .onChange(of: monitor.domains) { domains in
                selected.formIntersection(domains)
                if !submitting && !originals.isSubset(of: domains) {
                    cancel()
                    confirmation = "列表已更新，请重新选择"
                }
            }
    }

    private var domainList: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if operation == .add {
                        ForEach(drafts) { draft in
                            input(draft).id(draft.id)
                        }
                    }
                    ForEach(matches, id: \.self) { domain in
                        if operation == .rename, let draft = drafts.first(where: { $0.id == domain }) {
                            input(draft)
                        } else if operation == .remove && originals.contains(domain) {
                            HStack(spacing: 10) {
                                Image(systemName: "minus.circle.fill").foregroundStyle(removalColor)
                                    .accessibilityHidden(true)
                                Text(domain).lineLimit(1).truncationMode(.middle).help(domain)
                                    .accessibilityLabel("待移除 " + domain)
                                Spacer(minLength: 0)
                                if !batch { removalActions }
                            }.padding(.horizontal, 12).frame(height: 38)
                                .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                        } else {
                            DomainRow(domain: domain, selected: selected.contains(domain), select: {
                                if !selected.insert(domain).inserted { selected.remove(domain) }
                            }, edit: { start(.rename, targets: [domain]) },
                               remove: monitor.domains.count > 1 ? { start(.remove, targets: [domain]) } : nil,
                               batch: batch)
                                .disabled(operation != nil)
                        }
                    }
                }.padding(.trailing, 14)
            }
            .overlay {
                if matches.isEmpty && operation == nil {
                    Text(search.isEmpty ? "暂无网站" : "未找到网站").foregroundStyle(.secondary)
                }
            }
            .onChange(of: operation) { next in
                guard let draft = drafts.first else { return }
                if next == .add || batch { scroll.scrollTo(draft.id, anchor: .top) }
            }
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 12) {
            let all = !matches.isEmpty && selected.count == matches.count
            Button(all ? "取消全选" : search.isEmpty ? "全选" : "全选搜索结果") {
                selected = all ? [] : Set(matches)
            }.buttonStyle(.link).disabled(matches.isEmpty)
            Text("已选 \(selected.count) 个").monospacedDigit().foregroundStyle(.secondary)
            Spacer()
            Button("编辑") { start(.rename, targets: selected) }.disabled(selected.isEmpty)
            Button("移除") { start(.remove, targets: selected) }
                .disabled(selected.isEmpty || selected.count >= monitor.domains.count)
        }.buttonStyle(.bordered).controlSize(.large).frame(height: 32)
    }

    private func input(_ draft: Draft) -> some View {
        let name = normalized(draft.value)
        return HStack(spacing: 8) {
            TextField(operation == .add ? "域名或网址，可粘贴多行" : "域名或网址", text: Binding(
                get: { drafts.first(where: { $0.id == draft.id })?.value ?? "" },
                set: { update(draft.id, $0) }
            )).textFieldStyle(.plain).font(.system(size: 15))
                .focused($focus, equals: .domain(draft.id))
                .accessibilityLabel(operation == .add ? "添加域名" : "修改 " + draft.id)
                .onSubmit { save() }
                .onExitCommand(perform: cancel)
                .task(id: draft.id) {
                    // The clicked button must leave the responder chain before focusing the field.
                    await Task.yield()
                    guard !Task.isCancelled, draft.id == drafts.first?.id else { return }
                    focus = .domain(draft.id)
                }
            if !draft.value.isEmpty {
                Group {
                    if let name {
                        if monitor.domains.contains(name) && !originals.contains(name) {
                            Text("已存在")
                        } else if drafts.prefix(while: { $0.id != draft.id }).contains(where: { normalized($0.value) == name }) {
                            Text("重复")
                        } else if name != draft.value {
                            Text(name).lineLimit(1).truncationMode(.middle)
                        }
                    } else {
                        Text("域名无效")
                    }
                }.font(.system(size: 13)).foregroundStyle(.secondary)
            }
            if operation == .add && drafts.count > 1 {
                Button { drafts.removeAll { $0.id == draft.id } } label: {
                    Image(systemName: "minus.circle").frame(width: 24, height: 26)
                }.buttonStyle(.plain).accessibilityLabel("移除此行")
            }
        }.padding(.horizontal, 12).frame(height: 38)
            .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }

    private func update(_ id: String, _ text: String) {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        monitor.domainError = ""
        if operation == .add {
            let parts = text.split { $0.isWhitespace || $0 == "," || $0 == "，" }.map(String.init)
            drafts[index].value = parts.first ?? ""
            let extra = parts.dropFirst().map { value in
                var row = Draft()
                row.value = value
                return row
            }
            drafts.insert(contentsOf: extra, at: index + 1)
        } else {
            drafts[index].value = text
        }
    }

    private func start(_ next: Operation, targets: Set<String> = []) {
        originals = targets
        drafts = next == .add ? [Draft()] : next == .rename ? targets.sorted().map(Draft.init) : []
        monitor.domainError = ""
        confirmation = ""
        operation = next
    }

    private func cancel() {
        guard !submitting && !monitor.editing else { return }
        if canDismiss { close(); return }
        if operation == nil { batch = false; selected.removeAll() }
        operation = nil
        drafts = []
        originals = []
        monitor.domainError = ""
    }

    private func save() {
        guard operation != nil, valid, !submitting, !monitor.editing else { return }
        let add = additions, remove = removals
        submitting = true
        Task {
            let saved = await monitor.apply(additions: add, removals: remove)
            submitting = false
            if !saved && (!originals.isSubset(of: monitor.domains) || !Set(add).isDisjoint(with: monitor.domains)) {
                // A batch is applied one domain at a time. Discard stale drafts after partial success.
                let error = monitor.domainError
                cancel()
                monitor.domainError = error
            } else if saved {
                cancel()
                selected.removeAll()
                batch = false
                confirmation = "已保存"
            }
        }
    }

    private func normalized(_ draft: String) -> String? {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains(where: { $0.isWhitespace }) else { return nil }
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
    @StateObject private var updates = Updates()

    var body: some Scene {
        WindowGroup("Wayline", content: {
            Panel(checkForUpdates: updates.canCheck ? { updates.checkNow() } : nil)
        })
            .defaultSize(width: 660, height: 568)
            .commands {
                CommandGroup(after: .appInfo) {
                    Button("检查更新…") { updates.checkNow() }
                        .disabled(!updates.canCheck)
                }
            }
    }
}
