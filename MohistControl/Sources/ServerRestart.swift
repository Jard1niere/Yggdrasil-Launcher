import Foundation
import Darwin

/// The lock is authoritative. A normal shutdown leaves the file on disk.
enum WorldSession {
    enum Lock: Equatable {
        case free
        case held(pid_t)
        case unreadable
    }

    static func lock(in world: URL) -> Lock {
        let file = world.appendingPathComponent("session.lock")
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return errno == ENOENT ? .free : .unreadable }
        defer { close(fd) }
        var record = flock()
        record.l_type = Int16(F_WRLCK)
        record.l_whence = Int16(SEEK_SET)
        guard fcntl(fd, F_GETLK, &record) != -1 else { return .unreadable }
        return record.l_type == Int16(F_UNLCK) ? .free : .held(record.l_pid)
    }

    static func conflict(in world: URL) -> String? {
        switch lock(in: world) {
        case .free: return nil
        case .held(let pid):
            return "世界「\(world.lastPathComponent)」由进程 \(pid) 使用。点「重启」可尝试恢复。"
        case .unreadable:
            return "无法检查世界「\(world.lastPathComponent)」的锁，请检查存档权限。"
        }
    }
}

// Mohist can call System.exit on the server thread while its shutdown hook
// joins that same thread. Confirm the actual wait cycle before intervening.
struct ShutdownCheck {
    private enum Phase { case requested, stopping, saving, saved }
    let started: TimeInterval?
    private var phase = Phase.requested
    private var inspectAfter: ContinuousClock.Instant?
    var saved: Bool { phase == .saved }

    init(pid: pid_t) {
        started = ServerRestart.processStartTime(pid)
    }

    mutating func consume(_ message: String) {
        // An earlier save-all (including our own flush) is never a shutdown.
        if message == "Stopping server" || message == "Stopping the server" {
            phase = .stopping
            inspectAfter = nil
            return
        }
        switch (phase, message) {
        case (.stopping, "Saving worlds"): phase = .saving
        case (.saving, "ThreadedAnvilChunkStorage: All dimensions are saved"):
            phase = .saved
            inspectAfter = .now + .seconds(5)
        default: break
        }
    }

    mutating func needsInspection() -> Bool {
        guard let inspectAfter, ContinuousClock.now >= inspectAfter else { return false }
        self.inspectAfter = nil
        return true
    }

    mutating func retry() {
        // A failed probe must be retried while the world is still safe and the
        // JVM remains blocked in its shutdown hook.
        inspectAfter = .now + .seconds(5)
    }

    static func isWaitingForItself(_ dump: String) -> Bool {
        let threads = dump.components(separatedBy: "\n\"")
        func thread(_ name: String) -> String? {
            threads.first { $0.hasPrefix(name + "\" ") }
        }
        func joining(_ stack: String) -> Bool {
            stack.contains("java.lang.Thread.State: WAITING (") && stack.contains("java.lang.Thread.join(")
        }
        func waitingForHook(_ stack: String) -> Bool {
            joining(stack) && stack.contains("java.lang.ApplicationShutdownHooks.runHooks(") &&
                stack.contains("(a net.minecraft.server.Main$1)")
        }
        guard let server = thread("Server thread"), let hook = thread("Server Shutdown Thread"),
              joining(hook), hook.contains("net.minecraft.server.MinecraftServer."),
              hook.contains("net.minecraft.server.Main$1.run(") else { return false }
        if waitingForHook(server) { return true }

        // SIGTERM may enter Shutdown.exit first. In that case the server is
        // blocked on the very monitor held by the thread joining the hook.
        guard server.contains("java.lang.Thread.State: BLOCKED ("), server.contains("java.lang.Shutdown.exit("),
              let handler = thread("SIGTERM handler"), waitingForHook(handler) else {
            return false
        }
        return true
    }

    func confirmed(pid: pid_t, executable: URL, world: URL, port: Int) -> Bool {
        let tool = executable.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("jcmd")
        guard saved, let started, FileManager.default.isExecutableFile(atPath: tool.path),
              FileManager.default.fileExists(atPath: world.appendingPathComponent("session.lock").path),
              WorldSession.lock(in: world) == .free,
              ServerRestart.processStartTime(pid) == started,
              let owners = try? ServerRestart.listeners(on: port), owners.isEmpty else { return false }
        let probe = Process()
        let output = Pipe()
        probe.executableURL = tool
        probe.arguments = [String(pid), "Thread.print", "-l"]
        probe.standardOutput = output
        probe.standardError = FileHandle.nullDevice
        probe.standardInput = FileHandle.nullDevice
        do { try probe.run() } catch { return false }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 6) {
            if probe.isRunning { kill(probe.processIdentifier, SIGKILL) }
        }
        let dump = output.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        guard probe.terminationStatus == 0, Self.isWaitingForItself(String(decoding: dump, as: UTF8.self)),
              let listeners = try? ServerRestart.listeners(on: port), listeners.isEmpty else { return false }
        return ServerRestart.processStartTime(pid) == started && WorldSession.lock(in: world) == .free
    }
}

/// Only an explicit stop or restart may shut down a detached JVM. A PID or
/// a port alone is insufficient, including when a second panel is running.
struct ServerRestart {
    let directory: URL
    let world: URL
    let port: Int
    let java: URL
    let core: URL
    let launchSuffix: [String]

    struct Failure: LocalizedError {
        let reason: String
        init(_ reason: String) { self.reason = reason }
        var errorDescription: String? { reason }
    }

    private func processInfo(_ pid: pid_t, mustBeOrphan: Bool = false) throws -> proc_bsdinfo {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == geteuid(), !mustBeOrphan || info.pbi_ppid == 1 else {
            throw Failure("进程 \(pid) 可能仍由其他控制台管理，请从原控制台停服。")
        }
        return info
    }

