import Foundation
import Combine
import AppKit
import Darwin

// MARK: - server.properties helper

enum ServerProperties {
    static func read(url: URL) -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let idx = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<idx]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
            result[key] = value
        }
        return result
    }

    static func update(url: URL, updates: [String: String]) throws {
        var lines: [String]
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            lines = text.components(separatedBy: "\n")
        } else {
            lines = ["#Minecraft server properties"]
        }
        var remaining = updates
        for i in lines.indices {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            if let newValue = remaining.removeValue(forKey: key) {
                lines[i] = "\(key)=\(newValue)"
            }
        }
        for (key, value) in remaining.sorted(by: { $0.key < $1.key }) {
            lines.append("\(key)=\(value)")
        }
        var text = lines.joined(separator: "\n")
        if !text.hasSuffix("\n") { text += "\n" }
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

// MARK: - Minimal NBT reader for level.dat

indirect enum NBTValue {
    case byte(Int8)
    case short(Int16)
    case int(Int32)
    case long(Int64)
    case double(Double)
    case string(String)
    case list([NBTValue])
    case compound([String: NBTValue])
    case other
}

enum NBTError: Error { case invalid, tooDeep }

struct NBTReader {
    let bytes: [UInt8]
    var pos = 0

    init(data: Data) {
        bytes = [UInt8](data)
    }

    private mutating func need(_ n: Int) throws {
        guard n >= 0, pos + n <= bytes.count else { throw NBTError.invalid }
    }

    mutating func u8() throws -> UInt8 {
        try need(1)
        defer { pos += 1 }
        return bytes[pos]
    }

    mutating func i8() throws -> Int8 { Int8(bitPattern: try u8()) }

    mutating func i16() throws -> Int16 {
        try need(2)
        let v = (UInt16(bytes[pos]) << 8) | UInt16(bytes[pos + 1])
        pos += 2
        return Int16(bitPattern: v)
    }

    mutating func i32() throws -> Int32 {
        try need(4)
        let v = (UInt32(bytes[pos]) << 24) | (UInt32(bytes[pos + 1]) << 16)
            | (UInt32(bytes[pos + 2]) << 8) | UInt32(bytes[pos + 3])
        pos += 4
        return Int32(bitPattern: v)
    }

    mutating func i64() throws -> Int64 {
        try need(8)
        var v: UInt64 = 0
        for i in 0..<8 { v = (v << 8) | UInt64(bytes[pos + i]) }
        pos += 8
        return Int64(bitPattern: v)
    }

    mutating func f32() throws -> Float { Float(bitPattern: try u32()) }

    mutating func f64() throws -> Double {
        try need(8)
        var v: UInt64 = 0
        for i in 0..<8 { v = (v << 8) | UInt64(bytes[pos + i]) }
        pos += 8
        return Double(bitPattern: v)
    }

    mutating func u32() throws -> UInt32 {
        try need(4)
        let v = (UInt32(bytes[pos]) << 24) | (UInt32(bytes[pos + 1]) << 16)
            | (UInt32(bytes[pos + 2]) << 8) | UInt32(bytes[pos + 3])
        pos += 4
        return v
    }

    mutating func string() throws -> String {
        let len = Int(try i16())
        guard len >= 0 else { throw NBTError.invalid }
        try need(len)
        let data = Data(bytes[pos..<(pos + len)])
        pos += len
        return String(decoding: data, as: UTF8.self)
    }

    mutating func skip(_ n: Int) throws {
        try need(n)
        pos += n
    }

    mutating func parseRoot() throws -> NBTValue {
        let type = try u8()
        guard type == 10 else { throw NBTError.invalid }
        _ = try string()
        return try readPayload(10, depth: 0)
    }

    mutating func readPayload(_ type: UInt8, depth: Int) throws -> NBTValue {
        guard depth < 128 else { throw NBTError.tooDeep }
        switch type {
        case 1: return .byte(try i8())
        case 2: return .short(try i16())
        case 3: return .int(try i32())
        case 4: return .long(try i64())
        case 5: return .double(Double(try f32()))
        case 6: return .double(try f64())
        case 7:
            let len = Int(try i32()); guard len >= 0 else { throw NBTError.invalid }
            try skip(len); return .other
        case 8: return .string(try string())
        case 9:
            let elem = try u8()
            let len = Int(try i32()); guard len >= 0, len <= 2_000_000 else { throw NBTError.invalid }
            var arr: [NBTValue] = []
            arr.reserveCapacity(min(len, 1024))
            for _ in 0..<len { arr.append(try readPayload(elem, depth: depth + 1)) }
            return .list(arr)
        case 10:
            var dict: [String: NBTValue] = [:]
            while true {
                let t = try u8()
                if t == 0 { break }
                let name = try string()
                dict[name] = try readPayload(t, depth: depth + 1)
            }
            return .compound(dict)
        case 11:
            let len = Int(try i32()); guard len >= 0 else { throw NBTError.invalid }
            try skip(len * 4); return .other
        case 12:
            let len = Int(try i32()); guard len >= 0 else { throw NBTError.invalid }
            try skip(len * 8); return .other
        default:
            throw NBTError.invalid
        }
    }
}

