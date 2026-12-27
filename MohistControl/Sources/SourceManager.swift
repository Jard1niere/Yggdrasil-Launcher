import Foundation
import Combine

struct SourceRelease: Identifiable, Codable {
    let id: String
    let provider: CoreProvider
    let mcVersion: String
    let version: String
    let title: String
    let detail: String
    let filename: String
    let downloadURL: URL
    let sha256: String?
    let isNeoForgeInstaller: Bool
}

@MainActor
final class SourceManager: ObservableObject {
    @Published var provider: CoreProvider = .neoforge
    @Published var mcVersions: [String] = []
    @Published var selectedMC: String = ""
    @Published var releases: [SourceRelease] = []
    @Published var selectedReleaseID: String? = nil
    @Published var loading = false
    @Published var installing = false
    @Published var status: String = ""
    @Published var banner: String? = nil
    @Published var bannerIsError = false
    @Published private(set) var usingCachedCatalog = false

    private var mavenVersionsCache: [String] = []
    private var versionCatalogs: [String: [String]]
    private var releaseCatalogs: [String: [SourceRelease]]
    private var activeRequest = UUID()

    init() {
        let defaults = UserDefaults.standard
        versionCatalogs = defaults.dictionary(forKey: "yggdrasil.core-version-catalogs") as? [String: [String]] ?? [:]
        if let data = defaults.data(forKey: "yggdrasil.core-release-catalogs"),
           let saved = try? JSONDecoder().decode([String: [SourceRelease]].self, from: data) {
            releaseCatalogs = saved
        } else {
            releaseCatalogs = [:]
        }
        if let data = defaults.data(forKey: "yggdrasil.neoforge-version-catalog"),
           let saved = try? JSONDecoder().decode([String].self, from: data) {
            mavenVersionsCache = saved
        }
    }

    private func showCatalog(_ versions: [String], controller: ServerController) {
        mcVersions = versions
        if !versions.contains(selectedMC) {
            var preferred = [controller.activeMCVersion]
            if provider == .neoforge {
                if controller.activeCore?.provider != .neoforge { preferred.removeAll() }
                preferred += ["1.21.1", "1.21.4", "1.20.1", "1.20.4", "1.20.6"]
            }
            selectedMC = preferred.first(where: versions.contains) ?? versions.first ?? ""
        }
        releases = releaseCatalogs[releaseKey(provider, selectedMC)] ?? []
        selectedReleaseID = releases.first?.id
    }

    var selectedRelease: SourceRelease? {
        if let id = selectedReleaseID, let r = releases.first(where: { $0.id == id }) { return r }
        return releases.first
    }

    func ensureLoaded(controller: ServerController) async {
        if !loading && (mcVersions.isEmpty || usingCachedCatalog || releases.isEmpty) {
            await loadVersions(controller: controller)
        }
    }

    func setProvider(_ newProvider: CoreProvider, controller: ServerController) async {
        guard provider != newProvider || releases.isEmpty else { return }
        if newProvider != provider { selectedMC = "" }
        provider = newProvider
        await loadVersions(controller: controller)
    }

    func selectMC(_ mc: String, controller: ServerController) async {
        guard mc != selectedMC || releases.isEmpty else { return }
        selectedMC = mc
        await loadReleases(controller: controller)
    }

    func selectRelease(_ id: String) {
        selectedReleaseID = id
    }