    static func processStartTime(_ pid: pid_t) -> TimeInterval? {
        var info = proc_bsdinfo()
        guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info,
              Int32(MemoryLayout.size(ofValue: info))) == Int32(MemoryLayout.size(ofValue: info)),
              info.pbi_uid == geteuid(), info.pbi_status != SZOMB else { return nil }
        let started = TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
        return started
    }

    private func matchesInstance(_ pid: pid_t) -> Bool {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        var cwd = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue: cwd))
        var dir = stat()
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0,
              String(cString: path) == java.resolvingSymlinksInPath().path,
              proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &cwd, size) == size,
              stat(directory.path, &dir) == 0 else { return false }
        let current = cwd.pvi_cdir.vip_vi.vi_stat
        return current.vst_dev == dir.st_dev && current.vst_ino == dir.st_ino
    }

    // Run system utilities off the main actor. Read just the target's command
    // line, never its environment, and never put arguments in the panel log.
    private static func query(_ executable: String, _ arguments: [String], allowEmpty: Bool = false) throws -> String {
        let p = Process()
        let output = Pipe()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationReason == .exit,
              p.terminationStatus == 0 || (allowEmpty && p.terminationStatus == 1 && data.isEmpty) else {
            throw Failure("系统无法核实进程或端口归属，请检查服务端状态。")
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func listeners(on port: Int) throws -> Set<pid_t> {
        guard (1...65535).contains(port) else { throw Failure("请检查服务端端口设置。") }
        let result = try Self.query("/usr/sbin/lsof", ["-nP", "-t", "-iTCP:\(port)", "-sTCP:LISTEN"], allowEmpty: true)
        return try Set(result.split(whereSeparator: \.isWhitespace).map { value in
            guard let pid = pid_t(value) else { throw Failure("无法识别端口占用进程。") }
            return pid
        })
    }

    func matchingServer(_ pid: pid_t) -> Bool {
        guard commandIsFromSameLaunch(pid),
              let openPorts = try? Self.listeners(on: port), openPorts == [pid],
              WorldSession.lock(in: world) == .held(pid) else { return false }
        return true
    }

    func commandIsFromSameLaunch(_ pid: pid_t) -> Bool {
        guard (try? processInfo(pid)) != nil, matchesInstance(pid),
              FileManager.default.isReadableFile(atPath: core.path), !launchSuffix.isEmpty,
              let command = try? Self.query("/bin/ps", ["-ww", "-p", String(pid), "-o", "args="]),
              !command.split(separator: " ").contains("-Xrs") else { return false }
        if command.hasSuffix(" " + launchSuffix.joined(separator: " ")) { return true }
        // A launch script may pass the same jar relative to the verified cwd.
        guard let marker = launchSuffix.firstIndex(of: "-jar"), marker + 1 < launchSuffix.count,
              launchSuffix[marker + 1] == core.path, core.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path else { return false }
        return [core.lastPathComponent, "./" + core.lastPathComponent].contains { name in
            var relative = launchSuffix
            relative[marker + 1] = name
            return command.hasSuffix(" " + relative.joined(separator: " "))
        }
    }

    func requestGracefulStop(of pid: pid_t, orphanOnly: Bool = false) async throws {
        let first = try processInfo(pid, mustBeOrphan: orphanOnly)
        guard matchingServer(pid) else { throw Failure("持锁进程与当前实例不匹配，已取消重启。") }
        var log = ServerLogReader()
        let latest = ServerLogReader.url(in: directory, managed: false)
        log.read(latest, tailLimit: 0) { _ in }
        var check = ShutdownCheck(pid: pid)
        guard let started = check.started else { throw Failure("无法核实服务端启动时间。") }
        // Recheck identity after the slower queries so a recycled PID cannot
        // be mistaken for the original lock owner. SIGTERM runs JVM save hooks.
        let current = try processInfo(pid, mustBeOrphan: orphanOnly)
        guard current.pbi_start_tvsec == first.pbi_start_tvsec,
              current.pbi_start_tvusec == first.pbi_start_tvusec,
              matchesInstance(pid), WorldSession.lock(in: world) == .held(pid) else {
            throw Failure("持锁进程已变化，请重新检查服务端状态。")
        }
        guard kill(pid, SIGTERM) == 0 else { throw Failure("无法请求服务端保存退出，请检查进程权限。") }

        var signalled = false
        while true {
            try Task.checkCancellation()
            let currentStart = Self.processStartTime(pid)
            if let currentStart, currentStart != started {
                throw Failure("服务端进程已变化，已取消停服。")
            }
            log.read(latest) { line in
                check.consume(ServerRoster.message(ServerRoster.clean(line)))
            }
            switch WorldSession.lock(in: world) {
            case .free:
                if currentStart == nil {
                    guard try Self.listeners(on: port).isEmpty else {
                        throw Failure("端口 \(port) 仍被占用，已取消重启。")
                    }
                    return
                }
                if !signalled, check.needsInspection() {
                    if commandIsFromSameLaunch(pid), check.confirmed(pid: pid, executable: java, world: world, port: port),
                       matchesInstance(pid), Self.processStartTime(pid) == started, WorldSession.lock(in: world) == .free {
                        signalled = kill(pid, SIGKILL) == 0
                    }
                    if !signalled { check.retry() }
                }
            case .held(let other) where other != pid:
                throw Failure("世界已被其他进程 \(other) 接管，已取消重启。")
            case .unreadable: throw Failure("无法核实世界锁是否释放，已取消重启。")
            case .held: break
            }
            try await Task.sleep(for: .milliseconds(300))
        }
    }
}
