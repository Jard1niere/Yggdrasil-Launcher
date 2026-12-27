import Foundation
import AppKit
import Darwin

struct LogLine: Identifiable {
    enum Kind { case stdout, system, command }
    let id = UUID()
    let text: String
    let kind: Kind
    let date = Date()
}

enum ServerState: Equatable {
    case stopped
    case starting
    case running
    case stopping

    var title: String {
        switch self {
        case .stopped: return "已停止"
        case .starting: return "启动中"
        case .running: return "运行中"
        case .stopping: return "正在停止"
        }
    }

    var isActive: Bool {
        self == .starting || self == .running || self == .stopping
    }
}

@MainActor
final class ServerController: ObservableObject {
    static let shared = ServerController()
    private static let memoryDefaultsKey = "yggdrasil.memoryGB"

    // MARK: - Published state
    @Published var state: ServerState = .stopped
    @Published var logs: [LogLine] = []
    @Published var players: [String] = []
    @Published private(set) var hasAttachedServer = false
    @Published private(set) var isServerHostManaged = false
    @Published var memoryGB: Double {
        didSet { UserDefaults.standard.set(memoryGB, forKey: Self.memoryDefaultsKey) }
    }
    @Published var eulaAccepted: Bool = false
    @Published var showEulaSheet: Bool = false
    @Published var pid: Int32? = nil
    @Published var startedAt: Date? = nil
    @Published var serverPort: Int = 25565
    @Published var maxPlayers: Int = 20
    @Published var motd: String = "A Minecraft Server"
    @Published var onlineMode: Bool = true
    @Published var serverJarName: String = ""
    @Published var activeJarName: String? = nil
    @Published var installedJarURLs: [URL] = []
    @Published var installedCores: [InstalledCore] = []
    @Published var activeCoreID: String? = nil
    @Published var instances: [ServerInstance] = []
    @Published var instanceRevision = 0
    @Published var lastError: String? = nil
    @Published private(set) var worldConflict: String?
    @Published private(set) var isRecoveringServer = false

    @Published var serverDir: URL

    private var serverLog = ServerLogReader()
    private var externalRoster = ServerRoster()
    private var monitor: Timer?
    private var polling = false
    private var serverHostSocket: String { ServerHostProtocol.socketPath(for: serverDir) }
    private let maxLogLines = 3000

    private init() {
        Self.migrateLegacyPreferences()
        let defaultDir = ServerInstance.instancesRoot.appendingPathComponent(ServerInstance.primaryName, isDirectory: true)
        if let savedPath = UserDefaults.standard.string(forKey: "yggdrasil.serverDir"),
           FileManager.default.fileExists(atPath: savedPath) {
            serverDir = URL(fileURLWithPath: savedPath, isDirectory: true)
        } else {
            serverDir = defaultDir
        }
        let defaults = UserDefaults.standard
        let current = defaults.double(forKey: Self.memoryDefaultsKey)
        let legacy = defaults.double(forKey: "mohist.memoryGB")
        let saved = current > 0 ? current : legacy
        if legacy > 0, current <= 0 { defaults.set(legacy, forKey: Self.memoryDefaultsKey) }
        defaults.removeObject(forKey: "mohist.memoryGB")
        memoryGB = saved > 0 ? min(max(saved, 1.0), 12.0) : 4.0
        activeJarName = UserDefaults.standard.string(forKey: "yggdrasil.activeJar")
        reloadInstalledCores()
        instances = ServerInstance.detectAll()
        refreshConfig()
        appendSystem("Yggdrasil 已就绪 · \(serverDir.lastPathComponent) · \(activeCore?.title ?? "未找到服务端核心")")
        FrpManager.shared.onSystemLog = { [weak self] text in
            self?.appendSystem(text)
        }
        if let java = activeJavaURL {
            appendSystem("Java: \(java.path)")
        } else {
            appendSystem("当前核心需要 Java，但未找到对应的 Temurin 运行时")
        }
        attachToRunningServer()
    }

