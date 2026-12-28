import Foundation

enum CoreProvider: String, CaseIterable, Codable {
    case neoforge
    case mohist
    case paper
    case purpur
    case fabric

    var title: String {
        switch self {
        case .neoforge: return "NeoForge"
        case .mohist: return "Mohist"
        case .paper: return "Paper"
        case .purpur: return "Purpur"
        case .fabric: return "Fabric"
        }
    }

    var subtitle: String {
        switch self {
        case .neoforge: return "官方 · NeoForge 模组"
        case .mohist: return "Forge/NeoForge + Bukkit 混合"
        case .paper: return "PaperMC · 高性能插件服"
        case .purpur: return "PurpurMC · Paper 分支"
        case .fabric: return "FabricMC · 轻量模组服"
        }
    }

    var loader: String {
        switch self {
        case .neoforge: return "neoforge"
        case .mohist: return "mohist"
        case .paper: return "paper"
        case .purpur: return "purpur"
        case .fabric: return "fabric"
        }
    }

    var supportsMods: Bool {
        self == .neoforge || self == .mohist || self == .fabric
    }
}

struct InstalledCore: Identifiable, Hashable {
    let id: String
    let provider: CoreProvider
    let mcVersion: String
    let version: String
    let title: String
    let detail: String
    let jarURL: URL?
    let neoforgeArgsPath: String?
    let size: Int64

    var loader: String {
        switch provider {
        case .neoforge: return "neoforge"
        case .fabric: return "fabric"
        case .mohist: return mcVersion.hasPrefix("1.21") ? "neoforge" : "forge"
        case .paper: return "paper"
        case .purpur: return "purpur"
        }
    }

    var fileLabel: String {
        if let jarURL { return jarURL.lastPathComponent }
        if let neoforgeArgsPath {
            return URL(fileURLWithPath: neoforgeArgsPath).deletingLastPathComponent().lastPathComponent
        }
        return title
    }

    static func activeCoreKey(for dir: URL) -> String {
        "yggdrasil.activeCore.\(dir.lastPathComponent)"
    }

    static func savedActiveCoreID(for dir: URL) -> String? {
        let defaults = UserDefaults.standard
        if let value = defaults.string(forKey: activeCoreKey(for: dir)) { return value }
        let legacyKey = "mohist.activeCore.\(dir.lastPathComponent)"
        guard let value = defaults.string(forKey: legacyKey) else { return nil }
        defaults.set(value, forKey: activeCoreKey(for: dir))
        defaults.removeObject(forKey: legacyKey)
        return value
    }

    static func saveActiveCoreID(_ id: String?, for dir: URL) {
        if let id {
            UserDefaults.standard.set(id, forKey: activeCoreKey(for: dir))
        } else {
            UserDefaults.standard.removeObject(forKey: activeCoreKey(for: dir))
            UserDefaults.standard.removeObject(forKey: "mohist.activeCore.\(dir.lastPathComponent)")
        }
    }

    static func detect(in dir: URL) -> [InstalledCore] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []
        var cores: [InstalledCore] = []

        for url in items where url.pathExtension.lowercased() == "jar" {
            let name = url.lastPathComponent
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)