    func loadVersions(controller: ServerController) async {
        let request = UUID()
        activeRequest = request
        let requestedProvider = provider
        let cached = versionCatalogs[requestedProvider.rawValue] ?? []
        showCatalog(cached, controller: controller)
        usingCachedCatalog = !mcVersions.isEmpty
        loading = true
        banner = nil
        defer { if activeRequest == request { loading = false } }
        do {
            var fetchedVersions: [String]
            switch requestedProvider {
            case .neoforge:
                let xml = try await fetchText("https://maven.neoforged.net/releases/net/neoforged/neoforge/maven-metadata.xml")
                guard activeRequest == request, provider == requestedProvider else { return }
                let versions = Self.regexValues(xml, pattern: "<version>([^<]+)</version>")
                guard !versions.isEmpty else { throw SourceError.message("NeoForge 返回的目录为空") }
                mavenVersionsCache = versions
                if let data = try? JSONEncoder().encode(versions) {
                    UserDefaults.standard.set(data, forKey: "yggdrasil.neoforge-version-catalog")
                }
                var mcSet = Set<String>()
                for v in versions {
                    if v.lowercased().contains("beta") { continue }
                    if let mc = Self.neoForgeMCVersion(v) { mcSet.insert(mc) }
                }
                fetchedVersions = mcSet.sorted { Self.versionGreater($0, $1) }
            case .mohist:
                let list: [MohistVersionDTO] = try await fetchJSON("https://api.mohistmc.com/project/mohist/versions")
                guard activeRequest == request, provider == requestedProvider else { return }
                fetchedVersions = list.map(\.name).sorted { Self.versionGreater($0, $1) }
            case .paper:
                let proj: PaperProjectDTO = try await fetchJSON("https://fill.papermc.io/v3/projects/paper")
                guard activeRequest == request, provider == requestedProvider else { return }
                var all: [String] = []
                for (_, arr) in proj.versions { all.append(contentsOf: arr) }
                fetchedVersions = Array(Set(all)).sorted { Self.versionGreater($0, $1) }
            case .purpur:
                let proj: PurpurProjectDTO = try await fetchJSON("https://api.purpurmc.org/v2/purpur")
                guard activeRequest == request, provider == requestedProvider else { return }
                fetchedVersions = proj.versions.sorted { Self.versionGreater($0, $1) }
            case .fabric:
                let games: [FabricGameDTO] = try await fetchJSON("https://meta.fabricmc.net/v2/versions/game")
                guard activeRequest == request, provider == requestedProvider else { return }
                fetchedVersions = games.filter { $0.stable }.map(\.version).sorted { Self.versionGreater($0, $1) }
            }
            guard activeRequest == request, provider == requestedProvider else { return }
            guard !fetchedVersions.isEmpty else {
                setBanner("没有获取到可用的 Minecraft 版本", error: true)
                return
            }
            showCatalog(fetchedVersions, controller: controller)
            usingCachedCatalog = false
            versionCatalogs[requestedProvider.rawValue] = fetchedVersions
            UserDefaults.standard.set(versionCatalogs, forKey: "yggdrasil.core-version-catalogs")
            await loadReleases(controller: controller)
        } catch {
            guard activeRequest == request, provider == requestedProvider else { return }
            if Task.isCancelled { return }
            if mcVersions.isEmpty {
                let installed = controller.installedCores.filter { $0.provider == requestedProvider }.map(\.mcVersion)
                showCatalog(Array(Set(installed)).sorted(by: Self.versionGreater), controller: controller)
            }
            usingCachedCatalog = !mcVersions.isEmpty
            setBanner("读取 \(requestedProvider.title) 版本目录失败。\(PanelHTTP.message(error))", error: true)
        }
    }

