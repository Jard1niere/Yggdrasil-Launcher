import Foundation
import Combine
import AppKit

// MARK: - API models

struct SakuraTunnel: Codable, Identifiable, Equatable {
    let id: Int
    let name: String
    let node: Int
    let type: String
    var online: Bool?
    var status: Int?
    var status_reason: String?
    var note: String?
    var extra: String?
    var remote: String?
    var local_ip: String?
    var local_port: Int?
    var export: Bool?
}

struct SakuraNode: Codable, Equatable {
    let name: String
    let host: String
    let description: String?
    let vip: Int?
    let flag: Int?
    let band: String?
}

// MARK: - Frp config model

struct FrpConfig: Codable, Equatable {
    var token: String = ""
    var tunnelID: String = ""
    var name: String = "Minecraft"
    var serverAddr: String = ""
    var serverPort: Int = 8088
    var localIP: String = "127.0.0.1"
    var localPort: Int = 25565
    var remotePort: Int = 0
    /// SakuraFrp 节点在 persist_runid=true（固定 RunID）时会「限速已更新」后立刻 ctl connection closed，
    /// 必须关闭并使用随机 RunID 才能稳定启动。
    var persistRunid: Bool = false
    /// 关闭 Minecraft 局域网探测（macOS 上不可用，会打无关警告）
    var minecraftDetect: Bool = false
    /// 服务器启动时自动拉起 frpc 并校验是否成功
    var autoStartWithServer: Bool = true
    /// 绕过系统代理（frpc --proxy none）
    var bypassProxy: Bool = true
    /// 若启用代理，这里填 socks5://127.0.0.1:7890 之类
    var proxyURI: String = ""
    var logLevel: String = "info"
}

enum FrpConnState: String, Equatable {
    case stopped
    case starting
    case running
    case failed

    var title: String {
        switch self {
        case .stopped: return "未运行"
        case .starting: return "启动中"
        case .running: return "运行中"
        case .failed: return "启动失败"
        }
    }
}

// MARK: - Manager

@MainActor
final class FrpManager: ObservableObject {
    static let shared = FrpManager()

    @Published var config: FrpConfig = FrpConfig() {
        didSet {
            if oldValue != config && checkResult != nil { checkResult = nil }
        }
    }
    @Published private(set) var checkingStatus = false
    @Published private(set) var checkResult: String?
    @Published var state: FrpConnState = .stopped
    @Published var statusText: String = "未运行"
    @Published var publicAddress: String? = nil
    @Published var lastError: String? = nil
    @Published var pid: Int32? = nil
    @Published var logLines: [String] = []
    @Published var savedBanner: String? = nil

    // SakuraFrp 账号 / 隧道列表（像启动器那样的选取与开关）
    @Published var tunnels: [SakuraTunnel] = []
    @Published var nodes: [Int: SakuraNode] = [:]
    @Published var loadingTunnels = false
    @Published var apiError: String? = nil
    @Published var accountName: String? = nil
    @Published var accountSpeed: String? = nil
    @Published var accountGroup: String? = nil

    /// 把穿透相关事件写到主控制台（server controller 设置）
    var onSystemLog: ((String) -> Void)? = nil

    let baseDir: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        .appendingPathComponent("Yggdrasil/frpc", isDirectory: true)
    var binaryURL: URL {
        let local = baseDir.appendingPathComponent("frpc")
        if FileManager.default.isExecutableFile(atPath: local.path) { return local }
        if let bundled = Self.bundledFrpcURL { return bundled }
        let legacy = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Developer/MinecraftServer/MohistControl/frpc/frpc")
        return FileManager.default.isExecutableFile(atPath: legacy.path) ? legacy : local
    }
    var iniURL: URL { baseDir.appendingPathComponent("frpc.ini") }
    var configURL: URL { baseDir.appendingPathComponent("frp-config.json") }
    var logFileURL: URL { baseDir.appendingPathComponent("frpc.log") }

    private var process: Process?
    private var pipe: Pipe?
    private var buffer = ""
    private var sawSuccess = false
    private var attempts = 0
    private var watchdog: Timer?
    private var startedAt: Date?
    private var stopping = false
    private var serverSocket: String?
    private var tunnelLog = ServerLogReader()

    private init() { loadOrCreate() }