            if let m = match(name, #"^mohist-([0-9]+(?:\.[0-9]+)+)-(.+)-server\.jar$"#), m.count == 3 {
                let mc = m[1], commit = m[2]
                cores.append(InstalledCore(
                    id: name, provider: .mohist, mcVersion: mc, version: commit,
                    title: "Mohist \(mc)", detail: "构建 \(String(commit.prefix(8)))",
                    jarURL: url, neoforgeArgsPath: nil, size: size
                ))
            } else if let m = match(name, #"^paper-([0-9][0-9.]*)-([0-9]+)\.jar$"#), m.count == 3 {
                let mc = m[1], build = m[2]
                cores.append(InstalledCore(
                    id: name, provider: .paper, mcVersion: mc, version: build,
                    title: "Paper \(mc)", detail: "build \(build)",
                    jarURL: url, neoforgeArgsPath: nil, size: size
                ))
            } else if let m = match(name, #"^purpur-([0-9][0-9.]*)-([0-9]+)\.jar$"#), m.count == 3 {
                let mc = m[1], build = m[2]
                cores.append(InstalledCore(
                    id: name, provider: .purpur, mcVersion: mc, version: build,
                    title: "Purpur \(mc)", detail: "build \(build)",
                    jarURL: url, neoforgeArgsPath: nil, size: size
                ))
            } else if let m = match(name, #"^fabric-server-mc\.([0-9][0-9.]*)-loader\.([^-]+)-launcher\.([^.]+)\.jar$"#), m.count == 4 {
                let mc = m[1], loader = m[2], launcher = m[3]
                cores.append(InstalledCore(
                    id: name, provider: .fabric, mcVersion: mc, version: loader,
                    title: "Fabric \(mc)", detail: "loader \(loader) · launcher \(launcher)",
                    jarURL: url, neoforgeArgsPath: nil, size: size
                ))
            }
        }

        // NeoForge: libraries/net/neoforged/neoforge/<version>/unix_args.txt
        let nfRoot = dir.appendingPathComponent("libraries/net/neoforged/neoforge", isDirectory: true)
        if let subdirs = try? fm.contentsOfDirectory(at: nfRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for sub in subdirs {
                let ver = sub.lastPathComponent
                let argsRel = "libraries/net/neoforged/neoforge/\(ver)/unix_args.txt"
                let argsURL = dir.appendingPathComponent(argsRel)
                guard fm.fileExists(atPath: argsURL.path) else { continue }
                let parts = ver.split(separator: ".").map(String.init)
                guard parts.count >= 2, let major = Int(parts[0]), let minor = Int(parts[1]) else { continue }
                let mc = minor == 0 ? "1.\(major)" : "1.\(major).\(minor)"
                let size = Int64((try? argsURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                cores.append(InstalledCore(
                    id: "neoforge-\(ver)", provider: .neoforge, mcVersion: mc, version: ver,
                    title: "NeoForge \(ver)", detail: "Minecraft \(mc) · 官方 installer",
                    jarURL: nil, neoforgeArgsPath: argsRel, size: size
                ))
            }
        }

        return cores.sorted {
            if $0.mcVersion != $1.mcVersion { return $0.mcVersion > $1.mcVersion }
            if $0.provider != $1.provider { return $0.provider.rawValue < $1.provider.rawValue }
            return $0.version > $1.version
        }
    }

    private static func match(_ text: String, _ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let result = regex.firstMatch(in: text, range: range) else { return nil }
        var groups: [String] = []
        for i in 0..<result.numberOfRanges {
            guard let r = Range(result.range(at: i), in: text) else { return nil }
            groups.append(String(text[r]))
        }
        return groups
    }
}

struct ServerInstance: Identifiable, Hashable {
    let id: String
    let name: String
    let path: URL
    let coreTitle: String
    var mcVersion: String? = nil

    static let instancesRoot = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Developer/MinecraftServer/instances", isDirectory: true)
    static let primaryName = "1.20.1-mohist"

    var isMain: Bool { path.lastPathComponent == ServerInstance.primaryName }
    var subtitle: String { coreTitle.isEmpty ? "空实例" : coreTitle }

    static func detectAll() -> [ServerInstance] {
        let fm = FileManager.default
        let root = ServerInstance.instancesRoot
        let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        var result: [ServerInstance] = []
        for url in items {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let cores = InstalledCore.detect(in: url)
            let saved = InstalledCore.savedActiveCoreID(for: url)
            let active = cores.first(where: { $0.id == saved }) ?? cores.first
            result.append(ServerInstance(
                id: url.path,
                name: url.lastPathComponent,
                path: url,
                coreTitle: active?.title ?? "",
                mcVersion: active?.mcVersion
            ))
        }
        result.sort {
            if $0.isMain != $1.isMain { return $0.isMain }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return result
    }
}