    func loadReleases(controller: ServerController) async {
        let mc = selectedMC
        guard !mc.isEmpty else { return }
        let request = UUID()
        activeRequest = request
        let requestedProvider = provider
        loading = true
        defer { if activeRequest == request { loading = false } }
        let key = releaseKey(requestedProvider, mc)
        releases = releaseCatalogs[key] ?? []
        selectedReleaseID = releases.first?.id
        banner = nil
        do {
            var result: [SourceRelease] = []
            switch requestedProvider {
            case .neoforge:
                let prefix = Self.neoForgePrefix(forMC: mc)
                guard !prefix.isEmpty else { throw SourceError.message("无法映射 Minecraft \(mc) 到 NeoForge 版本号") }
                let versions = mavenVersionsCache.filter { $0.hasPrefix(prefix) && !$0.lowercased().contains("beta") }
                let sorted = versions.sorted { Self.versionGreater($0, $1) }.prefix(25)
                for v in sorted {
                    guard activeRequest == request, provider == requestedProvider else { return }
                    let url = URL(string: "https://maven.neoforged.net/releases/net/neoforged/neoforge/\(v)/neoforge-\(v)-installer.jar")!
                    result.append(SourceRelease(
                        id: "neoforge-\(v)", provider: .neoforge, mcVersion: mc, version: v,
                        title: "NeoForge \(v)",
                        detail: "Minecraft \(mc) · 官方 installer · 安装后生成 libraries 与启动参数",
                        filename: "neoforge-\(v)-installer.jar",
                        downloadURL: url, sha256: nil, isNeoForgeInstaller: true
                    ))
                }
                if result.isEmpty { throw SourceError.message("NeoForge 暂时没有适配 Minecraft \(mc) 的稳定版本") }
            case .mohist:
                struct BuildDTO: Decodable {
                    struct CommitDTO: Decodable { let hash: String; let changelog: String?; let author: String? }
                    let id: Int
                    let file_sha256: String
                    let build_date: String?
                    let commit: CommitDTO
                }
                let builds: [BuildDTO] = try await fetchJSON("https://api.mohistmc.com/project/mohist/\(mc)/builds")
                guard activeRequest == request, provider == requestedProvider else { return }
                guard let b = builds.first else { throw SourceError.message("Mohist \(mc) 暂时没有可用构建") }
                let short = String(b.commit.hash.prefix(8))
                let filename = "mohist-\(mc)-\(short)-server.jar"
                result.append(SourceRelease(
                    id: filename, provider: .mohist, mcVersion: mc, version: short,
                    title: "Mohist \(mc)",
                    detail: "构建 #\(b.id) · \(String((b.build_date ?? "").prefix(10))) · \(b.commit.changelog ?? "Forge/NeoForge + Bukkit")",
                    filename: filename,
                    downloadURL: URL(string: "https://api.mohistmc.com/project/mohist/\(mc)/builds/\(b.id)/download")!,
                    sha256: b.file_sha256, isNeoForgeInstaller: false
                ))
            case .paper:
                let b: PaperBuildDTO = try await fetchJSON("https://fill.papermc.io/v3/projects/paper/versions/\(mc)/builds/latest")
                guard activeRequest == request, provider == requestedProvider else { return }
                guard let d = b.downloads["server:default"] else { throw SourceError.message("Paper 没有可下载的服务端文件") }
                result.append(SourceRelease(
                    id: "paper-\(mc)-\(b.id)", provider: .paper, mcVersion: mc, version: String(b.id),
                    title: "Paper \(mc)",
                    detail: "build #\(b.id) · \(b.channel ?? "STABLE") · 高性能插件服务端（不支持 Forge/NeoForge 模组）",
                    filename: d.name, downloadURL: URL(string: d.url)!,
                    sha256: d.checksums?.sha256, isNeoForgeInstaller: false
                ))
            case .purpur:
                let info: PurpurVersionDTO = try await fetchJSON("https://api.purpurmc.org/v2/purpur/\(mc)")
                guard activeRequest == request, provider == requestedProvider else { return }
                guard let latest = info.builds.latest else { throw SourceError.message("Purpur \(mc) 没有可用构建") }
                let filename = "purpur-\(mc)-\(latest).jar"
                result.append(SourceRelease(
                    id: filename, provider: .purpur, mcVersion: mc, version: "\(latest)",
                    title: "Purpur \(mc)",
                    detail: "build #\(latest) · PurpurMC 官方下载 · Paper 分支（插件服）",
                    filename: filename,
                    downloadURL: URL(string: "https://api.purpurmc.org/v2/purpur/\(mc)/\(latest)/download")!,
                    sha256: nil, isNeoForgeInstaller: false
                ))
            case .fabric:
                let loaders: [FabricLoaderDTO] = try await fetchJSON("https://meta.fabricmc.net/v2/versions/loader/\(mc)")
                guard activeRequest == request, provider == requestedProvider else { return }
                let installers: [FabricInstallerDTO] = try await fetchJSON("https://meta.fabricmc.net/v2/versions/installer")
                guard activeRequest == request, provider == requestedProvider else { return }
                guard let loader = loaders.first(where: { $0.loader.stable })?.loader.version,
                      let installer = installers.first(where: { $0.stable })?.version else {
                    throw SourceError.message("Fabric 没有可用的 loader/installer")
                }
                let filename = "fabric-server-mc.\(mc)-loader.\(loader)-launcher.\(installer).jar"
                result.append(SourceRelease(
                    id: filename, provider: .fabric, mcVersion: mc, version: loader,
                    title: "Fabric \(mc)",
                    detail: "loader \(loader) · launcher \(installer) · FabricMC 官方服务端",
                    filename: filename,
                    downloadURL: URL(string: "https://meta.fabricmc.net/v2/versions/loader/\(mc)/\(loader)/\(installer)/server/jar")!,
                    sha256: nil, isNeoForgeInstaller: false
                ))
            }
            guard activeRequest == request, provider == requestedProvider else { return }
            releases = result
            releaseCatalogs[key] = result
            if let data = try? JSONEncoder().encode(releaseCatalogs) {
                UserDefaults.standard.set(data, forKey: "yggdrasil.core-release-catalogs")
            }
            selectedReleaseID = result.first?.id
        } catch {
            guard activeRequest == request, provider == requestedProvider else { return }
            if Task.isCancelled { return }
            usingCachedCatalog = !releases.isEmpty
            setBanner("读取 \(requestedProvider.title) \(mc) 构建失败。\(PanelHTTP.message(error))", error: true)
        }
    }

