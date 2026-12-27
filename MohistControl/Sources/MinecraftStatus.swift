import Foundation
import Darwin

enum MinecraftStatus {
    struct Response: Decodable {
        struct Players: Decodable {
            struct Sample: Decodable { let name: String }
            let online: Int
            let max: Int
            let sample: [Sample]?
        }
        let players: Players
    }

    static func fetch(port: Int) -> Response.Players? {
        guard (1...65535).contains(port) else { return nil }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        ServerHostProtocol.configure(fd, timeout: 1)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }
        var packet = Data([0x00])
        appendVarInt(763, to: &packet)
        let host = "127.0.0.1".utf8CString
        appendVarInt(host.count - 1, to: &packet)
        packet.append(contentsOf: host.dropLast().map { UInt8(bitPattern: $0) })
        packet.append(UInt8((port >> 8) & 0xff))
        packet.append(UInt8(port & 0xff))
        packet.append(0x01)
        var handshake = Data()
        appendVarInt(packet.count, to: &handshake)
        handshake.append(packet)
        guard writeAll(fd, data: handshake) else { return nil }
        guard writeAll(fd, data: Data([0x01, 0x00])) else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < 1_048_576 {
            let count = Darwin.read(fd, &buffer, buffer.count)
            guard count > 0 else { return nil }
            data.append(contentsOf: buffer[..<count])
            if let payload = statusPayload(data) {
                return try? JSONDecoder().decode(Response.self, from: payload).players
            }
        }
        return nil
    }

    private static func statusPayload(_ data: Data) -> Data? {
        var index = 0
        guard let packetLength = readVarInt(data, index: &index), packetLength > 0, packetLength <= data.count - index else { return nil }
        let frameEnd = index + packetLength
        guard let packetID = readVarInt(data, index: &index), packetID == 0,
              let stringLength = readVarInt(data, index: &index), stringLength > 0,
              index + stringLength == frameEnd else { return nil }
        return data.subdata(in: index..<(index + stringLength))
    }

    private static func readVarInt(_ bytes: Data, index: inout Int) -> Int? {
        var value = 0
        for shift in stride(from: 0, through: 28, by: 7) {
            guard index < bytes.count else { return nil }
            let byte = bytes[index]
            index += 1
            value |= Int(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return value }
        }
        return nil
    }

    private static func appendVarInt(_ value: Int, to bytes: inout Data) {
        var remaining = value
        while remaining >= 0x80 {
            bytes.append(UInt8(remaining & 0x7f) | 0x80)
            remaining >>= 7
        }
        bytes.append(UInt8(remaining))
    }

    private static func writeAll(_ fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < raw.count {
                let count = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
    }
}