    private static func migrateLegacyPreferences() {
        let current = UserDefaults.standard
        let flag = "yggdrasil.migratedLegacySettings"
        guard !current.bool(forKey: flag),
              let previous = current.persistentDomain(forName: "com.jard1niere.mohistcontrol") else { return }
        for (key, value) in previous {
            let target: String
            if key.hasPrefix("mohist.activeCore.") || ["mohist.serverDir", "mohist.memoryGB", "mohist.activeJar", "mohist.installedModMap"].contains(key) {
                target = "yggdrasil." + key.dropFirst("mohist.".count)
            } else if ["yggdrasil.core-version-catalogs", "yggdrasil.core-release-catalogs", "yggdrasil.neoforge-version-catalog"].contains(key) {
                target = key
            } else { continue }
            if current.object(forKey: target) == nil { current.set(value, forKey: target) }
        }
        current.set(true, forKey: flag)
    }

    var activeCore: InstalledCore? {
        if let id = activeCoreID, let core = installedCores.first(where: { $0.id == id }) {
            return core
        }
        return installedCores.first
    }

    var currentInstanceName: String {
        instances.first(where: { $0.path.path == serverDir.path })?.name ?? serverDir.lastPathComponent
    }

    // MARK: - Environment discovery

    func javaURL(forMajor major: Int) -> URL? {
        let home = NSHomeDirectory()
        var candidates = [
            "\(home)/Library/Java/JavaVirtualMachines/temurin-\(major).jdk/Contents/Home/bin/java",
            "/Library/Java/JavaVirtualMachines/temurin-\(major).jdk/Contents/Home/bin/java",
            "/opt/homebrew/opt/openjdk@\(major)/bin/java",
        ]
        if let dirs = try? FileManager.default.contentsOfDirectory(atPath: "\(home)/Library/Java/JavaVirtualMachines") {
            for d in dirs where d.contains("\(major)") {
                candidates.append("\(home)/Library/Java/JavaVirtualMachines/\(d)/Contents/Home/bin/java")
            }
        }
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    var javaURL: URL? { javaURL(forMajor: 17) }

    var activeMCVersion: String {
        activeCore?.mcVersion ?? serverJarURL.flatMap { mcVersion(for: $0) } ?? "1.20.1"
    }

    var activeModLoader: String {
        activeCore?.loader ?? (activeMCVersion.hasPrefix("1.21") ? "neoforge" : "forge")
    }

    var activeProviderTitle: String {
        activeCore?.provider.title ?? "未安装"
    }

    var activeJavaURL: URL? {
        let mc = activeMCVersion
        return javaURL(forMajor: requiredJavaMajor(forMC: mc))
    }

    var javaLabel: String {
        let mc = activeMCVersion
        let major = requiredJavaMajor(forMC: mc)
        return javaURL(forMajor: major) == nil ? "缺少 Java \(major)" : "Temurin \(major) · arm64"
    }

    var serverJarURL: URL? {
        if let jar = activeCore?.jarURL { return jar }
        if let name = activeJarName, let url = installedJarURLs.first(where: { $0.lastPathComponent == name }) {
            return url
        }
        return installedJarURLs.first
    }

    func reloadInstalledJars() {
        reloadInstalledCores()
    }

    func reloadInstalledCores() {
        let cores = InstalledCore.detect(in: serverDir)
        installedCores = cores
        installedJarURLs = cores.compactMap { $0.jarURL }

        let savedForDir = InstalledCore.savedActiveCoreID(for: serverDir)
        let legacyJar = UserDefaults.standard.string(forKey: "yggdrasil.activeJar")
        if let savedForDir, cores.contains(where: { $0.id == savedForDir }) {
            activeCoreID = savedForDir
        } else if let legacyJar, let match = cores.first(where: { $0.jarURL?.lastPathComponent == legacyJar }) {
            activeCoreID = match.id
        } else if let current = activeCoreID, cores.contains(where: { $0.id == current }) {
            // keep current
        } else {
            activeCoreID = cores.first?.id
        }
        InstalledCore.saveActiveCoreID(activeCoreID, for: serverDir)
        activeJarName = activeCore?.jarURL?.lastPathComponent
        if let jar = activeJarName {
            UserDefaults.standard.set(jar, forKey: "yggdrasil.activeJar")
        }
    }

    func setActiveCore(_ core: InstalledCore) {
        guard state == .stopped, !isRecoveringServer else {
            lastError = "请先停止服务器，再切换核心"
            appendSystem("请先停止服务器，再切换核心")
            return
        }
        activeCoreID = core.id
        InstalledCore.saveActiveCoreID(core.id, for: serverDir)
        activeJarName = core.jarURL?.lastPathComponent
        if let jar = activeJarName {
            UserDefaults.standard.set(jar, forKey: "yggdrasil.activeJar")
        } else {
            UserDefaults.standard.removeObject(forKey: "yggdrasil.activeJar")
        }
        refreshConfig()
        appendSystem("已切换当前服务端核心为 \(core.title)（下次启动生效）")
    }

    func deleteCore(_ core: InstalledCore) {
        guard state == .stopped, !isRecoveringServer else {
            lastError = "请先停止服务器，再删除核心"
            appendSystem("请先停止服务器，再删除核心")
            return
        }
        let fm = FileManager.default
        do {
            if let jar = core.jarURL, fm.fileExists(atPath: jar.path) {
                try fm.trashItem(at: jar, resultingItemURL: nil)
            }
            if core.provider == .neoforge {
                let nfDir = serverDir.appendingPathComponent("libraries/net/neoforged/neoforge/\(core.version)", isDirectory: true)
                if fm.fileExists(atPath: nfDir.path) {
                    try fm.trashItem(at: nfDir, resultingItemURL: nil)
                }
                let installer = serverDir.appendingPathComponent("neoforge-\(core.version)-installer.jar")
                if fm.fileExists(atPath: installer.path) {
                    try? fm.trashItem(at: installer, resultingItemURL: nil)
                }
            }
            if activeCoreID == core.id {
                activeCoreID = nil
            }
            reloadInstalledCores()
            refreshConfig()
            appendSystem("已删除服务端核心 \(core.title)")
        } catch {
            lastError = "删除核心失败：\(error.localizedDescription)"
            appendSystem("删除核心失败：\(error.localizedDescription)")
        }
    }

    func switchInstance(_ instance: ServerInstance) {
        guard state == .stopped, !isRecoveringServer else {
            lastError = "请先停止服务器，再切换实例"
            appendSystem("请先停止服务器，再切换实例")
            return
        }
        guard instance.path.path != serverDir.path else { return }
        lastError = nil
        serverDir = instance.path
        UserDefaults.standard.set(instance.path.path, forKey: "yggdrasil.serverDir")
        reloadInstalledCores()
        instances = ServerInstance.detectAll()
        refreshConfig()
        players = []
        startedAt = nil
        logs.removeAll()
        instanceRevision += 1
        appendSystem("已切换到服务端实例 \(instance.name) · \(activeCore?.title ?? "未安装服务端核心")")
        attachToRunningServer()
        if activeCore == nil {
            appendSystem("这个实例还没有服务端核心，去「服务端源」下载安装一个吧")
        }
    }

    @discardableResult
    func createInstance(named rawName: String) -> ServerInstance? {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        var safe = trimmed.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard !safe.isEmpty, safe != ".", safe != ".." else {
            lastError = "实例名称无效"
            return nil
        }
        if safe == "MinecraftServer" { safe = "custom" }
        let dir = ServerInstance.instancesRoot
            .appendingPathComponent(safe, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: dir.path) else {
            lastError = "实例 \(safe) 已经存在"
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            lastError = "创建实例目录失败：\(error.localizedDescription)"
            return nil
        }
        instances = ServerInstance.detectAll()
        return instances.first(where: { $0.path.path == dir.path }) ?? ServerInstance(id: dir.path, name: safe, path: dir, coreTitle: "")
    }

    func mcVersion(for jar: URL) -> String? {
        let name = jar.lastPathComponent
        let pattern = #"^mohist-([0-9]+(?:\.[0-9]+)+)-"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              let range = Range(match.range(at: 1), in: name) else { return nil }
        return String(name[range])
    }

    func requiredJavaMajor(forMC version: String) -> Int {
        let components = version.split(separator: ".").compactMap { Int($0) }
        if components.count >= 2, components[0] == 1 {
            if components[1] > 20 || (components[1] == 20 && components.count >= 3 && components[2] >= 5) { return 21 }
        }
        if version.hasPrefix("1.20") || version.hasPrefix("1.19") || version.hasPrefix("1.18") || version.hasPrefix("1.17") {
            return 17
        }
        return 8
    }

    func javaAvailable(forMC version: String) -> Bool {
        javaURL(forMajor: requiredJavaMajor(forMC: version)) != nil
    }

    func setActiveJar(_ url: URL) {
        guard state == .stopped, !isRecoveringServer else {
            lastError = "请先停止服务器，再切换版本"
            appendSystem("请先停止服务器，再切换版本")
            return
        }
        if let core = installedCores.first(where: { $0.jarURL?.path == url.path }) {
            setActiveCore(core)
            return
        }
        activeJarName = url.lastPathComponent
        UserDefaults.standard.set(activeJarName, forKey: "yggdrasil.activeJar")
        refreshConfig()
        appendSystem("已切换当前版本为 \(serverJarName)（下次启动生效）")
    }

    func deleteJar(_ url: URL) {
        guard state == .stopped, !isRecoveringServer else {
            lastError = "请先停止服务器，再删除版本"
            appendSystem("请先停止服务器，再删除版本")
            return
        }
        if let core = installedCores.first(where: { $0.jarURL?.path == url.path }) {
            deleteCore(core)
            return
        }
        let name = url.lastPathComponent
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
            reloadInstalledCores()
            refreshConfig()
            appendSystem("已删除版本 \(name)")
        } catch {
            lastError = "删除版本失败：\(error.localizedDescription)"
            appendSystem("删除版本失败：\(error.localizedDescription)")
        }
    }

