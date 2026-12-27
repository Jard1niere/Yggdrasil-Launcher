import SwiftUI

// Treat formatting as presentation data. The roster parser still receives only
// plain strings, and a copied log line contains no terminal escape sequences.
struct ConsoleText {
    let time: String
    let level: String
    let tint: Color
    let message: AttributedString

    private static let header = try! NSRegularExpression(pattern:
        #"^\[(\d{2}:\d{2}:\d{2})(?:\] \[[^\]]*/| )([A-Z]{3,6})\](?::\s*|\s+)"#)
    private static let formatting = try! NSRegularExpression(pattern:
        #"(?i)\x1b\[[0-9;?]*[ -/]*[@-~]|§x(?:§[0-9a-f]){6}|§[0-9a-fk-or]"#)
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    init(_ line: LogLine) {
        let raw = line.text
        let plain = Self.plain(raw)
        var body = plain[...]
        switch line.kind {
        case .system:
            time = Self.clock.string(from: line.date)
            level = "SYS"
            if plain.hasPrefix("[控制台] ") { body = plain.dropFirst(6) }
        case .command:
            time = Self.clock.string(from: line.date)
            level = "CMD"
        case .stdout:
            if let match = Self.header.firstMatch(in: plain, range: NSRange(plain.startIndex..., in: plain)),
               let prefix = Range(match.range, in: plain), let stamp = Range(match.range(at: 1), in: plain),
               let severity = Range(match.range(at: 2), in: plain) {
                time = String(plain[stamp])
                level = String(plain[severity])
                body = plain[prefix.upperBound...]
            } else {
                time = ""
                level = ""
            }
        }
        tint = Self.color(level: level, text: String(body))
        message = Self.styled(raw, skipping: plain.utf16.count - body.utf16.count)
    }

    static func plain(_ raw: String) -> String {
        guard raw.contains("§") || raw.contains("\u{1b}") else { return raw }
        return formatting.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "")
    }

    static func color(level: String, text: String) -> Color {
        let lower = text.lowercased()
        if level == "ERROR" || level == "FATAL" || lower.contains("exception:") || text.hasPrefix("Caused by:") ||
            text.contains("✗") || (level == "SYS" && (text.contains("失败") || text.hasPrefix("错误"))) {
            return rgb(0xff8983)
        }
        if level == "WARN" || level == "WARNING" { return rgb(0xf0bd73) }
        if level == "CMD" { return rgb(0xbda5f4) }
        if lower.contains("joined the game") || text.contains("加入了游戏") || lower.hasPrefix("done (") ||
            text.contains("✓") || text.contains("启动成功") { return rgb(0x8bddae) }
        if lower.contains("left the game") || lower.contains("lost connection:") || text.contains("退出了游戏") {
            return rgb(0xedac83)
        }
        if level == "SYS" { return rgb(0x92c3ed) }
        return level == "INFO" ? AppTheme.silver : AppTheme.dim
    }

    private static let minecraft = [0x70747e, 0x637dfd, 0x00aa00, 0x00aaaa, 0xe44545, 0xaa00aa, 0xffaa00, 0xaaaaaa,
                                    0x777777, 0x6666ff, 0x55ff55, 0x55ffff, 0xff5555, 0xff55ff, 0xffff55, 0xffffff]
    private static let terminal = [0x777777, 0xe97572, 0x77cd89, 0xe7b060, 0x719adf, 0xc088d7, 0x67cbd6, 0xc4c4c4,
                                   0x929292, 0xff8983, 0x8bddae, 0xfbdd96, 0x92c3ed, 0xe3acf0, 0x8eeded, 0xffffff]

    private static func rgb(_ value: Int) -> Color {
        Color(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }

    private static func ansi(_ code: Substring, current: Color?) -> Color? {
        guard code.last == "m" else { return current }
        let values = code.dropFirst(2).dropLast().split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        var color = current
        var i = 0
        while i < values.count {
            let n = values[i]
            i += 1
            switch n {
            case 0, 39: color = nil
            case 30...37: color = rgb(terminal[n - 30])
            case 90...97: color = rgb(terminal[n - 90 + 8])
            case 38, 48:
                guard i < values.count else { break }
                let mode = values[i]
                i += 1
                if mode == 2, i + 3 <= values.count {
                    let channels = values[i..<(i + 3)]
                    if n == 38, channels.allSatisfy({ $0 <= 255 }) {
                        color = rgb(channels.reduce(0) { $0 * 256 + $1 })
                    }
                    i += 3
                } else if mode == 5, i < values.count {
                    let value = values[i]
                    i += 1
                    guard n == 38, value < 256 else { break }
                    if value < 16 { color = rgb(terminal[value]) }
                    else if value >= 232 { color = rgb((8 + (value - 232) * 10) * 0x010101) }
                    else {
                        let levels = [0, 95, 135, 175, 215, 255]
                        let v = value - 16
                        color = rgb(levels[v / 36] * 65536 + levels[v / 6 % 6] * 256 + levels[v % 6])
                    }
                }
            default: break
            }
        }
        return color
    }

    static func styled(_ raw: String, skipping prefix: Int = 0) -> AttributedString {
        var result = AttributedString()
        var skip = prefix
        var color: Color?
        var cursor = raw.startIndex
        func append(to end: String.Index) {
            let piece = raw[cursor..<end]
            guard piece.utf16.count > skip else { skip -= piece.utf16.count; return }
            let start = String.Index(utf16Offset: skip, in: piece)
            skip = 0
            var run = AttributedString(String(piece[start...]))
            if let color { run.foregroundColor = color }
            result.append(run)
        }
        if raw.contains("§") || raw.contains("\u{1b}") {
            for match in formatting.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)) {
                guard let range = Range(match.range, in: raw) else { continue }
                append(to: range.lowerBound)
                let code = raw[range]
                if code.first == "§" {
                    if code.count > 2, let value = Int(code.dropFirst(2).filter { $0 != "§" }, radix: 16) { color = rgb(value) }
                    else if let index = code.last?.hexDigitValue { color = rgb(minecraft[index]) }
                    else if code.last?.lowercased() == "r" { color = nil }
                } else { color = ansi(code, current: color) }
                cursor = range.upperBound
            }
        }
        append(to: raw.endIndex)
        return result
    }
}
