import Foundation
import Darwin

/// One host per instance owns the Java console and the optional automatic FRP tunnel.
@MainActor
private final class ServerHost {
    private let directory: URL
    private let socketPath: String
    private var listener: DispatchSourceRead?
    private var lockFD: Int32 = -1
    private var java: Process?
    private var input: Pipe?
    private var launch: ServerHostRequest?
    private var status = ServerHostReply(ok: true)
    private var roster = ServerRoster()
    private var log = ServerLogReader()
    private var idleDeadline = Date().addingTimeInterval(10)
    private var shutdown: ShutdownCheck?
    private var forceDeadline: Date?
    private var lastList = Date.distantPast
    private var tunnel: FrpManager? { launch?.manageTunnel == true ? FrpManager.shared : nil }
    private var console: URL { ServerLogReader.url(in: directory, managed: true) }

    init(directory: URL) {
        self.directory = directory
        socketPath = ServerHostProtocol.socketPath(for: directory)
    }

    func run() {
        // Only the lock owner may remove a stale Unix socket.
        lockFD = open(socketPath + ".lock", O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lockFD >= 0 else { exit(1) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { exit(1) }
        unlink(socketPath)
        guard ServerHostProtocol.withAddress(socketPath, perform: { Darwin.bind(fd, $0, $1) }) == 0,
              chmod(socketPath, 0o600) == 0, listen(fd, 16) == 0 else { exit(1) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .utility))
        source.setEventHandler {
            let connection = accept(fd, nil, nil)
            guard connection >= 0 else { return }
            _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
            ServerHostProtocol.configure(connection, timeout: 1)
            guard let request = ServerHostProtocol.receive(ServerHostRequest.self, from: connection) else {
                close(connection)
                return
            }
            DispatchQueue.main.async {
                let reply = self.handle(request)
                _ = ServerHostProtocol.send(reply, to: connection)
                close(connection)
            }
        }
        listener = source
        source.resume()
        Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in
            MainActor.assumeIsolated { self.tick() }
        }
        RunLoop.main.run()
    }

    private func tick() {
        guard let java else {
            if Date() >= idleDeadline {
                unlink(socketPath)
                exit(0)
            }
            return
        }
        readConsole()
        if let forceDeadline, Date() >= forceDeadline, java.isRunning {
            self.forceDeadline = nil
            kill(java.processIdentifier, SIGKILL)
        }
        if shutdown?.needsInspection() == true { inspectShutdown(java) }
    }

    private func inspectShutdown(_ process: Process) {
        guard let folder = launch?.world, let port = launch?.port,
              let executable = process.executableURL, let check = shutdown else { return }
        let world = directory.appendingPathComponent(folder, isDirectory: true)
        let pid = process.processIdentifier
        Task {
            let confirmed = await Task.detached(priority: .utility) {
                check.confirmed(pid: pid, executable: executable, world: world, port: port)
            }.value
            // A normal exit, a manual force-stop or a restart may win this race.
            guard java === process, process.isRunning, status.pid == pid, status.stopping,
                  shutdown?.saved == true, forceDeadline == nil else { return }
            guard confirmed, ServerRestart.processStartTime(pid) == check.started, WorldSession.lock(in: world) == .free else {
                shutdown?.retry()
                return
            }
            if kill(pid, SIGKILL) != 0 { shutdown?.retry() }
        }
    }

    private func readConsole() {
        var lines = [String]()
        log.read(console) { lines.append($0) }
        for raw in lines {
            let line = ServerRoster.clean(raw)
            let message = ServerRoster.message(line)
            if (message == "Stopping server" || message == "Stopping the server"), !status.stopping {
                beginShutdown(restart: false)
            }
            if status.stopping {
                shutdown?.consume(message)
                continue
            }
            roster.consume(line)
            if !status.ready && ServerRoster.isReady(line) {
                status.ready = true
                if let tunnel, tunnel.config.autoStartWithServer, !tunnel.isActive { tunnel.start(auto: true) }
            }
        }
        if !lines.isEmpty { status.players = status.stopping ? [] : roster.players }
    }

    private func beginShutdown(restart: Bool) {
        status.error = nil
        status.stopping = true
        status.restarting = restart
        status.players = []
        if let java { shutdown = ShutdownCheck(pid: java.processIdentifier) }
    }

    private func handle(_ request: ServerHostRequest) -> ServerHostReply {
        if request.action == "start" {
            if java == nil { start(request) }
        } else if request.action != "status" {
            guard let java, java.isRunning, request.expectedPID == nil || request.expectedPID == java.processIdentifier else {
                return ServerHostReply(ok: false, error: "服务器进程已变化，请刷新后重试。")
            }
            readConsole()
            do { try perform(request, on: java) }
            catch { return ServerHostReply(ok: false, error: error.localizedDescription) }
        } else if java != nil {
            readConsole()
        }
        status.tunnel = tunnel?.snapshot
        return status
    }

