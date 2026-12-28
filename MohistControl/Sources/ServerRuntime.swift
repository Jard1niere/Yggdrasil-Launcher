import Foundation

/// The console belongs to the host. Minecraft rotates logs/latest.log itself.
struct ServerLogReader {
    private var inode: UInt64?
    private var offset: UInt64 = 0
    private var partial = Data()

    static func url(in directory: URL, managed: Bool) -> URL {
        directory.appendingPathComponent(managed ? "logs/yggdrasil-console.log" : "logs/latest.log")
    }

    mutating func read(_ url: URL, tailLimit: UInt64? = nil, consume: (String) -> Void) {
        guard let file = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? file.close() }
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, info.st_size >= 0 else { return }
        let size = UInt64(info.st_size)
        if inode != info.st_ino || size < offset {
            inode = info.st_ino
            offset = 0
            partial.removeAll()
        }
        if let limit = tailLimit, size > offset + limit {
            offset = size - limit
            partial.removeAll()
        }
        guard offset < size, (try? file.seek(toOffset: offset)) != nil else { return }
        while offset < size {
            let count = Int(min(size - offset, 64 * 1024))
            guard let data = try? file.read(upToCount: count), !data.isEmpty else { return }
            offset += UInt64(data.count)
            partial.append(data)
            var start = partial.startIndex
            for i in partial.indices where partial[i] == 10 || partial[i] == 13 {
                if i > start { consume(String(decoding: partial[start..<i], as: UTF8.self)) }
                start = i + 1
            }
            partial.removeSubrange(..<start)
            if partial.count > 1_048_576 { partial.removeAll() }
        }
    }
}

struct ServerRoster {
    private var names: [String: String] = [:]
    var players: [String] { names.values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending } }

    static func clean(_ line: String) -> String {
        line.replacingOccurrences(of: "\u{001B}\\[[0-9;?]*[ -/]*[@-~]|§[0-9a-fA-Fk-oK-OrR]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Server-provided display text, selectors and chat must never become commands.
    static func validName(_ name: String) -> Bool {
        (1...16).contains(name.count) && name.unicodeScalars.allSatisfy {
            $0 == "_" || CharacterSet.alphanumerics.contains($0)
        }
    }

    static func message(_ line: String) -> String {
        guard let prefix = line.range(of: "]: ") else { return line }
        return String(line[prefix.upperBound...])
    }

    static func isReady(_ line: String) -> Bool {
        let text = message(line)
        return text.hasPrefix("Done (") || text.hasPrefix("Mohist 启动成功啦")
    }

    static func playerEvent(in message: String) -> (name: String, joined: Bool)? {
        let text = message.last == "." || message.last == "。" ? message.dropLast() : message[...]
        for (marker, joining) in [(" joined the game", true), (" left the game", false),
                                  ("加入了游戏", true), ("离开了游戏", false), ("退出了游戏", false)] where text.hasSuffix(marker) {
            let name = String(text.dropLast(marker.count)).trimmingCharacters(in: .whitespaces)
            return validName(name) ? (name, joining) : nil
        }
        return nil
    }

    mutating func consume(_ line: String) {
        let text = Self.message(line)
        if let event = Self.playerEvent(in: text) {
            names[event.name.lowercased()] = event.joined ? event.name : nil
            return
        }
        // Vanilla's list command is authoritative even when the public ping samples only 12 players.
        guard text.hasPrefix("There are ") || text.hasPrefix("当前") || text.hasPrefix("共有") || text.hasPrefix("现在") else { return }
        guard let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return }
        let header = text[..<colon]
        guard header.contains("players online") || header.contains("名玩家") || header.contains("在线") else { return }
        let counts = header.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        let roster = text[text.index(after: colon)...].split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "、" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard counts.first == roster.count, roster.allSatisfy(Self.validName) else { return }
        names = Dictionary(roster.map { ($0.lowercased(), $0) }, uniquingKeysWith: { _, new in new })
    }

    mutating func reconcile(sample: [String], count: Int) {
        let visible = sample.filter(Self.validName)
        let confirmed = Dictionary(visible.map { ($0.lowercased(), $0) }, uniquingKeysWith: { _, new in new })
        if count == 0 || confirmed.count == count {
            names = count == 0 ? [:] : confirmed
        } else {
            names.merge(confirmed) { _, new in new }
        }
    }
}
