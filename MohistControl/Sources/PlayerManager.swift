import Foundation
import Combine
import CryptoKit

struct PlayerRecord: Identifiable, Hashable {
    let name: String
    let uuid: String?
    let online: Bool
    let op: Bool
    let whitelisted: Bool
    let banned: Bool
    let banReason: String?
    let banExpires: Date?

    var id: String { name.lowercased() }
    var isPermanentBan: Bool { banned && banExpires == nil }
}

private struct PendingUnban: Codable {
    let player: String
    let expiresAt: Date
}

@MainActor
final class PlayerManager: ObservableObject {
    @Published var players: [PlayerRecord] = []
    @Published var banner: String? = nil
    @Published var bannerIsError = false
    @Published var busy = false
    @Published private(set) var restoresNames = false
    @Published private(set) var sessions: [String: PlayerSession] = [:]

    private weak var controller: ServerController?
    private let sessionLog = PlayerSessionLog()
    private var configuredDir: String = ""
    private var pending: [String: PendingUnban] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return f
    }()

    private static let displayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    // MARK: - Configuration

    func configure(controller: ServerController) {
        self.controller = controller
        let dir = controller.serverDir.path
        guard dir != configuredDir else {
            refresh(controller: controller)
            return
        }
        configuredDir = dir
        sessions = [:]
        restoresNames = SkinIdentity.restoresNames(in: controller.serverDir)
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        pending.removeAll()
        loadPending(controller: controller)
        refresh(controller: controller)
    }

    // MARK: - Roster

    func refreshSessions(controller: ServerController) async {
        guard let start = controller.startedAt else {
            if !sessions.isEmpty { sessions = [:] }
            return
        }
        guard !controller.players.isEmpty || !sessions.isEmpty else { return }
        let dir = controller.serverDir
        let log = ServerLogReader.url(in: dir, managed: controller.isServerHostManaged)
        let online = Set(controller.players.map { $0.lowercased() })
        let result = await sessionLog.read(log, startedAt: start, online: online)
        guard !Task.isCancelled, controller.serverDir == dir, controller.startedAt == start else { return }
        if sessions != result { sessions = result }
    }

    func refresh(controller: ServerController) {
        let dir = controller.serverDir
        let onlineSet = Set(controller.players.map { $0.lowercased() })
        let usercache = Self.profiles(in: dir)
        let ops = Self.readArray(dir.appendingPathComponent("ops.json"))
        let whitelist = Self.readArray(dir.appendingPathComponent("whitelist.json"))
        let bannedEntries = Self.readArray(dir.appendingPathComponent("banned-players.json"))

        var uuidMap: [String: String] = [:]
        for e in usercache + ops + whitelist + bannedEntries {
            if let name = e["name"] as? String, let uuid = e["uuid"] as? String, uuidMap[name.lowercased()] == nil {
                uuidMap[name.lowercased()] = uuid
            }
        }

        var opSet = Set<String>()
        for e in ops {
            if let n = e["name"] as? String { opSet.insert(n.lowercased()) }
        }
        var whiteSet = Set<String>()
        for e in whitelist {
            if let n = e["name"] as? String { whiteSet.insert(n.lowercased()) }
        }

        struct BanInfo {
            var reason: String
            var expires: Date?
        }
        var banMap: [String: BanInfo] = [:]
        for e in bannedEntries {
            guard let n = e["name"] as? String else { continue }
            let expires = Self.parseExpires(e["expires"])
            if let exp = expires, exp <= Date() { continue }
            banMap[n.lowercased()] = BanInfo(
                reason: (e["reason"] as? String)?.isEmpty == false ? (e["reason"] as! String) : "未说明原因",
                expires: expires
            )
        }
        // Merge app-side pending timed bans (for countdown accuracy / file race)
        for (key, p) in pending {
            if p.expiresAt <= Date() { continue }
            if banMap[key] == nil {
                banMap[key] = BanInfo(reason: banMap[key]?.reason ?? "违反服务器规则", expires: p.expiresAt)
            } else {
                banMap[key]?.expires = p.expiresAt
            }
        }

        var names = Set<String>()
        names.formUnion(onlineSet)
        for e in usercache {
            if let n = e["name"] as? String { names.insert(n.lowercased()) }
        }
        for e in ops { if let n = e["name"] as? String { names.insert(n.lowercased()) } }
        for e in whitelist { if let n = e["name"] as? String { names.insert(n.lowercased()) } }
        for e in bannedEntries { if let n = e["name"] as? String { names.insert(n.lowercased()) } }

        var records: [PlayerRecord] = []
        // preserve display capitalization: prefer online name / usercache name
        var displayNames: [String: String] = [:]
        for n in controller.players { displayNames[n.lowercased()] = n }
        for e in usercache { if let n = e["name"] as? String { displayNames[n.lowercased()] = displayNames[n.lowercased()] ?? n } }
        for e in ops { if let n = e["name"] as? String { displayNames[n.lowercased()] = n } }
        for e in whitelist { if let n = e["name"] as? String { displayNames[n.lowercased()] = n } }
        for e in bannedEntries { if let n = e["name"] as? String { displayNames[n.lowercased()] = n } }

        for key in names {
            let name = displayNames[key] ?? key
            let ban = banMap[key]
            records.append(PlayerRecord(
                name: name,
                uuid: uuidMap[key],
                online: onlineSet.contains(key),
                op: opSet.contains(key),
                whitelisted: whiteSet.contains(key),
                banned: ban != nil,
                banReason: ban?.reason,
                banExpires: ban?.expires
            ))
        }
        players = records.sorted {
            if $0.online != $1.online { return $0.online }
            if $0.banned != $1.banned { return !$0.banned }
            if $0.op != $1.op { return $0.op }
            return $0.name.lowercased() < $1.name.lowercased()
        }
    }

    func banExpiryText(for player: PlayerRecord) -> String? {
        guard player.banned else { return nil }
        guard let exp = player.banExpires else { return "永久封禁" }
        let remain = max(0, Int(exp.timeIntervalSinceNow))
        let d = remain / 86400, h = (remain % 86400) / 3600, m = (remain % 3600) / 60
        let remainText: String
        if d > 0 { remainText = "\(d) 天 \(h) 小时" }
        else if h > 0 { remainText = "\(h) 小时 \(m) 分钟" }
        else { remainText = "\(max(1, m)) 分钟" }
        return "封禁至 \(Self.displayFormatter.string(from: exp)) · 剩余 \(remainText)"
    }

    // MARK: - Actions

    func kick(player: String, reason: String, controller: ServerController) -> Bool {
        guard controller.state != .stopped else {
            setBanner("请先启动服务器，再踢出玩家（在线玩家才会被踢出）", error: true)
            return false
        }
        let r = ModerationReasonField.clean(reason)
        controller.sendCommand("kick \(player) \(r)")
        setBanner("已发送踢出指令：\(player)（原因：\(r)）", error: false)
        return true
    }

    func ban(player: String, durationSeconds: TimeInterval?, reason: String, controller: ServerController) async -> Bool {
        let name = player.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            setBanner("玩家名不能为空", error: true)
            return false
        }
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        let r = ModerationReasonField.clean(reason)
        let expires: Date? = (durationSeconds != nil && durationSeconds! > 0) ? Date().addingTimeInterval(durationSeconds!) : nil
        let dir = controller.serverDir
        let uuid = lookupUUID(name, dir: dir)
        let key = name.lowercased()

        if controller.state != .stopped {
            controller.sendCommand("ban \(name) \(r)")
            try? await Task.sleep(nanoseconds: 900_000_000)
        }
        // Persist ban entry with our desired expiry/reason (server cache uses timer pardon while running; file expiry helps after restart)
        Self.upsertBanEntry(dir: dir, name: name, uuid: uuid, expires: expires, reason: r)

        if let expires {
            let p = PendingUnban(player: name, expiresAt: expires)
            pending[key] = p
            savePending(dir: dir)
            scheduleUnban(player: name, expiresAt: expires, controller: controller)
            setBanner("已封禁 \(name)，将于 \(Self.displayFormatter.string(from: expires)) 自动解封（原因：\(r)）", error: false)
        } else {
            pending.removeValue(forKey: key)
            tasks[key]?.cancel(); tasks.removeValue(forKey: key)
            savePending(dir: dir)
            setBanner("已永久封禁 \(name)（原因：\(r)）", error: false)
        }
        refresh(controller: controller)
        return true
    }

    func unban(player: String, controller: ServerController) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let name = player
        let key = name.lowercased()
        pending.removeValue(forKey: key)
        tasks[key]?.cancel(); tasks.removeValue(forKey: key)
        let dir = controller.serverDir
        savePending(dir: dir)

        if controller.state != .stopped {
            controller.sendCommand("pardon \(name)")
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        Self.removeBanEntry(dir: dir, name: name)
        refresh(controller: controller)
        setBanner("已解封 \(name)", error: false)
    }

    // MARK: - Timed unbans

    private func scheduleUnban(player: String, expiresAt: Date, controller: ServerController) {
        let key = player.lowercased()
        tasks[key]?.cancel()
        let delay = max(0, expiresAt.timeIntervalSinceNow)
        tasks[key] = Task { [weak self, weak controller] in
            let nanos = UInt64(min(delay, 34_000_000) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self, let controller else { return }
            await self.performTimedUnban(player: player, controller: controller)
        }
    }

    private func performTimedUnban(player: String, controller: ServerController) async {
        let key = player.lowercased()
        guard let p = pending[key], p.expiresAt <= Date().addingTimeInterval(1) else { return }
        pending.removeValue(forKey: key)
        tasks.removeValue(forKey: key)
        let dir = controller.serverDir
        savePending(dir: dir)
        if controller.state != .stopped {
            controller.sendCommand("pardon \(player)")
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        Self.removeBanEntry(dir: dir, name: player)
        refresh(controller: controller)
        setBanner("封禁时间到，已自动解封 \(player)", error: false)
        // If controller exists and still needs another wait (unlikely)
    }

    private func loadPending(controller: ServerController) {
        let url = controller.serverDir.appendingPathComponent(".panel-pending-unbans.json")
        guard let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let list = try? decoder.decode([PendingUnban].self, from: data) else { return }
        for p in list {
            pending[p.player.lowercased()] = p
            if p.expiresAt <= Date() {
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard let self else { return }
                    await self.expireNow(player: p.player, controller: controller)
                }
            } else {
                scheduleUnban(player: p.player, expiresAt: p.expiresAt, controller: controller)
            }
        }
    }

    private func expireNow(player: String, controller: ServerController) async {
        let key = player.lowercased()
        pending.removeValue(forKey: key)
        tasks[key]?.cancel(); tasks.removeValue(forKey: key)
        let dir = controller.serverDir
        savePending(dir: dir)
        if controller.state != .stopped {
            controller.sendCommand("pardon \(player)")
        }
        Self.removeBanEntry(dir: dir, name: player)
        refresh(controller: controller)
    }

    private func savePending(dir: URL) {
        let url = dir.appendingPathComponent(".panel-pending-unbans.json")
        let list = Array(pending.values).sorted { $0.expiresAt < $1.expiresAt }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(list) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - banned-players.json / usercache helpers

    // Mohist can clear usercache.json during startup. Forge keeps a separate
    // UUID index, including profiles that never played in this world.
    private nonisolated static func forgeProfiles(in dir: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("usernamecache.json")),
              let names = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return names
    }

    // A stats file can outlive both the player's cache entry and their .dat file.
    nonisolated static func namesByUUID(in dir: URL) -> [UUID: String] {
        var names: [UUID: String] = [:]
        for filename in ["banned-players.json", "whitelist.json", "ops.json", "usercache.json"] {
            for row in readArray(dir.appendingPathComponent(filename)) {
                guard let value = row["uuid"] as? String, let id = UUID(uuidString: value),
                      let name = row["name"] as? String, ServerRoster.validName(name) else { continue }
                names[id] = name
            }
        }
        for (key, name) in forgeProfiles(in: dir) {
            if let id = UUID(uuidString: key), names[id] == nil, ServerRoster.validName(name) { names[id] = name }
        }
        return names
    }

    private static func profiles(in dir: URL) -> [[String: Any]] {
        let cached = readArray(dir.appendingPathComponent("usercache.json"))
        let forgeNames = forgeProfiles(in: dir)
        guard !forgeNames.isEmpty else { return cached }
        let properties = ServerProperties.read(url: dir.appendingPathComponent("server.properties"))
        let world = dir.appendingPathComponent(properties["level-name"] ?? "world")
        let playerdata = world.appendingPathComponent("playerdata")
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: playerdata.path) else { return cached }
        let known = Set(cached.compactMap { ($0["uuid"] as? String)?.lowercased() })
        var result = cached
        for file in files where file.hasSuffix(".dat") {
            let uuid = String(file.dropLast(4)).lowercased()
            guard !known.contains(uuid), let name = forgeNames[uuid], ServerRoster.validName(name) else { continue }
            result.append(["name": name, "uuid": uuid])
        }
        return result
    }

    private func lookupUUID(_ name: String, dir: URL) -> String {
        let cache = Self.profiles(in: dir)
        for e in cache {
            if let n = e["name"] as? String, n.lowercased() == name.lowercased(), let u = e["uuid"] as? String {
                return u
            }
        }
        let banned = Self.readArray(dir.appendingPathComponent("banned-players.json"))
        for e in banned {
            if let n = e["name"] as? String, n.lowercased() == name.lowercased(), let u = e["uuid"] as? String, !u.isEmpty {
                return u
            }
        }
        return Self.offlineUUID(name: name)
    }

    private static func offlineUUID(name: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(("OfflinePlayer:" + name).utf8))
        var b = [UInt8](digest)
        b[6] = (b[6] & 0x0F) | 0x30
        b[8] = (b[8] & 0x3F) | 0x80
        let hex = b.map { String(format: "%02x", $0) }.joined()
        let s = Array(hex)
        return "\(String(s[0..<8]))-\(String(s[8..<12]))-\(String(s[12..<16]))-\(String(s[16..<20]))-\(String(s[20..<32]))"
    }

    private static func upsertBanEntry(dir: URL, name: String, uuid: String, expires: Date?, reason: String) {
        let url = dir.appendingPathComponent("banned-players.json")
        var entries = readArray(url)
        let expiresText: String
        if let expires {
            expiresText = dateFormatter.string(from: expires)
        } else {
            expiresText = "forever"
        }
        var found = false
        for i in entries.indices {
            if let n = entries[i]["name"] as? String, n.lowercased() == name.lowercased() {
                entries[i]["uuid"] = entries[i]["uuid"] as? String ?? uuid
                entries[i]["name"] = name
                entries[i]["source"] = "Server"
                entries[i]["expires"] = expiresText
                entries[i]["reason"] = reason
                if entries[i]["created"] == nil { entries[i]["created"] = dateFormatter.string(from: Date()) }
                found = true
                break
            }
        }
        if !found {
            entries.append([
                "uuid": uuid,
                "name": name,
                "created": dateFormatter.string(from: Date()),
                "source": "Server",
                "expires": expiresText,
                "reason": reason
            ])
        }
        writeArray(entries, to: url)
    }

    private static func removeBanEntry(dir: URL, name: String) {
        let url = dir.appendingPathComponent("banned-players.json")
        var entries = readArray(url)
        let before = entries.count
        entries.removeAll { ($0["name"] as? String)?.lowercased() == name.lowercased() }
        if entries.count != before {
            writeArray(entries, to: url)
        }
    }

    private static func parseExpires(_ value: Any?) -> Date? {
        guard let s = value as? String else { return nil }
        if s.lowercased() == "forever" || s.isEmpty { return nil }
        return dateFormatter.date(from: s)
    }

    private nonisolated static func readArray(_ url: URL) -> [[String: Any]] {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
        if let arr = obj as? [[String: Any]] { return arr }
        if let dict = obj as? [String: Any] { return [dict] }
        return []
    }

    private static func writeArray(_ entries: [[String: Any]], to url: URL) {
        if let data = try? JSONSerialization.data(withJSONObject: entries, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func setBanner(_ text: String, error: Bool) {
        banner = text
        bannerIsError = error
    }
}