    private func releaseKey(_ provider: CoreProvider, _ mc: String) -> String {
        "\(provider.rawValue)|\(mc)"
    }

    func installSelected(controller: ServerController) async {
        guard !installing else { return }
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再安装服务端核心", error: true)
            return
        }
        guard let release = selectedRelease else {
            setBanner("还没有选择可下载的版本", error: true)
            return
        }
        installing = true
        banner = nil
        defer { installing = false }

        let dir = controller.serverDir
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("mohist-src-\(UUID().uuidString)-\(release.filename)")
        do {
            // A fresh installation can select a core before creating a named instance.
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            status = "正在下载 \(release.filename)…"
            let expectedSHA256: String?
            if release.isNeoForgeInstaller {
                expectedSHA256 = try? await fetchText(release.downloadURL.absoluteString + ".sha256")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                expectedSHA256 = release.sha256
            }
            try await downloadFile(url: release.downloadURL, to: temp, expectedSHA256: expectedSHA256)

            if release.isNeoForgeInstaller {
                guard let java = controller.javaURL(forMajor: 21) else {
                    throw SourceError.message("安装 NeoForge 需要 Java 21，但本机没有找到 Temurin 21")
                }
                status = "正在运行 NeoForge installer（下载库和补丁，请稍候）…"
                let installerDest = dir.appendingPathComponent(release.filename)
                try? FileManager.default.removeItem(at: installerDest)
                try FileManager.default.moveItem(at: temp, to: installerDest)
                let logURL = dir.appendingPathComponent("neoforge-\(release.version)-installer.log")
                let result = await Task.detached { () -> (Int32, String) in
                    let p = Process()
                    p.executableURL = java
                    p.currentDirectoryURL = dir
                    p.arguments = ["-jar", installerDest.path, "--installServer"]
                    FileManager.default.createFile(atPath: logURL.path, contents: nil)
                    guard let fh = try? FileHandle(forWritingTo: logURL) else { return (-2, "无法创建安装日志") }
                    p.standardOutput = fh
                    p.standardError = fh
                    do {
                        try p.run()
                        p.waitUntilExit()
                    } catch {
                        try? fh.close()
                        return (-1, error.localizedDescription)
                    }
                    try? fh.close()
                    let text = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
                    return (p.terminationStatus, String(text.suffix(1200)))
                }.value
                guard result.0 == 0 else {
                    throw SourceError.message("NeoForge installer 失败（exit \(result.0)）：\(Self.lastNonEmptyLine(result.1))")
                }
                try? FileManager.default.removeItem(at: installerDest)
                status = "NeoForge 安装完成，登记核心…"
            } else {
                let dest = dir.appendingPathComponent(release.filename)
                if FileManager.default.fileExists(atPath: dest.path) {
                    try? FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.moveItem(at: temp, to: dest)
                status = "下载完成，登记核心…"
            }

            controller.reloadInstalledCores()
            if release.isNeoForgeInstaller {
                if let core = controller.installedCores.first(where: { $0.provider == .neoforge && $0.version == release.version }) {
                    controller.setActiveCore(core)
                    setBanner("已安装并设为当前核心：\(core.title)（MC \(core.mcVersion)）", error: false)
                } else {
                    setBanner("NeoForge installer 已结束，但没找到 \(release.version) 的 unix_args.txt", error: true)
                }
            } else if let core = controller.installedCores.first(where: { $0.jarURL?.lastPathComponent == release.filename }) {
                controller.setActiveCore(core)
                setBanner("已安装并设为当前核心：\(core.title)", error: false)
            } else {
                setBanner("下载完成，但没有识别到对应的核心文件：\(release.filename)", error: true)
            }
            controller.instances = ServerInstance.detectAll()
        } catch {
            try? FileManager.default.removeItem(at: temp)
            setBanner("安装失败：\(error.localizedDescription)", error: true)
        }
        status = ""
    }