    var serverAddress: String {
        "\(localIPAddress() ?? "localhost"):\(serverPort)"
    }

    var localAddress: String { "127.0.0.1:\(serverPort)" }
    var canSendServerCommands: Bool { isServerHostManaged && state == .running }

    // MARK: - Config reading

    struct LaunchCommand {
        let java: URL
        let args: [String]
    }

    func launchCommand() -> LaunchCommand? {
        guard let core = activeCore else { return nil }
        let mc = core.mcVersion
        guard let java = javaURL(forMajor: requiredJavaMajor(forMC: mc)) else { return nil }
        var args = jvmArguments(memoryGB: memoryGB) + ["-Dfile.encoding=UTF-8"]
        if let jar = core.jarURL {
            args += ["-jar", jar.path, "nogui"]
        } else if let rel = core.neoforgeArgsPath {
            args += ["@\(rel)", "nogui"]
        } else {
            return nil
        }
        return LaunchCommand(java: java, args: args)
    }

    private func restartIdentity() -> (ServerRestart, pid_t)? {
        let properties = ServerProperties.read(url: serverDir.appendingPathComponent("server.properties"))
        let world = serverDir.appendingPathComponent(properties["level-name"] ?? "world", isDirectory: true)
        guard case .held(let targetPID) = WorldSession.lock(in: world),
              let launch = launchCommand(), let activeCore,
              let coreURL = activeCore.jarURL ?? activeCore.neoforgeArgsPath.map({ serverDir.appendingPathComponent($0) }) else {
            return nil
        }
        let suffix = restartLaunchSuffix(launch.args)
        return (ServerRestart(directory: serverDir, world: world, port: serverPort,
            java: launch.java, core: coreURL, launchSuffix: suffix), targetPID)
    }