    private static var bundledFrpcURL: URL? {
        let executable = URL(fileURLWithPath: CommandLine.arguments.first ?? "")
            .standardizedFileURL
        let candidates = [
            Bundle.main.url(forResource: "frpc", withExtension: nil, subdirectory: "Helpers"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/frpc"),
            executable.deletingLastPathComponent().appendingPathComponent("frpc"),
            executable.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Helpers/frpc")
        ].compactMap { $0 }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    // MARK: Persistence

    func loadOrCreate() {
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: baseDir.path)
        let legacy = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Developer/MinecraftServer/MohistControl/frpc", isDirectory: true)
        if !FileManager.default.fileExists(atPath: configURL.path) && !FileManager.default.fileExists(atPath: iniURL.path) {
            for name in ["frp-config.json", "frpc.ini"] {
                let source = legacy.appendingPathComponent(name)
                let destination = baseDir.appendingPathComponent(name)
                let attributes = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if attributes?.isRegularFile == true, attributes?.isSymbolicLink != true,
                   !FileManager.default.fileExists(atPath: destination.path) {
                    try? FileManager.default.copyItem(at: source, to: destination)
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                }
            }
        }
        let localBinary = baseDir.appendingPathComponent("frpc")
        if !FileManager.default.isExecutableFile(atPath: localBinary.path),
           let bundled = Self.bundledFrpcURL {
            try? FileManager.default.copyItem(at: bundled, to: localBinary)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: localBinary.path)
        }
        if let data = try? Data(contentsOf: configURL),
           let cfg = try? JSONDecoder().decode(FrpConfig.self, from: data) {
            config = cfg
        }
        if !FileManager.default.fileExists(atPath: iniURL.path) {
            writeINI()
        }
    }

    func saveConfig(banner: String = "已保存并写入 frpc.ini") {
        if let data = try? JSONEncoder().encode(config) {
            try? data.write(to: configURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        }
        writeINI()
        savedBanner = banner
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            if self?.savedBanner == banner { self?.savedBanner = nil }
        }
    }

    func writeINI() {
        let c = config
        let md = c.minecraftDetect ? "auto" : "disabled"
        let text = """
        [common]
        user = \(c.token)
        sakura_mode = true
        login_fail_exit = false
        persist_runid = \(c.persistRunid ? "true" : "false")

        server_addr = \(c.serverAddr)
        server_port = \(c.serverPort)

        [\(c.name)]
        # id = \(c.tunnelID)
        type = tcp
        local_ip = \(c.localIP)
        local_port = \(c.localPort)
        remote_port = \(c.remotePort)

        minecraft_detect = \(md)
        """
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try? text.write(to: iniURL, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: iniURL.path)
    }

    // MARK: - SakuraFrp API