    // MARK: - Download / HTTP

    private func downloadFile(url: URL, to destination: URL, expectedSHA256: String?) async throws {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue("Yggdrasil/2.0 (macOS)", forHTTPHeaderField: "User-Agent")
        let (tmp, response) = try await PanelHTTP.download(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw SourceError.message("下载失败：HTTP \(http.statusCode)")
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tmp, to: destination)
        if let expected = expectedSHA256, !expected.isEmpty {
            guard let got = Self.sha256(of: destination) else {
                throw SourceError.message("无法计算 SHA256")
            }
            guard got.lowercased() == expected.lowercased() else {
                try? FileManager.default.removeItem(at: destination)
                throw SourceError.message("SHA256 校验失败，已删除下载文件")
            }
        }
    }

    private func fetchJSON<T: Decodable>(_ urlString: String) async throws -> T {
        guard let url = URL(string: urlString) else { throw SourceError.message("地址无效") }
        let data = try await fetchData(url)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func fetchText(_ urlString: String) async throws -> String {
        guard let url = URL(string: urlString) else { throw SourceError.message("地址无效") }
        let data = try await fetchData(url)
        return String(decoding: data, as: UTF8.self)
    }

    private func fetchData(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("Yggdrasil/2.0 (macOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await PanelHTTP.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw SourceError.message("HTTP \(http.statusCode)")
        }
        return data
    }

    private func setBanner(_ text: String, error: Bool) {
        banner = text
        bannerIsError = error
    }

    private func errorMessageClear() {
        banner = nil
    }

    private static func sha256(of url: URL) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        p.arguments = ["-a", "256", url.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do {
            try p.run()
            p.waitUntilExit()
        } catch { return nil }
        guard p.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return text.split(separator: " ").first.map(String.init)
    }

    private static func regexValues(_ text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard m.numberOfRanges > 1 else { return nil }
            return ns.substring(with: m.range(at: 1))
        }
    }

    private static func neoForgeMCVersion(_ version: String) -> String? {
        let parts = version.split(separator: ".").map(String.init)
        guard parts.count >= 2, let major = Int(parts[0]), let minor = Int(parts[1]) else { return nil }
        if major == 47 { return "1.20.1" }
        if major == 20 { return "1.20.\(minor)" }
        if major == 21 { return minor == 0 ? "1.21" : "1.21.\(minor)" }
        return nil
    }

    private static func neoForgePrefix(forMC mc: String) -> String {
        let parts = mc.split(separator: ".").map(String.init)
        if parts.count >= 3, parts[0] == "1", let major = Int(parts[1]), let minor = Int(parts[2]) {
            return "\(major).\(minor)."
        }
        if parts.count == 2, parts[0] == "1", let major = Int(parts[1]) {
            return "\(major).0."
        }
        return ""
    }

    private static func versionGreater(_ a: String, _ b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return a > b
    }

    private static func lastNonEmptyLine(_ text: String) -> String {
        let lines = text.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.last ?? "无输出"
    }
}

enum SourceError: Error, LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let m): return m }
    }
}

// MARK: - DTOs

private struct MohistVersionDTO: Decodable { let name: String }

private struct PaperProjectDTO: Decodable {
    let versions: [String: [String]]
}

private struct PaperBuildDTO: Decodable {
    struct Download: Decodable {
        struct Checksums: Decodable { let sha256: String? }
        let name: String
        let checksums: Checksums?
        let url: String
    }
    let id: Int
    let channel: String?
    let downloads: [String: Download]
}

private struct PurpurProjectDTO: Decodable {
    let versions: [String]
}

private struct PurpurVersionDTO: Decodable {
    struct Builds: Decodable {
        let latest: Int?
        private enum CodingKeys: CodingKey { case latest }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            if let string = try? values.decode(String.self, forKey: .latest) {
                latest = Int(string)
            } else {
                latest = try values.decodeIfPresent(Int.self, forKey: .latest)
            }
        }
    }
    let builds: Builds
}

private struct FabricGameDTO: Decodable {
    let version: String
    let stable: Bool
}

private struct FabricLoaderDTO: Decodable {
    struct Loader: Decodable { let version: String; let stable: Bool }
    let loader: Loader
}

private struct FabricInstallerDTO: Decodable {
    let version: String
    let stable: Bool
}