struct WorldLevelMeta {
    var levelName: String?
    var seed: Int64?
    var versionName: String?
    var gameType: Int?
    var difficulty: Int?
    var hardcore: Bool?
    var spawn: (Int, Int, Int)?
    var lastPlayed: Date?
}

enum LevelDatReader {
    static func read(levelDat: URL) -> WorldLevelMeta? {
        guard let raw = gunzip(levelDat) else { return nil }
        var reader = NBTReader(data: raw)
        guard let root = try? reader.parseRoot(),
              case .compound(let rootDict) = root,
              case .compound(let data)? = rootDict["Data"] else { return nil }

        var meta = WorldLevelMeta()
        if case .string(let s)? = data["LevelName"] { meta.levelName = s }
        if case .long(let n)? = data["Seed"] { meta.seed = n }
        if case .int(let n)? = data["GameType"] { meta.gameType = Int(n) }
        if case .byte(let n)? = data["Difficulty"] { meta.difficulty = Int(n) }
        if case .byte(let n)? = data["hardcore"] { meta.hardcore = n != 0 }
        if meta.seed == nil, case .compound(let wgs)? = data["WorldGenSettings"],
           case .long(let n)? = wgs["seed"] {
            meta.seed = n
        }
        if let x = intValue(data["SpawnX"]), let y = intValue(data["SpawnY"]), let z = intValue(data["SpawnZ"]) {
            meta.spawn = (x, y, z)
        }
        if case .compound(let ver)? = data["Version"], case .string(let name)? = ver["Name"] {
            meta.versionName = name
        }
        if case .long(let ms)? = data["LastPlayed"], ms > 0 {
            meta.lastPlayed = Date(timeIntervalSince1970: Double(ms) / 1000)
        }
        return meta
    }

    private static func intValue(_ value: NBTValue?) -> Int? {
        guard let value else { return nil }
        switch value {
        case .int(let n): return Int(n)
        case .short(let n): return Int(n)
        case .byte(let n): return Int(n)
        case .long(let n): return Int(n)
        default: return nil
        }
    }

    private static func gunzip(_ url: URL) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        p.arguments = ["-dc", url.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do {
            try p.run()
        } catch {
            return nil
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? data : nil
    }
}

// MARK: - level.dat editing

enum LevelDatEditor {
    enum EditError: LocalizedError {
        case invalidFile, levelNameNotFound, invalidName, tagNotFound(String)
        var errorDescription: String? {
            switch self {
            case .invalidFile: return "读取 level.dat 失败"
            case .levelNameNotFound: return "level.dat 中没有找到 LevelName 字段"
            case .invalidName: return "世界显示名过长或包含无效字符"
            case .tagNotFound(let name): return "level.dat 中没有找到 \(name) 字段"
            }
        }
    }

    static func setLevelName(levelDat: URL, newName: String) throws {
        let bytes = Array(newName.utf8)
        guard !newName.isEmpty, bytes.count <= 65535 else { throw EditError.invalidName }
        guard let raw = gunzip(levelDat) else { throw EditError.invalidFile }
        let arr = [UInt8](raw)
        let pattern: [UInt8] = [0x08, 0x00, 0x09] + Array("LevelName".utf8)
        guard let start = find(pattern, in: arr) else { throw EditError.levelNameNotFound }
        let lenPos = start + pattern.count
        guard lenPos + 2 <= arr.count else { throw EditError.invalidFile }
        let oldLen = Int(arr[lenPos]) << 8 | Int(arr[lenPos + 1])
        let valueStart = lenPos + 2
        let valueEnd = valueStart + oldLen
        guard valueEnd <= arr.count else { throw EditError.invalidFile }
        var updated = [UInt8]()
        updated.append(contentsOf: arr[..<lenPos])
        updated.append(UInt8((bytes.count >> 8) & 0xFF))
        updated.append(UInt8(bytes.count & 0xFF))
        updated.append(contentsOf: bytes)
        updated.append(contentsOf: arr[valueEnd...])
        guard let gz = gzip(Data(updated)) else { throw EditError.invalidFile }
        try gz.write(to: levelDat, options: .atomic)
    }