    private func perform(_ request: ServerHostRequest, on java: Process) throws {
        if request.action == "forceStop" {
            status.restarting = false
            status.stopping = true
            status.players = []
            status.error = nil
            shutdown = nil
            java.terminate()
            forceDeadline = Date().addingTimeInterval(4)
            return
        }
        guard !status.stopping else { throw ServerRestart.Failure("服务器正在保存。") }
        switch request.action {
        case "startTunnel":
            tunnel?.loadOrCreate()
            tunnel?.start()
        case "stopTunnel":
            tunnel?.stop()
        case "list":
            if status.ready && Date().timeIntervalSince(lastList) >= 3 {
                try write("minecraft:list")
                lastList = Date()
            }
        case "kick", "ban":
            guard let name = request.command, status.ready, ServerRoster.validName(name), status.players.contains(name) else {
                throw ServerRestart.Failure("玩家已离线或名单已变化，请重新选择。")
            }
            try write("\(request.action) \(name)")
        case "stop", "restart":
            // One atomic pipe write queues the synchronous flush before stop.
            try write(["save-all flush", "stop"])
            beginShutdown(restart: request.action == "restart")
        case "command":
            try write(request.command ?? "")
        default:
            throw ServerRestart.Failure("不支持的服务器请求。")
        }
    }

    private func write(_ command: String) throws {
        try write([command])
    }

    private func write(_ commands: [String]) throws {
        guard let input, commands.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 2048 &&
            $0.rangeOfCharacter(from: .newlines) == nil }) else {
            throw ServerRestart.Failure("控制台指令格式无效。")
        }
        let bytes = Data((commands.joined(separator: "\n") + "\n").utf8)
        let descriptor = input.fileHandleForWriting.fileDescriptor
        let count = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        guard count == bytes.count else { throw ServerRestart.Failure("服务器控制台暂时无法接收指令。") }
    }

    private func start(_ request: ServerHostRequest) {
        do {
            guard let path = request.java, let args = request.arguments, let world = request.world, let port = request.port,
                  FileManager.default.isExecutableFile(atPath: path), URL(fileURLWithPath: path).lastPathComponent == "java" else {
                throw ServerRestart.Failure("Java 启动配置无效。")
            }
            if let conflict = WorldSession.conflict(in: directory.appendingPathComponent(world)) {
                throw ServerRestart.Failure(conflict)
            }
            guard try ServerRestart.listeners(on: port).isEmpty else {
                throw ServerRestart.Failure("端口 \(port) 已被占用，请检查实例配置。")
            }
            try FileManager.default.createDirectory(at: console.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = open(console.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw ServerRestart.Failure("无法创建服务端控制台日志。") }
            let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? output.close() }
            let process = Process()
            let commandPipe = Pipe()
            let executable = URL(fileURLWithPath: path)
            var env = ProcessInfo.processInfo.environment
            env["JAVA_HOME"] = executable.deletingLastPathComponent().deletingLastPathComponent().path
            env["PATH"] = executable.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            process.environment = env
            process.currentDirectoryURL = directory
            process.executableURL = executable
            process.arguments = args
            process.standardInput = commandPipe
            process.standardOutput = output
            process.standardError = output
            process.terminationHandler = { [weak self] ended in
                DispatchQueue.main.async { self?.didExit(ended) }
            }
            try process.run()
            _ = fcntl(commandPipe.fileHandleForWriting.fileDescriptor, F_SETFL, O_NONBLOCK)
            java = process
            input = commandPipe
            launch = request
            log = ServerLogReader()
            roster = ServerRoster()
            lastList = .distantPast
            status = ServerHostReply(ok: true, pid: process.processIdentifier, startedAt: Date().timeIntervalSince1970)
            tunnel?.loadOrCreate()
        } catch {
            status = ServerHostReply(ok: false, error: error.localizedDescription)
            idleDeadline = Date().addingTimeInterval(4)
            if tunnel?.isActive == true { tunnel?.stop() }
        }
    }

    private func didExit(_ ended: Process) {
        guard java === ended else { return }
        java = nil
        input = nil
        shutdown = nil
        forceDeadline = nil
        if status.restarting, let launch {
            // Process termination guarantees closed JVM descriptors. Recheck the world and port before spawning.
            start(launch)
            return
        }
        let error = !status.ready && !status.stopping ? "服务器在就绪前退出（\(ended.terminationStatus)），请查看控制台。" : nil
        status = ServerHostReply(ok: error == nil, error: error)
        if tunnel?.isActive == true { tunnel?.stop(reason: "服务端已退出") }
        idleDeadline = Date().addingTimeInterval(4)
    }
}

@main
struct YggdrasilServerHostMain {
    @MainActor static func main() {
        guard CommandLine.arguments.count == 2 else { exit(64) }
        signal(SIGHUP, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)
        _ = setsid()
        ServerHost(directory: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)).run()
    }
}