    @discardableResult
    private func attachToRunningServer() -> Bool {
        guard state == .stopped, !isRecoveringServer else { return false }
        let socket = ServerHostProtocol.socketPath(for: serverDir)
        if let reply = ServerHostProtocol.status(socket), reply.ok, let pid = reply.pid,
           ServerRestart.processStartTime(pid) != nil {
            connectToHost(reply, pid: pid)
            return true
        }
        guard let (identity, target) = restartIdentity(), identity.matchingServer(target),
              let start = ServerRestart.processStartTime(target) else { return false }
        pid = target
        startedAt = Date(timeIntervalSince1970: start)
        hasAttachedServer = true
        worldConflict = nil
        state = .running
        lastError = nil
        externalRoster = ServerRoster()
        serverLog = ServerLogReader()
        readLog()
        monitorServer()
        openStatusBarHelper(pid: target)
        appendSystem("已连接运行中的外部服务端（PID \(target)），正在同步日志和在线玩家。")
        return true
    }

    private func connectToHost(_ reply: ServerHostReply, pid target: pid_t) {
        pid = target
        worldConflict = nil
        hasAttachedServer = false
        isServerHostManaged = true
        lastError = nil
        startedAt = reply.startedAt.map(Date.init(timeIntervalSince1970:)) ?? Date()
        serverLog = ServerLogReader()
        applyStatus(reply)
        readLog()
        monitorServer()
        openStatusBarHelper(pid: target)
        appendSystem("已连接独立服务端（PID \(target)）。关闭面板后服务器会继续运行。")
    }