    static func setIntTag(levelDat: URL, name: String, value: Int32) throws {
        let nameBytes = Array(name.utf8)
        guard nameBytes.count <= 65535 else { throw EditError.invalidName }
        guard let raw = gunzip(levelDat) else { throw EditError.invalidFile }
        let bytes = [UInt8](raw)
        let pattern: [UInt8] = [0x03, UInt8((nameBytes.count >> 8) & 0xFF), UInt8(nameBytes.count & 0xFF)] + nameBytes
        guard let start = find(pattern, in: bytes) else { throw EditError.tagNotFound(name) }
        let valueStart = start + pattern.count
        guard valueStart + 4 <= bytes.count else { throw EditError.invalidFile }
        let v = UInt32(bitPattern: value)
        var updated = Array(bytes[..<valueStart])
        updated += [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        updated += bytes[(valueStart + 4)...]
        guard let gz = gzip(Data(updated)) else { throw EditError.invalidFile }
        try gz.write(to: levelDat, options: .atomic)
    }

    static func setByteTag(levelDat: URL, name: String, value: Int8) throws {
        let nameBytes = Array(name.utf8)
        guard nameBytes.count <= 65535 else { throw EditError.invalidName }
        guard let raw = gunzip(levelDat) else { throw EditError.invalidFile }
        let bytes = [UInt8](raw)
        let pattern: [UInt8] = [0x01, UInt8((nameBytes.count >> 8) & 0xFF), UInt8(nameBytes.count & 0xFF)] + nameBytes
        guard let start = find(pattern, in: bytes) else { throw EditError.tagNotFound(name) }
        let valueStart = start + pattern.count
        guard valueStart + 1 <= bytes.count else { throw EditError.invalidFile }
        var updated = Array(bytes[..<valueStart])
        updated.append(UInt8(bitPattern: value))
        updated += bytes[(valueStart + 1)...]
        guard let gz = gzip(Data(updated)) else { throw EditError.invalidFile }
        try gz.write(to: levelDat, options: .atomic)
    }

    private static func find(_ pattern: [UInt8], in haystack: [UInt8]) -> Int? {
        guard !pattern.isEmpty, haystack.count >= pattern.count else { return nil }
        for i in 0...(haystack.count - pattern.count) {
            if Array(haystack[i..<(i + pattern.count)]) == pattern { return i }
        }
        return nil
    }

    private static func gunzip(_ url: URL) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        p.arguments = ["-dc", url.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? data : nil
    }

    private static func gzip(_ data: Data) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        p.arguments = ["-c"]
        let input = Pipe()
        let output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        input.fileHandleForWriting.write(data)
        try? input.fileHandleForWriting.close()
        let out = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? out : nil
    }
}

// MARK: - World models

struct WorldInfo: Identifiable {
    let name: String
    let url: URL
    let size: Int64
    let fileCount: Int
    let modified: Date
    let meta: WorldLevelMeta?
    let isDefault: Bool

    var id: String { name }
    var displayName: String { meta?.levelName ?? name }
    var seedText: String { meta?.seed.map(String.init) ?? "—" }
    var versionText: String { meta?.versionName ?? "未知" }
    var gameModeText: String {
        switch meta?.gameType {
        case 0: return "生存"
        case 1: return "创造"
        case 2: return "冒险"
        case 3: return "旁观"
        default: return "—"
        }
    }
    var difficultyText: String {
        switch meta?.difficulty {
        case 0: return "和平"
        case 1: return "简单"
        case 2: return "普通"
        case 3: return "困难"
        default: return "—"
        }
    }
    var spawnText: String {
        guard let s = meta?.spawn else { return "—" }
        return "\(s.0), \(s.1), \(s.2)"
    }
    var hardcoreText: String { (meta?.hardcore ?? false) ? "硬核" : "普通" }

    var isNetherOrEnd: Bool {
        name.hasSuffix("_nether") || name.hasSuffix("_the_end")
    }
}

struct WorldBackup: Identifiable, Hashable {
    let url: URL
    let name: String
    let worldName: String
    let size: Int64
    let modified: Date
    var note: String = ""
    var id: String { url.path }
    var title: String { note.isEmpty ? name : note }

