import Foundation

struct PlayerSession: Equatable {
    let since: Date
    let observedOnly: Bool

    static func clock(seconds: Int) -> String {
        String(format: "%02ld:%02ld:%02ld", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}

// Read the whole current run once, independently of the visible console's tail limit.
// Subsequent refreshes only consume newly appended lines.
actor PlayerSessionLog {
    private var reader = ServerLogReader()
    private var source: URL?
    private var runStart: Date?
    private var sessions: [String: PlayerSession] = [:]

    func read(_ url: URL, startedAt: Date, online: Set<String>, now: Date = Date()) -> [String: PlayerSession] {
        if source != url || runStart != startedAt {
            reader = ServerLogReader()
            sessions = [:]
            source = url
            runStart = startedAt
        }

        // Console stamps contain only HH:mm:ss. Count midnight crossings even on
        // non-player lines and anchor the final one to the file's modification day.
        var day = 0
        var previous = 0
        var joins: [String: (day: Int, seconds: Int)] = [:]
        reader.read(url) { raw in
            let line = ConsoleText.plain(raw).trimmingCharacters(in: .whitespaces)
            guard let seconds = Self.clockSeconds(line) else { return }
            if previous - seconds > 43_200 { day += 1 }
            previous = seconds
            let message = ServerRoster.message(line)
            guard let event = ServerRoster.playerEvent(in: message) else { return }
            let id = event.name.lowercased()
            joins[id] = event.joined ? (day, seconds) : nil
            if !event.joined { sessions[id] = nil }
        }

        if !joins.isEmpty {
            let calendar = Calendar.current
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            let lastDay = calendar.startOfDay(for: min(modified, now))
            for (id, join) in joins {
                guard let date = calendar.date(byAdding: .day, value: join.day - day, to: lastDay),
                      let time = calendar.date(bySettingHour: join.seconds / 3600, minute: join.seconds / 60 % 60,
                                              second: join.seconds % 60, of: date),
                      time >= startedAt.addingTimeInterval(-1), time <= now else { continue }
                sessions[id] = PlayerSession(since: max(time, startedAt), observedOnly: false)
            }
        }
        // A list response can be the only evidence after a log rotation. Show a
        // lower bound in that case rather than using the server's uptime.
        sessions = sessions.filter { online.contains($0.key) || joins[$0.key] != nil }
        for id in online where sessions[id] == nil {
            sessions[id] = PlayerSession(since: now, observedOnly: true)
        }
        return sessions.filter { online.contains($0.key) }
    }

    private static func clockSeconds(_ line: String) -> Int? {
        // Mohist uses [HH:mm:ss INFO], NeoForge can prepend a localized date
        // and append milliseconds inside the same brackets.
        guard line.first == "[", let end = line.prefix(48).firstIndex(of: "]") else { return nil }
        let header = line[..<end].dropFirst()
        guard let colon = header.firstIndex(of: ":"),
              let start = header.index(colon, offsetBy: -2, limitedBy: header.startIndex) else { return nil }
        let parts = header[start...].prefix(8).split(separator: ":")
        guard parts.count == 3, let hour = Int(parts[0]), let minute = Int(parts[1]), let second = Int(parts[2]),
              (0..<24).contains(hour), (0..<60).contains(minute), (0..<60).contains(second) else { return nil }
        return hour * 3600 + minute * 60 + second
    }
}

struct PlayerTimeTotal: Identifiable {
    let id: UUID
    var name: String?
    var ticks: Int64 = 0
    var allowName = false

    var displayName: String { name ?? String(id.uuidString.prefix(8)) + "…" }
    var seconds: Int { Int(ticks / 20) }
}

struct VersionPlaytime: Identifiable {
    let id: String
    let instances: [String]
    let players: [PlayerTimeTotal]
    let unreadable: Int

    var seconds: Int { Int(players.reduce(Int64(0)) { $0 + $1.ticks } / 20) }

    private struct Bucket {
        var instances = Set<String>()
        var totals: [UUID: PlayerTimeTotal] = [:]
        var unreadable = 0
    }

    static func read(instances: [ServerInstance]) async throws -> [VersionPlaytime] {
        var groups: [String: Bucket] = [:]
        var seen = Set<URL>()
        for instance in instances {
            try Task.checkCancellation()
            let directory = instance.path
            let props = ServerProperties.read(url: directory.appendingPathComponent("server.properties"))
            let names = PlayerManager.namesByUUID(in: directory)
            let allowName = props["online-mode"]?.lowercased() != "false" || SkinIdentity.restoresNames(in: directory)
            let version = instance.mcVersion ?? instance.name
            if instance.mcVersion != nil { groups[version, default: Bucket()].instances.insert(instance.name) }

            let primary = directory.appendingPathComponent(props["level-name"] ?? "world", isDirectory: true)
            let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                                        options: [.skipsHiddenFiles])) ?? []
            let worlds = folders.filter { folder in
                folder != primary && folder.lastPathComponent != "backups" &&
                FileManager.default.fileExists(atPath: folder.appendingPathComponent("level.dat").path)
            }
            var foundStats = false
            for world in [primary] + worlds {
                let stats = world.appendingPathComponent("stats", isDirectory: true).resolvingSymlinksInPath()
                guard FileManager.default.fileExists(atPath: stats.path), seen.insert(stats).inserted else { continue }
                foundStats = true
                let savedVersion = LevelDatReader.read(levelDat: world.appendingPathComponent("level.dat"))?.versionName
                let key = savedVersion ?? version
                groups[key, default: Bucket()].instances.insert(instance.name)
                let files: [URL]
                do {
                    files = try FileManager.default.contentsOfDirectory(at: stats, includingPropertiesForKeys: nil,
                                                                       options: [.skipsHiddenFiles])
                } catch {
                    groups[key, default: Bucket()].unreadable += 1
                    continue
                }
                for file in files where file.pathExtension == "json" {
                    try Task.checkCancellation()
                    guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
                    guard let ticks = playTicks(in: file) else {
                        groups[key, default: Bucket()].unreadable += 1
                        continue
                    }
                    guard ticks > 0 else { continue }
                    var player = groups[key]?.totals[id] ?? PlayerTimeTotal(id: id)
                    player.name = player.name ?? names[id]
                    player.ticks += ticks
                    player.allowName = player.allowName || allowName
                    groups[key, default: Bucket()].totals[id] = player
                }
            }
            if !foundStats { groups[version, default: Bucket()].instances.insert(instance.name) }
        }
        return groups.map { version, group in
            let sorted = group.totals.values.sorted {
                if $0.ticks != $1.ticks { return $0.ticks > $1.ticks }
                return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            }
            return VersionPlaytime(id: version, instances: group.instances.sorted(), players: sorted, unreadable: group.unreadable)
        }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedDescending }
    }

    // Each value is a cumulative counter, including any already saved part of
    // the current login. Never add a session or an older snapshot to it.
    private static func playTicks(in file: URL) -> Int64? {
        guard let data = try? Data(contentsOf: file),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let stats = root["stats"] as? [String: Any]
        let custom = stats?["minecraft:custom"] as? [String: Any]
        let value = custom?["minecraft:play_time"] ?? custom?["minecraft:play_one_minute"] ?? root["stat.playOneMinute"]
        guard let value else { return 0 }
        guard let ticks = value as? Int64, (0...Int64(Int32.max)).contains(ticks) else { return nil }
        return ticks
    }
}