    private func apiRequest(_ path: String) -> URLRequest? {
        let token = config.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, let url = URL(string: "https://api.natfrp.com/v4" + path) else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("SakuraFrp/3.1.9", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        return req
    }

    private var listRequest = UUID()

    private func tunnelList() async throws -> [SakuraTunnel] {
        guard let request = apiRequest("/tunnels") else { throw URLError(.userAuthenticationRequired) }
        let (data, response) = try await PanelHTTP.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard http.statusCode == 200 else {
            struct Failure: Decodable { let code: Int? }
            let code = (try? JSONDecoder().decode(Failure.self, from: data))?.code ?? http.statusCode
            let message = [401, 403].contains(code) ? "访问密钥无效或权限不足" : "SakuraFrp 返回错误 \(code)"
            throw NSError(domain: "SakuraFrp", code: code, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return try JSONDecoder().decode([SakuraTunnel].self, from: data)
    }

    /// 拉取隧道列表 + 节点表（启动器同款数据）
    func refreshTunnels() async {
        guard !config.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            apiError = "还没有填写访问密钥"
            return
        }
        guard !loadingTunnels, !checkingStatus else { return }
        let original = config
        let request = UUID()
        listRequest = request
        loadingTunnels = true
        apiError = nil
        defer { loadingTunnels = false }
        do {
            let list = try await tunnelList()
            guard original.token == config.token else { return }
            if request == listRequest { tunnels = list }

            if let nreq = apiRequest("/nodes") {
                if let (ndata, _) = try? await PanelHTTP.data(for: nreq),
                   let dict = try? JSONDecoder().decode([String: SakuraNode].self, from: ndata) {
                    guard original.token == config.token else { return }
                    var mapped: [Int: SakuraNode] = [:]
                    for (k, v) in dict { if let id = Int(k) { mapped[id] = v } }
                    nodes = mapped
                }
            }
            guard original.token == config.token else { return }
            if let ureq = apiRequest("/user/info"),
               let (udata, _) = try? await PanelHTTP.data(for: ureq),
               let obj = try? JSONSerialization.jsonObject(with: udata) as? [String: Any] {
                guard original.token == config.token else { return }
                accountName = obj["name"] as? String
                accountSpeed = obj["speed"] as? String
                if let g = obj["group"] as? [String: Any] { accountGroup = g["name"] as? String }
            }

            // A background list refresh must not replace the running tunnel or pending edits.
            guard original == config, !isActive, request == listRequest else { return }
            if let match = list.first(where: { String($0.id) == config.tunnelID }) {
                apply(tunnel: match, save: true)
            } else if config.tunnelID.isEmpty, let first = list.first {
                apply(tunnel: first, save: true)
            }
        } catch {
            guard request == listRequest, original.token == config.token, !Task.isCancelled else { return }
            apiError = "获取隧道列表失败。\(PanelHTTP.message(error))"
        }
    }

    /// 把 API 的隧道数据写入本地配置（含节点地址）
    func apply(tunnel t: SakuraTunnel, save: Bool = true) {
        config.tunnelID = String(t.id)
        config.name = t.name
        if let ip = t.local_ip, !ip.isEmpty { config.localIP = ip }
        if let lp = t.local_port { config.localPort = lp }
        if let rp = t.remote, let n = Int(rp) { config.remotePort = n }
        if let node = nodes[t.node] {
            config.serverAddr = node.host
        }
        config.serverPort = 8088
        if save { saveConfig(banner: "已切换到隧道 \(t.name)") }
    }

    func nodeLabel(for t: SakuraTunnel) -> String {
        if let n = nodes[t.node] { return n.name }
        return "节点 #\(t.node)"
    }

    /// 像启动器开关一样：打开某条隧道（会切换并启动 frpc）
    func activate(_ t: SakuraTunnel) {
        apply(tunnel: t, save: true)
        if isActive {
            stop(reason: "切换隧道 → \(t.name)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                self?.start(auto: false)
            }
        } else {
            start(auto: false)
        }
    }

    /// 关闭某条隧道
    func deactivate(_ t: SakuraTunnel) {
        guard config.tunnelID == String(t.id) else { return }
        stop(reason: "关闭隧道 \(t.name)")
    }

    /// 某条隧道是否是当前开启（连接中/运行中）的
    func isOn(_ t: SakuraTunnel) -> Bool {
        (state == .starting || state == .running) && config.tunnelID == String(t.id)
    }

    // MARK: Lifecycle

    var isActive: Bool { state == .starting || state == .running }

    // The host runs the existing tunnel manager even while the panel is closed.
    var snapshot: TunnelSnapshot {
        TunnelSnapshot(state: state.rawValue, pid: pid, status: statusText, address: publicAddress, error: lastError)
    }

    func followHost(_ socket: String?, tunnel: TunnelSnapshot?) {
        guard process == nil else { return }
        if socket == nil && serverSocket == nil { return }
        if serverSocket != socket || pid != tunnel?.pid || state.rawValue != tunnel?.state { checkResult = nil }
        serverSocket = socket
        let newState = tunnel.flatMap { FrpConnState(rawValue: $0.state) } ?? .stopped
        if state != newState || pid != tunnel?.pid || statusText != tunnel?.status || publicAddress != tunnel?.address || lastError != tunnel?.error {
            state = newState
            pid = tunnel?.pid
            statusText = tunnel?.status ?? "未运行"
            publicAddress = tunnel?.address
            lastError = tunnel?.error
        }
        if socket != nil {
            var lines = [String]()
            tunnelLog.read(logFileURL, tailLimit: 64 * 1024) { lines.append($0) }
            if !lines.isEmpty { logLines = Array((logLines + lines).suffix(400)) }
        }
    }

    private func forwardToHost(_ action: String) -> Bool {
        guard let socket = serverSocket else { return false }
        Task {
            let reply = await Task.detached {
                ServerHostProtocol.request(ServerHostRequest(action: action), socketPath: socket)
            }.value
            guard serverSocket == socket else { return }
            if let reply, reply.ok { followHost(socket, tunnel: reply.tunnel) }
            else { lastError = reply?.error ?? "无法联系本机服务端管理进程。" }
        }
        return true
    }

    /// 启动 frpc（auto=true 表示由服务器启动自动带起，会做成功校验与重试）
    func start(auto: Bool = false) {
        guard state != .starting, state != .running else { return }
        checkResult = nil
        if forwardToHost("startTunnel") { return }
        if auto && config.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        guard FileManager.default.isExecutableFile(atPath: binaryURL.path) else {
            fail("找不到 frpc 可执行文件：\(binaryURL.path)")
            return
        }
        guard !config.token.trimmingCharacters(in: .whitespaces).isEmpty else {
            fail("还没有填写 SakuraFrp 访问密钥")
            return
        }
        guard !config.serverAddr.isEmpty, config.remotePort > 0 else {
            fail("还没有选择隧道：请先在隧道列表里打开一条隧道")
            return
        }
        writeINI()
        sawSuccess = false
        attempts = 0
        stopping = false
        lastError = nil
        publicAddress = nil
        state = .starting
        statusText = auto ? "随服务器启动中…" : "启动中…"
        appendPanelLog("— 启动 frpc（隧道 \(config.name) → \(config.serverAddr):\(config.remotePort)）—")
        launchProcess()
        scheduleWatchdog()
    }

    func stop(reason: String? = nil) {
        checkResult = nil
        if forwardToHost("stopTunnel") { return }
        watchdog?.invalidate()
        watchdog = nil
        stopping = true
        if let p = process {
            appendPanelLog(reason ?? "— 停止 frpc —")
            p.terminate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            }
        } else {
            state = .stopped
            statusText = "未运行"
        }
    }

    func checkStatus() async {
        guard !checkingStatus else { return }
        checkingStatus = true
        checkResult = nil
        defer { checkingStatus = false }
        let socket = serverSocket
        let selected = config
        let originalPID = pid
        var hostAvailable = true
        if let socket {
            let reply = await Task.detached(priority: .utility) { ServerHostProtocol.status(socket) }.value
            guard serverSocket == socket, pid == originalPID, config == selected else {
                checkResult = "隧道已变更，请重新检测"
                return
            }
            if let reply, reply.ok, let tunnel = reply.tunnel {
                followHost(socket, tunnel: tunnel)
            } else {
                hostAvailable = false
            }
        }
        let checkedPID = pid
        let checkedState = state
        let local: String
        if !hostAvailable {
            local = "托管进程未响应"
        } else if let pid = checkedPID {
            let alive = process?.isRunning ?? (ServerRestart.processStartTime(pid) != nil)
            local = alive ? "frpc \(state.title)" : "frpc 进程已退出"
        } else {
            local = isActive ? "等待 frpc 进程" : "frpc \(state.title)"
        }
        checkResult = local + " · 正在查询 SakuraFrp…"
        let remote = await checkRemote(selected)
        guard serverSocket == socket, pid == checkedPID, state == checkedState, config == selected else {
            checkResult = "隧道已变更，请重新检测"
            return
        }
        let summary = "\(local) · \(remote)"
        checkResult = "\(Self.timeFormatter.string(from: Date()))   \(summary)"
        onSystemLog?("穿透检测 · \(summary)")
    }

    private func checkRemote(_ selected: FrpConfig) async -> String {
        guard !selected.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "未填写访问密钥" }
        guard !selected.tunnelID.isEmpty else { return "未选择隧道" }
        listRequest = UUID()
        do {
            let list = try await tunnelList()
            guard selected == config else { return "隧道已变更" }
            tunnels = list
            apiError = nil
            guard let tunnel = list.first(where: { String($0.id) == selected.tunnelID }) else {
                return "SakuraFrp 未找到所选隧道"
            }
            if tunnel.online == true { return "SakuraFrp 隧道在线" }
            let reason = tunnel.status_reason.flatMap { $0.isEmpty ? nil : "（\($0)）" } ?? ""
            return (tunnel.online == false ? "SakuraFrp 隧道离线" : "SakuraFrp 未返回在线状态") + reason
        } catch {
            return "云端状态未知。\(PanelHTTP.message(error))"
        }
    }