    // The annotation follows the ZIP through Finder renames and moves to Trash.
    private static let noteKey = "com.jard1niere.yggdrasil.backup-note"
    static let noteCapacity = 4096

    static func readNote(at url: URL) throws -> String {
        var bytes = [UInt8](repeating: 0, count: noteCapacity)
        let count = getxattr(url.path, noteKey, &bytes, noteCapacity, 0, XATTR_NOFOLLOW)
        if count < 0 {
            if errno == ENOATTR { return "" }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return String(decoding: bytes.prefix(count), as: UTF8.self)
    }

    func writeNote(_ text: String) throws {
        let data = Data(text.utf8)
        guard data.count <= Self.noteCapacity else { throw POSIXError(.E2BIG) }
        let result: Int32
        if data.isEmpty {
            result = removexattr(url.path, Self.noteKey, XATTR_NOFOLLOW)
            if result < 0 && errno == ENOATTR { return }
        } else {
            result = data.withUnsafeBytes {
                setxattr(url.path, Self.noteKey, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW)
            }
        }
        if result < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}

// MARK: - WorldManager

@MainActor
final class WorldManager: ObservableObject {
    @Published var worlds: [WorldInfo] = []
    @Published var backups: [WorldBackup] = []
    @Published var busy = false
    @Published var status = ""
    @Published var banner: String? = nil
    @Published var bannerIsError = false
    private var worldScan: Task<[WorldInfo], Never>?
    private var listingDirectory: URL?
    @Published private(set) var scanning = false

    private func setBanner(_ text: String, error: Bool = false) {
        banner = text
        bannerIsError = error
    }

    private func worldAvailable(_ world: URL) -> Bool {
        guard let conflict = WorldSession.conflict(in: world) else { return true }
        setBanner(conflict, error: true)
        return false
    }

    private var backupsDir: (ServerController) -> URL {
        { controller in controller.serverDir.appendingPathComponent("backups/worlds", isDirectory: true) }
    }

    func refresh(controller: ServerController) {
        let fm = FileManager.default
        let dir = controller.serverDir
        // Directory walks and level.dat decompression can outlast a page turn.
        worldScan?.cancel()
        if listingDirectory != dir {
            listingDirectory = dir
            worlds = []
        }
        scanning = true
        let scan = Task.detached(priority: .userInitiated) { Self.readWorlds(in: dir) }
        worldScan = scan
        Task { [weak self, weak controller] in
            let result = await scan.value
            guard let self, !scan.isCancelled, controller?.serverDir == dir else { return }
            self.worlds = result
            self.scanning = false
        }
        let bdir = backupsDir(controller)
        try? fm.createDirectory(at: bdir, withIntermediateDirectories: true)
        let bfiles = (try? fm.contentsOfDirectory(at: bdir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        backups = bfiles
            .filter { $0.pathExtension.lowercased() == "zip" }
            .map { url in
                let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
                return WorldBackup(url: url, name: url.lastPathComponent, worldName: Self.worldNameFromBackup(url.lastPathComponent),
                                   size: size, modified: modified, note: (try? WorldBackup.readNote(at: url)) ?? "")
            }
            .sorted { $0.modified > $1.modified }
    }

    private nonisolated static func readWorlds(in dir: URL) -> [WorldInfo] {
        let fm = FileManager.default
        let props = ServerProperties.read(url: dir.appendingPathComponent("server.properties"))
        let defaultLevelName = props["level-name"] ?? "world"

        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        var found: [WorldInfo] = []
        for url in items {
            if Task.isCancelled { return [] }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory == true else { continue }
            let levelDat = url.appendingPathComponent("level.dat")
            guard fm.fileExists(atPath: levelDat.path) else { continue }
            let stats = Self.directoryStats(url)
            let meta = LevelDatReader.read(levelDat: levelDat)
            let mod = (try? levelDat.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? Date.distantPast
            found.append(WorldInfo(
                name: url.lastPathComponent,
                url: url,
                size: stats.size,
                fileCount: stats.count,
                modified: mod,
                meta: meta,
                isDefault: url.lastPathComponent == defaultLevelName
            ))
        }
        return found.sorted { ($0.isDefault ? 0 : 1, $0.name) < ($1.isDefault ? 0 : 1, $1.name) }
    }

    private static func worldNameFromBackup(_ filename: String) -> String {
        let base = (filename as NSString).deletingPathExtension
        if let r = base.range(of: "_", options: .backwards) {
            let suffix = String(base[r.upperBound...])
            if suffix.count == 15, suffix.contains("-") {
                return String(base[..<r.lowerBound])
            }
        }
        return base
    }

    private nonisolated static func directoryStats(_ url: URL) -> (size: Int64, count: Int) {
        var size: Int64 = 0
        var count = 0
        guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) else {
            return (0, 0)
        }
        for case let fileURL as URL in en {
            if Task.isCancelled { break }
            if let v = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true {
                size += Int64(v.fileSize ?? 0)
                count += 1
            }
        }
        return (size, count)
    }

    // MARK: Create / edit

    func createWorld(
        folderName rawName: String,
        displayName rawDisplayName: String,
        seed: String,
        levelType: String,
        gameMode: String,
        difficulty: String,
        allowNether: Bool,
        generateStructures: Bool,
        spawnMonsters: Bool,
        spawnAnimals: Bool,
        spawnNPCs: Bool,
        spawnProtection: Int,
        controller: ServerController
    ) async -> Bool {
        guard !busy else { return false }
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再新建世界", error: true)
            return false
        }
        controller.refreshConfig()
        if let conflict = controller.worldConflict {
            setBanner(conflict, error: true)
            return false
        }
        let folder = Self.sanitizeFolder(rawName)
        guard !folder.isEmpty else {
            setBanner("世界文件夹名无效", error: true)
            return false
        }
        let targetURL = controller.serverDir.appendingPathComponent(folder, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: targetURL.path) else {
            setBanner("世界文件夹 \(folder) 已经存在", error: true)
            return false
        }
        guard controller.eulaAccepted else {
            setBanner("新建世界需要启动一次服务端生成地形，请先同意 EULA 并确认服务端能启动", error: true)
            return false
        }
        guard let spec = controller.launchCommand() else {
            setBanner("当前实例没有可启动的服务端核心", error: true)
            return false
        }

        busy = true
        banner = nil
        status = "正在生成新世界 \(folder)…（通常 5–30 秒）"
        defer { busy = false; status = "" }

        let propsURL = controller.serverDir.appendingPathComponent("server.properties")
        let oldProps = ServerProperties.read(url: propsURL)
        let oldKeys = ["level-name", "level-seed", "level-type", "gamemode", "difficulty",
                       "allow-nether", "generate-structures", "spawn-monsters", "spawn-animals",
                       "spawn-npcs", "spawn-protection"]
        let propsDict = oldKeys.reduce(into: [String: String]()) { dict, key in
            if let v = oldProps[key] { dict[key] = v }
        }
        let updates: [String: String] = [
            "level-name": folder,
            "level-seed": seed.trimmingCharacters(in: .whitespacesAndNewlines),
            "level-type": "minecraft\\:\(levelType)",
            "gamemode": gameMode,
            "difficulty": difficulty,
            "allow-nether": allowNether ? "true" : "false",
            "generate-structures": generateStructures ? "true" : "false",
            "spawn-monsters": spawnMonsters ? "true" : "false",
            "spawn-animals": spawnAnimals ? "true" : "false",
            "spawn-npcs": spawnNPCs ? "true" : "false",
            "spawn-protection": String(spawnProtection),
        ]
        do {
            try ServerProperties.update(url: propsURL, updates: updates)
            controller.refreshConfig()
        } catch {
            setBanner("写入世界配置失败：\(error.localizedDescription)", error: true)
            return false
        }

        let serverDir = controller.serverDir
        let javaExe = spec.java
        let launchArgs = spec.args
        let result = await Task.detached {
            Self.runHeadlessServer(serverDir: serverDir, java: javaExe, args: launchArgs, timeout: 150)
        }.value
        let levelDat = targetURL.appendingPathComponent("level.dat")
        guard result.ready, FileManager.default.fileExists(atPath: levelDat.path), WorldSession.lock(in: targetURL) == .free else {
            // rollback
            try? ServerProperties.update(url: propsURL, updates: propsDict)
            controller.refreshConfig()
            setBanner("生成世界失败：\(Self.lastNonEmptyLine(result.output))", error: true)
            return false
        }
        let display = rawDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !display.isEmpty, display != folder {
            _ = try? LevelDatEditor.setLevelName(levelDat: levelDat, newName: display)
        }
        refresh(controller: controller)
        setBanner("已新建世界 \(folder)（显示名 \(display.isEmpty ? folder : display)），已设为默认世界；下次启动会在新世界生成出生点")
        return true
    }

    func updateWorld(
        _ world: WorldInfo,
        folderName rawFolderName: String,
        displayName rawDisplayName: String,
        gameMode: String,
        difficulty: String,
        allowNether: Bool,
        generateStructures: Bool,
        spawnMonsters: Bool,
        spawnAnimals: Bool,
        spawnNPCs: Bool,
        spawnProtection: Int,
        controller: ServerController
    ) async -> Bool {
        guard !busy else { return false }
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再编辑世界", error: true)
            return false
        }
        guard worldAvailable(world.url) else { return false }
        let newFolder = Self.sanitizeFolder(rawFolderName)
        guard !newFolder.isEmpty else {
            setBanner("世界文件夹名无效", error: true)
            return false
        }
        let oldFolder = world.name
        let oldURL = world.url
        let newURL = controller.serverDir.appendingPathComponent(newFolder, isDirectory: true)
        if newFolder != oldFolder, FileManager.default.fileExists(atPath: newURL.path) {
            setBanner("目标文件夹 \(newFolder) 已经存在", error: true)
            return false
        }
        let display = rawDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        busy = true
        banner = nil
        status = "正在保存世界编辑…"
        defer { busy = false; status = "" }

        do {
            var finalURL = oldURL
            if newFolder != oldFolder {
                try FileManager.default.moveItem(at: oldURL, to: newURL)
                finalURL = newURL
            }
            let levelDat = finalURL.appendingPathComponent("level.dat")
            if !display.isEmpty, display != (world.meta?.levelName ?? "") {
                try LevelDatEditor.setLevelName(levelDat: levelDat, newName: display)
            }
            let gameType: Int32 = ["survival": 0, "creative": 1, "adventure": 2, "spectator": 3][gameMode] ?? 0
            let difficultyByte: Int8 = ["peaceful": 0, "easy": 1, "normal": 2, "hard": 3][difficulty] ?? 1
            try LevelDatEditor.setIntTag(levelDat: levelDat, name: "GameType", value: gameType)
            try LevelDatEditor.setByteTag(levelDat: levelDat, name: "Difficulty", value: difficultyByte)
            let propsURL = controller.serverDir.appendingPathComponent("server.properties")
            var updates: [String: String] = [
                "gamemode": gameMode,
                "difficulty": difficulty,
                "allow-nether": allowNether ? "true" : "false",
                "generate-structures": generateStructures ? "true" : "false",
                "spawn-monsters": spawnMonsters ? "true" : "false",
                "spawn-animals": spawnAnimals ? "true" : "false",
                "spawn-npcs": spawnNPCs ? "true" : "false",
                "spawn-protection": String(spawnProtection),
            ]
            let currentLevel = ServerProperties.read(url: propsURL)["level-name"] ?? "world"
            if newFolder != oldFolder && currentLevel == oldFolder {
                updates["level-name"] = newFolder
            }
            try ServerProperties.update(url: propsURL, updates: updates)
            controller.refreshConfig()
            refresh(controller: controller)
            setBanner("已保存世界 \(newFolder) 的修改")
            return true
        } catch {
            // best-effort rollback rename if moved
            if newFolder != oldFolder, FileManager.default.fileExists(atPath: newURL.path),
               !FileManager.default.fileExists(atPath: oldURL.path) {
                try? FileManager.default.moveItem(at: newURL, to: oldURL)
            }
            refresh(controller: controller)
            setBanner("编辑世界失败：\(error.localizedDescription)", error: true)
            return false
        }
    }

    private static func sanitizeFolder(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|")
        return trimmed.components(separatedBy: bad).joined(separator: "-")
    }

    private static func lastNonEmptyLine(_ text: String) -> String {
        let lines = text.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.last ?? "无输出"
    }

    private nonisolated static func runHeadlessServer(serverDir: URL, java: URL, args: [String], timeout: TimeInterval) -> (ready: Bool, output: String) {
        let fm = FileManager.default
        let logURL = fm.temporaryDirectory.appendingPathComponent("yggdrasil-worldgen-\(UUID().uuidString).log")
        fm.createFile(atPath: logURL.path, contents: nil)
        guard let logHandle = try? FileHandle(forWritingTo: logURL) else {
            return (false, "无法创建世界生成日志")
        }
        let p = Process()
        p.executableURL = java
        p.currentDirectoryURL = serverDir
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["JAVA_HOME"] = java.deletingLastPathComponent().deletingLastPathComponent().path
        env["PATH"] = "\(java.deletingLastPathComponent().path):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        p.environment = env
        let inPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = logHandle
        p.standardError = logHandle
        do {
            try p.run()
        } catch {
            try? logHandle.close()
            try? fm.removeItem(at: logURL)
            return (false, error.localizedDescription)
        }
        let deadline = Date().addingTimeInterval(timeout)
        var ready = false
        while Date() < deadline {
            if !p.isRunning { break }
            if let text = try? String(contentsOf: logURL, encoding: .utf8),
               text.contains("Done (") || text.contains("Mohist 启动成功啦") {
                ready = true
                break
            }
            Thread.sleep(forTimeInterval: 0.4)
        }
        if p.isRunning {
            let props = ServerProperties.read(url: serverDir.appendingPathComponent("server.properties"))
            let world = serverDir.appendingPathComponent(props["level-name"] ?? "world")
            let port = Int(props["server-port"] ?? "25565") ?? 0
            let pid = p.processIdentifier
            var check = ShutdownCheck(pid: pid)
            var reader = ServerLogReader()
            reader.read(logURL, tailLimit: 0) { _ in }
            if ready {
                try? inPipe.fileHandleForWriting.write(contentsOf: Data("save-all flush\nstop\n".utf8))
            } else {
                p.terminate()
            }
            // Generation runs on a worker. Never edit level.dat while Java is saving.
            while p.isRunning {
                reader.read(logURL) { check.consume(ServerRoster.message(ServerRoster.clean($0))) }
                if check.needsInspection() {
                    if check.confirmed(pid: pid, executable: java, world: world, port: port),
                       p.isRunning, ServerRestart.processStartTime(pid) == check.started,
                       WorldSession.lock(in: world) == .free {
                        kill(pid, SIGKILL)
                    }
                    check.retry()
                }
                Thread.sleep(forTimeInterval: 0.4)
            }
        }
        try? inPipe.fileHandleForWriting.close()
        try? logHandle.close()
        let output = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        try? fm.removeItem(at: logURL)
        return (ready, output)
    }

    // MARK: World actions

    func saveNote(_ draft: String, for backup: WorldBackup, controller: ServerController) throws {
        guard !busy, backup.url.deletingLastPathComponent().standardizedFileURL == backupsDir(controller).standardizedFileURL,
              let index = backups.firstIndex(of: backup) else { throw CocoaError(.fileWriteFileExists) }
        let file = try URL(fileURLWithPath: backup.url.path).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard file.isRegularFile == true, file.isSymbolicLink != true, file.fileSize == Int(backup.size),
              file.contentModificationDate == backup.modified, try WorldBackup.readNote(at: backup.url) == backup.note else {
            throw CocoaError(.fileWriteFileExists)
        }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        try backup.writeNote(text)
        backups[index].note = text
    }

    func backup(world: WorldInfo, controller: ServerController) async {
        guard !busy else { return }
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再备份世界", error: true)
            return
        }
        guard worldAvailable(world.url) else { return }
        busy = true
        banner = nil
        status = "正在备份 \(world.name)…"
        defer { busy = false; status = "" }

        let fm = FileManager.default
        let bdir = backupsDir(controller)
        let stamp = Self.formatter("yyyyMMdd-HHmmss").string(from: Date())
        var dest = bdir.appendingPathComponent("\(world.name)_\(stamp).zip")
        if fm.fileExists(atPath: dest.path) {
            dest = bdir.appendingPathComponent("\(world.name)_\(stamp)-\(Int.random(in: 100...999)).zip")
        }
        do {
            try fm.createDirectory(at: bdir, withIntermediateDirectories: true)
            let res = await Task.detached {
                Self.runProcess("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", world.url.path, dest.path])
            }.value
            guard res.code == 0, fm.fileExists(atPath: dest.path) else {
                setBanner("备份失败：\(res.output.isEmpty ? "ditto exit \(res.code)" : res.output)", error: true)
                return
            }
            refresh(controller: controller)
            let size = ByteCountFormatter.string(fromByteCount: (try? Int64(dest.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)) ?? 0, countStyle: .file)
            setBanner("已备份 \(world.name) → \(dest.lastPathComponent)（\(size)）")
        } catch {
            setBanner("备份失败：\(error.localizedDescription)", error: true)
        }
    }