    private func applyStatus(_ reply: ServerHostReply) {
        let nextState: ServerState = reply.stopping ? .stopping : (reply.ready ? .running : .starting)
        if state != nextState {
            if nextState == .running && state == .starting { appendSystem("服务器已就绪 ✓") }
            state = nextState
        }
        if players != reply.players { players = reply.players }
        if let error = reply.error, error != lastError { report(error) }
        if reply.tunnel != nil { FrpManager.shared.followHost(serverHostSocket, tunnel: reply.tunnel) }
    }

    private func openStatusBarHelper(pid: pid_t) {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/YggdrasilServerStatus.app")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = ["--server-dir=\(serverDir.path)", "--server-pid=\(pid)"]
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: helper, configuration: configuration) { _, error in
            if let error {
                Task { @MainActor in self.appendSystem("菜单栏助手启动失败：\(error.localizedDescription)") }
            }
        }
    }

    private func readLog() {
        var lines = [String]()
        let url = ServerLogReader.url(in: serverDir, managed: isServerHostManaged)
        serverLog.read(url, tailLimit: isServerHostManaged ? 512 * 1024 : nil) { lines.append($0) }
        guard !lines.isEmpty else { return }
        if hasAttachedServer {
            for line in lines { externalRoster.consume(ServerRoster.clean(line)) }
            let names = externalRoster.players
            if players != names { players = names }
        }
        for raw in lines.suffix(maxLogLines) {
            let line = ConsoleText.plain(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.contains("补全进度:"),
                  line.range(of: #"^\s*\[[ =]*\]\s*\d+%\s*\(\d+/\d+\)$"#, options: .regularExpression) == nil else { continue }
            logs.append(LogLine(text: raw, kind: .stdout))
        }
        trimLogs()
    }

    private func monitorServer() {
        monitor?.invalidate()
        monitor = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.pollServer() }
        }
    }

    private func pollServer() async {
        guard let pid, !polling, !isRecoveringServer else { return }
        polling = true
        defer { polling = false }
        if hasAttachedServer {
            readLog()
            if let start = ServerRestart.processStartTime(pid), let startedAt,
               abs(start - startedAt.timeIntervalSince1970) < 0.001 { return }
            disconnected()
            return
        }
        let socket = serverHostSocket
        let reply = await Task.detached(priority: .utility) { ServerHostProtocol.status(socket) }.value
        guard self.pid == pid, isServerHostManaged else { return }
        if let reply, let current = reply.pid {
            if current != pid {
                connectToHost(reply, pid: current)
            } else {
                applyStatus(reply)
                readLog()
            }
        } else if reply != nil || ServerRestart.processStartTime(pid) == nil {
            readLog()
            disconnected(error: reply?.error)
        }
    }

    private func disconnected(error: String? = nil) {
        monitor?.invalidate()
        monitor = nil
        isServerHostManaged = false
        hasAttachedServer = false
        pid = nil
        state = .stopped
        startedAt = nil
        players = []
        FrpManager.shared.followHost(nil, tunnel: nil)
        refreshConfig()
        if let error { report(error) }
        else { appendSystem("服务端已退出。") }
    }

    func refreshConfig() {
        serverJarName = activeCore?.fileLabel ?? serverJarURL?.lastPathComponent ?? ""
        let eulaURL = serverDir.appendingPathComponent("eula.txt")
        if let text = try? String(contentsOf: eulaURL, encoding: .utf8) {
            eulaAccepted = text.lowercased().split(separator: "\n").contains { line in
                line.trimmingCharacters(in: .whitespaces).hasPrefix("eula=true")
            }
        } else {
            eulaAccepted = false
        }
        let props = ServerProperties.read(url: serverDir.appendingPathComponent("server.properties"))
        serverPort = Int(props["server-port"] ?? "") ?? 25565
        maxPlayers = Int(props["max-players"] ?? "") ?? 20
        motd = props["motd"] ?? "A Minecraft Server"
        onlineMode = (props["online-mode"] ?? "true").lowercased() != "false"
        if state == .stopped {
            let world = serverDir.appendingPathComponent(props["level-name"] ?? "world", isDirectory: true)
            worldConflict = WorldSession.conflict(in: world)
        }
    }

    private func restartLaunchSuffix(_ arguments: [String]) -> [String] {
        // External scripts may add JVM flags in any order before the entry point.
        guard let entry = arguments.firstIndex(where: { $0 == "-jar" || $0.hasPrefix("@") }) else { return arguments }
        return Array(arguments[entry...])
    }

    // MARK: - Lifecycle

    func start() {
        guard state == .stopped, !isRecoveringServer else { return }
        lastError = nil
        refreshConfig()
        if attachToRunningServer() { return }
        if let worldConflict { report(worldConflict); return }
        guard let core = activeCore else {
            report("在 \(serverDir.path) 找不到核心，请到「服务端源」下载安装。")
            return
        }
        guard let launch = launchCommand() else {
            report("\(core.title) 需要 Java \(requiredJavaMajor(forMC: core.mcVersion))，请检查核心与运行时。")
            return
        }
        guard eulaAccepted else { showEulaSheet = true; return }
        let directory = serverDir
        let props = ServerProperties.read(url: directory.appendingPathComponent("server.properties"))
        let request = ServerHostRequest(action: "start", java: launch.java.path, arguments: launch.args,
                                        port: serverPort, world: props["level-name"] ?? "world",
                                        manageTunnel: !FrpManager.shared.isActive)
        state = .starting
        players = []
        appendSystem("正在启动独立服务端…")
        Task {
            let reply = await Task.detached(priority: .userInitiated) {
                ServerHostProtocol.ensureRunning(directory: directory, launch: request)
            }.value
            guard state == .starting, serverDir == directory else { return }
            guard let reply, reply.ok, let pid = reply.pid else {
                state = .stopped
                refreshConfig()
                if !attachToRunningServer() { report(reply?.error ?? "无法连接独立服务端进程，请重试。") }
                return
            }
            connectToHost(reply, pid: pid)
        }
    }

    func stop() {
        guard !isRecoveringServer, state == .running || state == .starting else { return }
        if hasAttachedServer { stopExternal(restart: false) }
        else { sendToHost("stop") }
    }

    func restart() {
        guard !isRecoveringServer, state != .starting, state != .stopping else { return }
        if state == .stopped {
            refreshConfig()
            if !attachToRunningServer() {
                if worldConflict != nil { stopExternal(restart: true) }
                else { start() }
                return
            }
        }
        if hasAttachedServer { stopExternal(restart: true) }
        else if state == .running { sendToHost("restart") }
    }

    private func stopExternal(restart: Bool) {
        guard let (identity, target) = restartIdentity(), pid == nil || pid == target else {
            report(worldConflict ?? "无法核实原服务端进程，请检查世界锁。")
            return
        }
        let orphanOnly = !hasAttachedServer
        let previous = state
        isRecoveringServer = true
        state = .stopping
        lastError = nil
        appendSystem("正在核对原服务端并等待保存、释放世界锁和端口。")
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try await identity.requestGracefulStop(of: target, orphanOnly: orphanOnly)
                }.value
                isRecoveringServer = false
                disconnected()
                if restart { start() }
            } catch {
                isRecoveringServer = false
                state = previous
                refreshConfig()
                report(error.localizedDescription)
            }
        }
    }

    func forceStop() {
        guard isServerHostManaged, pid != nil else { return }
        let alert = NSAlert()
        alert.messageText = "强制结束服务器？"
        alert.informativeText = "尚未保存的世界进度可能丢失。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "强制结束").hasDestructiveAction = true
        if alert.runModal() == .alertSecondButtonReturn { sendToHost("forceStop") }
    }

    private func report(_ message: String) {
        lastError = message
        appendSystem("错误：\(message)")
    }

    func sendCommand(_ raw: String, echo: Bool = true) {
        let command = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        guard canSendServerCommands else { report("当前没有可用的服务器指令通道。"); return }
        if echo { appendCommand("> \(command)") }
        if command == "stop" { stop() }
        else { sendToHost("command", command: command) }
    }

    private func sendToHost(_ action: String, command: String? = nil) {
        guard isServerHostManaged, let pid else { return }
        let socket = serverHostSocket
        let request = ServerHostRequest(action: action, command: command, expectedPID: pid)
        if action != "command" {
            state = .stopping
            lastError = nil
            appendSystem(action == "restart" ? "正在保存世界，随后自动重启…" : "正在请求停止服务端…")
        }
        Task {
            let reply = await Task.detached(priority: .userInitiated) {
                ServerHostProtocol.request(request, socketPath: socket, timeout: 5)
            }.value
            guard self.pid == pid else { return }
            if reply?.ok != true {
                report(reply?.error ?? "独立服务端未响应，请检查控制台。")
            }
        }
    }

    func acceptEulaAndStart() {
        let eulaURL = serverDir.appendingPathComponent("eula.txt")
        do {
            try "eula=true\n".write(to: eulaURL, atomically: true, encoding: .utf8)
            eulaAccepted = true
            showEulaSheet = false
            appendSystem("已写入 eula.txt = true")
            start()
        } catch {
            lastError = "写入 eula.txt 失败：\(error.localizedDescription)"
        }
    }

    func clearLogs() {
        logs.removeAll()
        appendSystem("日志已清空")
    }

    // MARK: - Log stream

    func appendSystem(_ text: String) {
        logs.append(LogLine(text: "[控制台] \(text)", kind: .system))
        trimLogs()
    }

    private func appendCommand(_ text: String) {
        logs.append(LogLine(text: text, kind: .command))
        trimLogs()
    }

    private func trimLogs() {
        if logs.count > maxLogLines {
            logs.removeFirst(logs.count - maxLogLines)
        }
    }

    // MARK: - Helpers

    private func jvmArguments(memoryGB: Double) -> [String] {
        let mem = String(format: "%.0fG", memoryGB)
        return [
            "-Xms\(mem)", "-Xmx\(mem)",
            "-XX:+UseG1GC", "-XX:+ParallelRefProcEnabled", "-XX:MaxGCPauseMillis=200",
            "-XX:+UnlockExperimentalVMOptions", "-XX:+DisableExplicitGC",
            "-XX:G1NewSizePercent=30", "-XX:G1MaxNewSizePercent=40", "-XX:G1HeapRegionSize=8M",
            "-XX:G1ReservePercent=20", "-XX:G1HeapWastePercent=5", "-XX:G1MixedGCCountTarget=4",
            "-XX:InitiatingHeapOccupancyPercent=15",
            "-XX:G1MixedGCLiveThresholdPercent=90",
            "-XX:G1RSetUpdatingPauseTimePercent=5",
            "-XX:SurvivorRatio=32", "-XX:+PerfDisableSharedMem",
            "-XX:MaxTenuringThreshold=1",
        ]
    }

    func openServerFolder() {
        NSWorkspace.shared.open(serverDir)
    }

    func openServerProperties() {
        let url = serverDir.appendingPathComponent("server.properties")
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.open(serverDir)
        }
    }

    func openLatestLog() {
        let url = serverDir.appendingPathComponent("logs/latest.log")
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            openServerFolder()
        }
    }

    func openModsFolder() {
        let url = serverDir.appendingPathComponent("mods", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    func copyAddress() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(serverAddress, forType: .string)
    }

    private func localIPAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        var fallback: String?
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            guard let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: current.pointee.ifa_name)
            guard name == "en0" || name == "en1" else { continue }
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST)
            if result == 0 {
                let ip = String(cString: hostname)
                if name == "en0" { address = ip; break }
                if fallback == nil { fallback = ip }
            }
        }
        return address ?? fallback
    }
}
