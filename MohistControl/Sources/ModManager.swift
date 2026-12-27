import Foundation
import Combine
import AppKit
import UniformTypeIdentifiers

struct ModrinthHit: Identifiable, Decodable {
    let project_id: String
    let slug: String?
    let title: String
    let description: String
    let author: String?
    let downloads: Int?
    let icon_url: String?
    var id: String { project_id }
}

struct InstalledMod: Identifiable, Hashable {
    let url: URL
    let fileName: String
    let size: Int64
    let enabled: Bool
    var id: String { url.path }
    var displayName: String {
        if enabled { return fileName }
        return fileName.hasSuffix(".disabled") ? String(fileName.dropLast(".disabled".count)) : fileName
    }
}

private struct ModrinthSearchResponse: Decodable {
    let hits: [ModrinthHit]
    let total_hits: Int?
}

struct ModrinthVersion: Decodable {
    struct Dependency: Decodable {
        let project_id: String?
        let version_id: String?
        let dependency_type: String?
    }
    struct File: Decodable {
        let primary: Bool?
        let url: String
        let filename: String
        let hashes: [String: String]?
        let size: Int64?
    }
    let id: String
    let project_id: String
    let name: String
    let version_number: String
    let version_type: String
    let loaders: [String]
    let game_versions: [String]
    let dependencies: [Dependency]?
    let files: [File]
    let date_published: String?
}

@MainActor
final class ModManager: ObservableObject {
    @Published var query: String = ""
    @Published var results: [ModrinthHit] = []
    @Published var totalHits: Int = 0
    @Published var searching = false
    @Published var installingProjectID: String? = nil
    @Published var installStatus: String = ""
    @Published var banner: String? = nil
    @Published var bannerIsError = false
    @Published var installedMods: [InstalledMod] = []
    @Published private var installedProjectMap: [String: String] = [:]

    private let mapDefaultsKey = "yggdrasil.installedModMap"

    init() {
        let defaults = UserDefaults.standard
        let savedValue = defaults.dictionary(forKey: mapDefaultsKey)
            ?? defaults.dictionary(forKey: "mohist.installedModMap")
        if let saved = savedValue as? [String: String] {
            installedProjectMap = saved
            defaults.set(saved, forKey: mapDefaultsKey)
            defaults.removeObject(forKey: "mohist.installedModMap")
        }
    }

    // MARK: - Installed files

    func modsDirectory(for controller: ServerController) -> URL {
        controller.serverDir.appendingPathComponent("mods", isDirectory: true)
    }

    func refreshInstalled(controller: ServerController) {
        let dir = modsDirectory(for: controller)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        installedMods = urls
            .compactMap { url -> InstalledMod? in
                let lower = url.lastPathComponent.lowercased()
                let isDisabled = lower.hasSuffix(".jar.disabled")
                guard isDisabled || lower.hasSuffix(".jar") else { return nil }
                let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                return InstalledMod(url: url, fileName: url.lastPathComponent, size: size, enabled: !isDisabled)
            }
            .sorted {
                if $0.displayName.lowercased() != $1.displayName.lowercased() {
                    return $0.displayName.lowercased() < $1.displayName.lowercased()
                }
                return $0.enabled && !$1.enabled
            }
        // Drop stale project mappings (map stores canonical jar names without .disabled)
        let existing = Set(installedMods.map(\.displayName))
        installedProjectMap = installedProjectMap.filter { existing.contains($0.value) }
        saveMap()
    }

    func isInstalled(_ hit: ModrinthHit) -> Bool {
        guard let filename = installedProjectMap[hit.project_id] else { return false }
        return installedMods.contains { $0.displayName == filename }
    }

    private func saveMap() {
        UserDefaults.standard.set(installedProjectMap, forKey: mapDefaultsKey)
    }

    // MARK: - Search (Modrinth)