    func restore(backup: WorldBackup, controller: ServerController) async {
        guard !busy else { return }
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再恢复世界", error: true)
            return
        }
        let target = controller.serverDir.appendingPathComponent(backup.worldName, isDirectory: true)
        guard worldAvailable(target) else { return }
        busy = true
        banner = nil
        status = "正在恢复 \(backup.name)…"
        defer { busy = false; status = "" }

        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("yggdrasil-restore-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: temp, withIntermediateDirectories: true)
            let res = await Task.detached {
                Self.runProcess("/usr/bin/ditto", ["-x", "-k", backup.url.path, temp.path])
            }.value
            guard res.code == 0 else {
                try? fm.removeItem(at: temp)
                setBanner("解压备份失败：\(res.output.isEmpty ? "ditto exit \(res.code)" : res.output)", error: true)
                return
            }
            let children = (try? fm.contentsOfDirectory(at: temp, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            let folder = children.first(where: { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true })
            guard let sourceFolder = folder else {
                try? fm.removeItem(at: temp)
                setBanner("备份包结构不对：里面没有世界文件夹", error: true)
                return
            }
            try? fm.createDirectory(at: backupsDir(controller), withIntermediateDirectories: true)
            if fm.fileExists(atPath: target.path) {
                let safety = backupsDir(controller).appendingPathComponent("\(backup.worldName)_pre_restore_\(Self.formatter("yyyyMMdd-HHmmss").string(from: Date())).zip")
                let saved = await Task.detached {
                    Self.runProcess("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", target.path, safety.path])
                }.value
                guard saved.code == 0, fm.fileExists(atPath: safety.path) else {
                    try? fm.removeItem(at: temp)
                    setBanner("当前世界备份失败，已取消恢复", error: true)
                    return
                }
                guard controller.state == .stopped, controller.serverDir == target.deletingLastPathComponent() else {
                    try? fm.removeItem(at: temp)
                    setBanner("服务器状态或实例已变更，已取消恢复", error: true)
                    return
                }
                guard worldAvailable(target) else {
                    try? fm.removeItem(at: temp)
                    return
                }
                try fm.trashItem(at: target, resultingItemURL: nil)
            }
            try fm.moveItem(at: sourceFolder, to: target)
            try? fm.removeItem(at: temp)
            refresh(controller: controller)
            setBanner("已从 \(backup.name) 恢复世界 \(backup.worldName)")
        } catch {
            try? fm.removeItem(at: temp)
            setBanner("恢复失败：\(error.localizedDescription)", error: true)
        }
    }

