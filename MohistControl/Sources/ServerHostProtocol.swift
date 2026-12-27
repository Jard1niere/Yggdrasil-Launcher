import Foundation
import CryptoKit
import Darwin

struct ServerHostRequest: Codable {
    let action: String
    var java: String?
    var arguments: [String]?
    var port: Int?
    var world: String?
    var manageTunnel: Bool?
    var command: String?
    var expectedPID: pid_t?
}

struct TunnelSnapshot: Codable {
    let state: String
    let pid: pid_t?
    let status: String
    let address: String?
    let error: String?
}

struct ServerHostReply: Codable {
    var ok: Bool
    var pid: pid_t?
    var ready = false
    var stopping = false
    var restarting = false
    var error: String?
    var players: [String] = []
    var startedAt: TimeInterval?
    var tunnel: TunnelSnapshot?
}

enum ServerHostProtocol {
    static func socketPath(for directory: URL) -> String {
        let path = directory.standardizedFileURL.resolvingSymlinksInPath().path
        let digest = SHA256.hash(data: Data(path.utf8))
        let name = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.temporaryDirectory.appendingPathComponent("ygg-\(name).sock").path
    }

    static func withAddress(_ path: String, perform: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            path.utf8CString.withUnsafeBytes { buffer.copyBytes(from: $0) }
        }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                perform($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    static func configure(_ fd: Int32, timeout: TimeInterval) {
        var wait = timeval(tv_sec: Int(timeout), tv_usec: Int32(timeout.truncatingRemainder(dividingBy: 1) * 1_000_000))
        var enabled: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
    }

    static func send(_ message: some Encodable, to fd: Int32) -> Bool {
        guard var data = try? JSONEncoder().encode(message) else { return false }
        data.append(10)
        return data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return false }
            var offset = 0
            while offset < bytes.count {
                let sent = Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
                guard sent > 0 else { return false }
                offset += sent
            }
            return true
        }
    }

    static func receive<Message: Decodable>(_ type: Message.Type, from fd: Int32) -> Message? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < 1_048_576 {
            let count = Darwin.read(fd, &buffer, buffer.count)
            guard count > 0 else { return nil }
            let bytes = buffer[..<count]
            if let end = bytes.firstIndex(of: 10) {
                data.append(contentsOf: bytes[..<end])
                return try? JSONDecoder().decode(type, from: data)
            }
            data.append(contentsOf: bytes)
        }
        return nil
    }

    static func request(_ message: ServerHostRequest, socketPath: String, timeout: TimeInterval = 2) -> ServerHostReply? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        configure(fd, timeout: timeout)
        guard withAddress(socketPath, perform: { connect(fd, $0, $1) }) == 0,
              send(message, to: fd) else { return nil }
        return receive(ServerHostReply.self, from: fd)
    }

    static func status(_ socket: String) -> ServerHostReply? {
        request(ServerHostRequest(action: "status"), socketPath: socket, timeout: 0.5)
    }

    static func ensureRunning(directory: URL, launch: ServerHostRequest) -> ServerHostReply? {
        let socket = socketPath(for: directory)
        if status(socket) == nil {
            let launcher = Process()
            launcher.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/YggdrasilServerHost")
            launcher.arguments = [directory.path]
            launcher.standardInput = FileHandle.nullDevice
            launcher.standardOutput = FileHandle.nullDevice
            launcher.standardError = FileHandle.nullDevice
            do { try launcher.run() } catch { return ServerHostReply(ok: false, error: error.localizedDescription) }
            let deadline = Date().addingTimeInterval(4)
            while status(socket) == nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.06) }
        }
        return request(launch, socketPath: socket, timeout: 8) ?? status(socket)
    }
}