    func search(controller: ServerController) async {
        guard !searching else { return }
        searching = true
        banner = nil
        defer { searching = false }

        let mc = controller.activeMCVersion
        let loader = controller.activeModLoader
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        var comps = URLComponents(string: "https://api.modrinth.com/v2/search")!
        let facets = "[[\"project_type:mod\"],[\"versions:\(mc)\"],[\"categories:\(loader)\"]]"
        comps.queryItems = [
            URLQueryItem(name: "query", value: trimmed),
            URLQueryItem(name: "facets", value: facets),
            URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "index", value: trimmed.isEmpty ? "downloads" : "relevance"),
        ]
        guard let url = comps.url else {
            setBanner("搜索地址无效", error: true)
            return
        }
        do {
            let resp: ModrinthSearchResponse = try await fetchJSON(url)
            results = resp.hits
            totalHits = resp.total_hits ?? resp.hits.count
        } catch {
            setBanner("搜索失败：\(error.localizedDescription)", error: true)
        }
    }

    // MARK: - Install

    func install(hit: ModrinthHit, controller: ServerController) async {
        guard installingProjectID == nil else { return }
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再安装模组", error: true)
            return
        }
        installingProjectID = hit.project_id
        installStatus = "正在解析 \(hit.title) 的最新版本…"
        banner = nil

        let dir = modsDirectory(for: controller)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var visited = Set<String>()
            var installed: [String] = []
            try await installRecursive(
                projectID: hit.project_id,
                mc: controller.activeMCVersion,
                loader: controller.activeModLoader,
                modsDir: dir,
                visited: &visited,
                installed: &installed,
                isMain: true
            )
            refreshInstalled(controller: controller)
            if let main = installed.first {
                installedProjectMap[hit.project_id] = main
                saveMap()
            }
            if installed.isEmpty {
                setBanner("没有下载新文件（可能已经装有同名文件）", error: false)
            } else {
                setBanner("已安装：\(installed.joined(separator: "、"))", error: false)
            }
        } catch {
            setBanner("安装失败：\(error.localizedDescription)", error: true)
        }
        installingProjectID = nil
        installStatus = ""
    }

    private func installRecursive(
        projectID: String,
        mc: String,
        loader: String,
        modsDir: URL,
        visited: inout Set<String>,
        installed: inout [String],
        isMain: Bool
    ) async throws {
        if visited.contains(projectID) { return }
        visited.insert(projectID)

        guard let version = try await latestCompatibleVersion(projectID: projectID, mc: mc, loader: loader) else {
            if isMain {
                throw NSError(domain: "ModManager", code: 10,
                              userInfo: [NSLocalizedDescriptionKey: "Modrinth 上没有适配 \(loader) \(mc) 的版本"])
            }
            return
        }
        guard let file = version.files.first(where: { $0.primary == true }) ?? version.files.first else {
            if isMain {
                throw NSError(domain: "ModManager", code: 11,
                              userInfo: [NSLocalizedDescriptionKey: "该版本没有可下载的文件"])
            }
            return
        }
        let safeName = URL(fileURLWithPath: file.filename).lastPathComponent
        let dest = modsDir.appendingPathComponent(safeName)

        if FileManager.default.fileExists(atPath: dest.path) {
            if !installed.contains(safeName) { installed.append(safeName) }
        } else {
            installStatus = "正在下载 \(safeName)…"
            guard let url = URL(string: file.url) else {
                throw NSError(domain: "ModManager", code: 12,
                              userInfo: [NSLocalizedDescriptionKey: "下载地址无效"])
            }
            let (tmpURL, response) = try await PanelHTTP.download(for: URLRequest(url: url))
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw NSError(domain: "ModManager", code: http.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: "下载 \(safeName) 失败 HTTP \(http.statusCode)"])
            }
            let tempDest = dest.appendingPathExtension("part")
            try? FileManager.default.removeItem(at: tempDest)
            try FileManager.default.moveItem(at: tmpURL, to: tempDest)
            if let expected = file.hashes?["sha512"], !expected.isEmpty {
                guard let got = Self.sha512(of: tempDest) else {
                    try? FileManager.default.removeItem(at: tempDest)
                    throw NSError(domain: "ModManager", code: 13,
                                  userInfo: [NSLocalizedDescriptionKey: "无法计算 \(safeName) 的 SHA512"])
                }
                if got.lowercased() != expected.lowercased() {
                    try? FileManager.default.removeItem(at: tempDest)
                    throw NSError(domain: "ModManager", code: 14,
                                  userInfo: [NSLocalizedDescriptionKey: "\(safeName) SHA512 校验失败"])
                }
            }
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: tempDest, to: dest)
            installed.append(safeName)
        }

        for dep in version.dependencies ?? [] where (dep.dependency_type ?? "") == "required" {
            if let pid = dep.project_id, pid != projectID {
                try await installRecursive(
                    projectID: pid,
                    mc: mc,
                    loader: loader,
                    modsDir: modsDir,
                    visited: &visited,
                    installed: &installed,
                    isMain: false
                )
            }
        }
    }

    private func latestCompatibleVersion(projectID: String, mc: String, loader: String) async throws -> ModrinthVersion? {
        guard let url = URL(string: "https://api.modrinth.com/v2/project/\(projectID)/version") else { return nil }
        let list: [ModrinthVersion] = try await fetchJSON(url)
        let compatible = list.filter {
            $0.loaders.map { $0.lowercased() }.contains(loader.lowercased())
                && $0.game_versions.contains(mc)
        }
        if let release = compatible.first(where: { $0.version_type == "release" }) {
            return release
        }
        return compatible.first
    }

    // MARK: - Enable / disable / local import

    func toggle(mod: InstalledMod, controller: ServerController) {
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再启用/禁用模组", error: true)
            return
        }
        setEnabled(mod, enabled: !mod.enabled, controller: controller)
    }

    private func setEnabled(_ mod: InstalledMod, enabled: Bool, controller: ServerController) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: mod.url.path) else {
            refreshInstalled(controller: controller)
            return
        }
        let dest: URL
        if enabled {
            guard mod.url.lastPathComponent.hasSuffix(".disabled") else { return }
            let name = String(mod.url.lastPathComponent.dropLast(".disabled".count))
            dest = mod.url.deletingLastPathComponent().appendingPathComponent(name)
        } else {
            dest = URL(fileURLWithPath: mod.url.path + ".disabled")
        }
        do {
            if fm.fileExists(atPath: dest.path) {
                setBanner("目标文件已存在：\(dest.lastPathComponent)", error: true)
                return
            }
            try fm.moveItem(at: mod.url, to: dest)
            refreshInstalled(controller: controller)
            setBanner(enabled ? "已启用 \(mod.displayName)（重启服务器生效）" : "已禁用 \(mod.displayName)（重启服务器生效）", error: false)
        } catch {
            setBanner("切换模组状态失败：\(error.localizedDescription)", error: true)
        }
    }

    func setAll(enabled: Bool, controller: ServerController) {
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再批量启用/禁用模组", error: true)
            return
        }
        let fm = FileManager.default
        var changed = 0
        for mod in installedMods where mod.enabled != enabled {
            let dest: URL
            if enabled {
                guard mod.url.lastPathComponent.hasSuffix(".disabled") else { continue }
                let name = String(mod.url.lastPathComponent.dropLast(".disabled".count))
                dest = mod.url.deletingLastPathComponent().appendingPathComponent(name)
            } else {
                dest = URL(fileURLWithPath: mod.url.path + ".disabled")
            }
            do {
                if fm.fileExists(atPath: dest.path) { continue }
                try fm.moveItem(at: mod.url, to: dest)
                changed += 1
            } catch {
                setBanner("批量切换失败：\(error.localizedDescription)", error: true)
                refreshInstalled(controller: controller)
                return
            }
        }
        refreshInstalled(controller: controller)
        setBanner(enabled ? "已全部启用（\(changed) 个变化）" : "已全部禁用（\(changed) 个变化）", error: false)
    }

    func importLocal(controller: ServerController) {
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再添加本地模组", error: true)
            return
        }
        let panel = NSOpenPanel()
        panel.title = "添加本地模组"
        panel.message = "选择 .jar 模组文件，或包含模组的 .zip 压缩包（支持多选）"
        panel.prompt = "添加到实例"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        var types: [UTType] = [.zip]
        if let jar = UTType(filenameExtension: "jar") { types.append(jar) }
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK else { return }
        importURLs(panel.urls, controller: controller)
    }

    func importURLs(_ urls: [URL], controller: ServerController) {
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再添加本地模组", error: true)
            return
        }
        let fm = FileManager.default
        let dir = modsDirectory(for: controller)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var added: [String] = []
        var skipped: [String] = []
        var failures: [String] = []

        func addJar(_ src: URL) {
            let clean = Self.cleanJarName(src.lastPathComponent)
            guard clean.lowercased().hasSuffix(".jar") else { return }
            let dest = dir.appendingPathComponent(clean)
            if fm.fileExists(atPath: dest.path) {
                skipped.append(clean)
                return
            }
            do {
                try fm.copyItem(at: src, to: dest)
                added.append(clean)
            } catch {
                failures.append("\(clean): \(error.localizedDescription)")
            }
        }

        for url in urls {
            let ext = url.pathExtension.lowercased()
            if ext == "jar" {
                addJar(url)
            } else if ext == "zip" {
                let tmp = fm.temporaryDirectory.appendingPathComponent("mohist-modimport-\(UUID().uuidString)", isDirectory: true)
                try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                p.arguments = ["-x", "-k", url.path, tmp.path]
                p.standardOutput = Pipe()
                p.standardError = Pipe()
                do {
                    try p.run()
                    p.waitUntilExit()
                } catch {
                    failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                    try? fm.removeItem(at: tmp)
                    continue
                }
                if p.terminationStatus == 0,
                   let en = fm.enumerator(at: tmp, includingPropertiesForKeys: nil) {
                    for case let f as URL in en where f.lastPathComponent.lowercased().hasSuffix(".jar") {
                        addJar(f)
                    }
                } else {
                    failures.append("\(url.lastPathComponent): 解压失败")
                }
                try? fm.removeItem(at: tmp)
            } else {
                failures.append("\(url.lastPathComponent): 不支持的文件类型")
            }
        }
        refreshInstalled(controller: controller)
        var msg = "已导入 \(added.count) 个模组"
        if !skipped.isEmpty { msg += "，跳过同名 \(skipped.count) 个" }
        if !failures.isEmpty {
            msg += "，失败 \(failures.count) 个（\(failures.first ?? "")）"
            setBanner(msg, error: true)
        } else {
            setBanner(msg, error: false)
        }
    }

    private static func cleanJarName(_ raw: String) -> String {
        var name = URL(fileURLWithPath: raw).lastPathComponent
        if let regex = try? NSRegularExpression(pattern: #"^\[[^\]]*\]\s*"#) {
            let range = NSRange(name.startIndex..., in: name)
            name = regex.stringByReplacingMatches(in: name, range: range, withTemplate: "")
        }
        return name.isEmpty ? raw : name
    }

    // MARK: - Delete

    func delete(mod: InstalledMod, controller: ServerController) {
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再删除模组", error: true)
            return
        }
        let name = mod.displayName
        do {
            if FileManager.default.fileExists(atPath: mod.url.path) {
                try FileManager.default.trashItem(at: mod.url, resultingItemURL: nil)
            }
            if let key = installedProjectMap.first(where: { $0.value == name })?.key {
                installedProjectMap.removeValue(forKey: key)
                saveMap()
            }
            refreshInstalled(controller: controller)
            setBanner("已删除模组 \(name)（移到废纸篓）", error: false)
        } catch {
            setBanner("删除模组失败：\(error.localizedDescription)", error: true)
        }
    }

    // MARK: - Helpers

    private func setBanner(_ text: String, error: Bool) {
        banner = text
        bannerIsError = error
    }

    private func fetchJSON<T: Decodable>(_ url: URL) async throws -> T {
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue("Yggdrasil/2.0 (macOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await PanelHTTP.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "ModManager", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func sha512(of url: URL) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        p.arguments = ["-a", "512", url.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            return nil
        }
        guard p.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return text.split(separator: " ").first.map(String.init)
    }
}