    func deleteWorld(_ world: WorldInfo, controller: ServerController) {
        guard !busy else { return }
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再删除世界", error: true)
            return
        }
        guard worldAvailable(world.url) else { return }
        do {
            try FileManager.default.trashItem(at: world.url, resultingItemURL: nil)
            refresh(controller: controller)
            setBanner("已删除世界 \(world.name)（移到废纸篓）")
        } catch {
            setBanner("删除世界失败：\(error.localizedDescription)", error: true)
        }
    }

    func deleteBackup(_ backup: WorldBackup, controller: ServerController) {
        guard !busy else { return }
        do {
            try FileManager.default.trashItem(at: backup.url, resultingItemURL: nil)
            refresh(controller: controller)
            setBanner("已删除备份 \(backup.name)")
        } catch {
            setBanner("删除备份失败：\(error.localizedDescription)", error: true)
        }
    }

    func setDefaultWorld(_ world: WorldInfo, controller: ServerController) {
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再切换默认世界", error: true)
            return
        }
        controller.refreshConfig()
        if let conflict = controller.worldConflict {
            setBanner(conflict, error: true)
            return
        }
        guard worldAvailable(world.url) else { return }
        let propsURL = controller.serverDir.appendingPathComponent("server.properties")
        do {
            try ServerProperties.update(url: propsURL, updates: ["level-name": world.name])
            controller.refreshConfig()
            refresh(controller: controller)
            setBanner("已把默认世界设为 \(world.name)（下次启动生效）")
        } catch {
            setBanner("设置默认世界失败：\(error.localizedDescription)", error: true)
        }
    }

    func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    private nonisolated static func runProcess(_ executable: String, _ args: [String]) -> (code: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        let errPipe = Pipe()
        p.standardError = errPipe
        p.standardOutput = Pipe()
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            return (-1, error.localizedDescription)
        }
        let data = errPipe.fileHandleForReading.readDataToEndOfFile()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