    private func launchProcess() {
        let p = Process()
        p.executableURL = binaryURL
        p.currentDirectoryURL = baseDir
        var args = ["-c", iniURL.path, "-n", "--log_level", config.logLevel]
        if config.bypassProxy {
            args += ["--proxy", "none"]
        } else {
            let uri = config.proxyURI.trimmingCharacters(in: .whitespaces)
            if !uri.isEmpty { args += ["--proxy", uri] }
        }
        p.arguments = args
        let pp = Pipe()
        p.standardOutput = pp
        p.standardError = pp
        p.standardInput = Pipe()
        pp.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async { self?.consume(text) }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard self?.process === proc else { return }
                self?.processEnded(proc.terminationStatus)
            }
        }
        do {
            try p.run()
            process = p
            pipe = pp
            pid = p.processIdentifier
            startedAt = Date()
        } catch {
            fail("无法启动 frpc：\(error.localizedDescription)")
        }
    }

    private func processEnded(_ code: Int32) {
        pipe?.fileHandleForReading.readabilityHandler = nil
        pipe = nil
        process = nil
        checkResult = nil
        publicAddress = nil
        pid = nil
        if stopping {
            stopping = false
            state = .stopped
            statusText = "未运行"
            lastError = nil
            return
        }
        if state == .running {
            state = .stopped
            statusText = "已停止"
            appendPanelLog("frpc 已退出（exit code \(code)）")
            onSystemLog?("穿透已断开（frpc exit \(code)）")
        } else if state == .starting {
            if !sawSuccess {
                fail("frpc 启动后立刻退出（exit code \(code)）")
            }
        }
    }

    private func fail(_ message: String) {
        lastError = message
        state = .failed
        statusText = "启动失败"
        appendPanelLog("✗ \(message)")
        onSystemLog?("穿透启动失败：\(message)")
    }

    // MARK: Success watchdog

    private func scheduleWatchdog() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.tickWatchdog() }
        }
    }

    private func tickWatchdog() {
        guard state == .starting else { return }
        guard let startedAt else { return }
        let elapsed = Date().timeIntervalSince(startedAt)
        if sawSuccess {
            watchdog?.invalidate()
            watchdog = nil
            return
        }
        if elapsed > 18 {
            let dead = (process?.isRunning ?? false) == false
            watchdog?.invalidate()
            watchdog = nil
            appendPanelLog("未在 18 秒内检测到隧道启动成功（\(dead ? "frpc 已退出" : "仍在重试")）")
            attempts += 1
            if attempts <= 2, process?.isRunning == true {
                process?.terminate()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let self else { return }
                    if let p = self.process, p.isRunning { kill(p.processIdentifier, SIGKILL) }
                    self.process = nil
                    self.pipe = nil
                    self.pid = nil
                    self.state = .starting
                    self.sawSuccess = false
                    self.appendPanelLog("重试启动 frpc（第 \(self.attempts + 1) 次）")
                    self.launchProcess()
                    self.scheduleWatchdog()
                }
            } else {
                fail(lastError ?? "隧道在 18 秒内没有响应，节点可能拒绝了连接")
            }
        }
    }

    // MARK: Log parsing

    private func consume(_ text: String) {
        buffer += text
        while let idx = buffer.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
            let line = String(buffer[..<idx])
            buffer.removeSubrange(...idx)
            if buffer.first == "\n" || buffer.first == "\r" { buffer.removeFirst() }
            handleLine(line)
        }
    }

    private func handleLine(_ raw: String) {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        appendPanelLog(line)
        let lower = line.lowercased()

        if let r = line.range(of: "Connect to your tunnel with >>") {
            var rest = String(line[r.upperBound...])
            if let e = rest.range(of: "<<") { rest = String(rest[..<e.lowerBound]) }
            publicAddress = rest.trimmingCharacters(in: .whitespaces)
        }
        if lower.contains("start proxy success") || lower.contains("started successfully") || line.contains("隧道启动成功") {
            if state != .running {
                sawSuccess = true
                watchdog?.invalidate()
                watchdog = nil
                state = .running
                statusText = "已连接"
                lastError = nil
                let addr = publicAddress ?? "\(config.serverAddr):\(config.remotePort)"
                appendPanelLog("✓ 隧道启动成功 · \(addr)")
                onSystemLog?("穿透已调起成功 ✓ \(addr)")
            }
        }
        if lower.contains("ctl connection closed") || lower.contains("proxy conflict") || lower.contains("port already used")
            || lower.contains("login to server failed") || lower.contains("start proxy error") || lower.contains("proxy error")
            || line.contains("隧道不存在") || line.contains("start error") {
            lastError = line
        }
    }

    private func appendPanelLog(_ line: String) {
        let stamp = Self.timeFormatter.string(from: Date())
        let entry = "[\(stamp)] \(line)"
        logLines.append(entry)
        if logLines.count > 400 { logLines.removeFirst(logLines.count - 400) }
        appendLogFile(entry + "\n")
    }

    private func appendLogFile(_ s: String) {
        guard let data = s.data(using: .utf8) else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: logFileURL.path) {
            fm.createFile(atPath: logFileURL.path, contents: nil)
        }
        if let h = try? FileHandle(forWritingTo: logFileURL) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
        }
    }

    func clearPanelLog() { logLines.removeAll() }

    func openFrpcFolder() {
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(baseDir)
    }

    func openPanel() {
        if let url = URL(string: "https://www.natfrp.com/tunnel/") {
            NSWorkspace.shared.open(url)
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}
