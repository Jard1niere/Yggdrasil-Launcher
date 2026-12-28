import Foundation
import Combine

struct MohistBuildInfo: Identifiable {
    let id: Int
    let sha256: String
    let buildDate: String
    let commitHash: String
    let changelog: String
    let author: String
    let forgeVersion: String?
    let neoforgeVersion: String?

    var shortCommit: String { String(commitHash.prefix(8)) }
    var dateLabel: String { String(buildDate.prefix(10)) }
}

private struct MohistVersionDTO: Decodable {
    let name: String
}

private struct MohistBuildDTO: Decodable {
    struct CommitDTO: Decodable {
        let hash: String
        let changelog: String
        let author: String
    }
    struct LoaderDTO: Decodable {
        let forge_version: String?
        let neoforge_version: String?
    }
    let id: Int
    let file_sha256: String
    let build_date: String
    let commit: CommitDTO
    let loader: LoaderDTO
}

@MainActor
final class VersionManager: ObservableObject {
    @Published var versions: [String] = []
    @Published var selectedVersion: String = "1.20.1"
    @Published var latestBuild: MohistBuildInfo? = nil
    @Published var loadingVersions = false
    @Published var loadingBuild = false
    @Published var downloading = false
    @Published var downloadProgress: Double = 0
    @Published var downloadStatus: String = ""
    @Published var errorMessage: String? = nil

    private var buildCache: [String: MohistBuildInfo] = [:]
    private var loaded = false
    private var downloadSession: URLSession?
    private var activeDelegate: MohistDownloadDelegate?

    func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        Task { await loadVersions() }
    }

    func loadVersions() async {
        loadingVersions = true
        errorMessage = nil
        defer { loadingVersions = false }
        do {
            let list: [MohistVersionDTO] = try await fetchJSON(
                "https://api.mohistmc.com/project/mohist/versions"
            )
            versions = list.map(\.name).sorted { Self.versionGreater($0, $1) }
            if !versions.contains(selectedVersion) {
                selectedVersion = versions.first ?? selectedVersion
            }
            await loadLatestBuild(for: selectedVersion)
        } catch {
            errorMessage = "获取版本列表失败：\(error.localizedDescription)"
        }
    }

    func selectVersion(_ version: String) {
        selectedVersion = version
        errorMessage = nil
        if let cached = buildCache[version] {
            latestBuild = cached
            return
        }
        latestBuild = nil
        Task { await loadLatestBuild(for: version) }
    }

    func loadLatestBuild(for version: String) async {
        if let cached = buildCache[version] {
            if selectedVersion == version { latestBuild = cached }
            return
        }
        if selectedVersion == version { loadingBuild = true; latestBuild = nil }
        defer { if selectedVersion == version { loadingBuild = false } }
        do {
            let list: [MohistBuildDTO] = try await fetchJSON(
                "https://api.mohistmc.com/project/mohist/\(version)/builds"
            )
            guard let b = list.first else {
                if selectedVersion == version { latestBuild = nil; errorMessage = "该版本暂时没有可用构建" }
                return
            }
            let info = MohistBuildInfo(
                id: b.id,
                sha256: b.file_sha256,
                buildDate: b.build_date,
                commitHash: b.commit.hash,
                changelog: b.commit.changelog,
                author: b.commit.author,
                forgeVersion: b.loader.forge_version,
                neoforgeVersion: b.loader.neoforge_version
            )
            buildCache[version] = info
            if selectedVersion == version { latestBuild = info }
        } catch {
            if selectedVersion == version {
                errorMessage = "获取 \(version) 构建信息失败：\(error.localizedDescription)"
            }
        }
    }

    func jarFilename(version: String, build: MohistBuildInfo) -> String {
        "mohist-\(version)-\(build.shortCommit)-server.jar"
    }

    func downloadLatest(
        version: String,
        build: MohistBuildInfo,
        into directory: URL,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        guard !downloading else { return }
        guard let url = URL(string: "https://api.mohistmc.com/project/mohist/\(version)/builds/\(build.id)/download") else {
            errorMessage = "下载地址无效"
            return
        }
        let filename = jarFilename(version: version, build: build)
        let destination = directory.appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: destination.path) {
            errorMessage = "这个构建已经下载过了：\(filename)"
            return
        }

        errorMessage = nil
        downloading = true
        downloadProgress = 0
        downloadStatus = "正在连接下载服务器…"

        let delegate = MohistDownloadDelegate(
            destination: destination,
            expectedSHA256: build.sha256,
            progress: { [weak self] progress, status in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.downloadProgress = progress
                    self.downloadStatus = status
                }
            },
            completion: { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.downloading = false
                    self.downloadSession?.invalidateAndCancel()
                    self.downloadSession = nil
                    self.activeDelegate = nil
                    switch result {
                    case .success:
                        self.downloadProgress = 1
                        self.downloadStatus = "下载完成"
                    case .failure(let error):
                        self.errorMessage = "下载失败：\(error.localizedDescription)"
                    }
                    completion(result)
                }
            }
        )
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 1800
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        self.downloadSession = session
        self.activeDelegate = delegate
        session.downloadTask(with: url).resume()
    }

    private func fetchJSON<T: Decodable>(_ urlString: String) async throws -> T {
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue("Yggdrasil/2.1 (macOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await PanelHTTP.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "Yggdrasil", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func versionGreater(_ a: String, _ b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return a > b
    }
}

final class MohistDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let destination: URL
    let expectedSHA256: String
    let progressHandler: (Double, String) -> Void
    let completion: (Result<URL, Error>) -> Void
    private var finished = false
    private let lock = NSLock()

    init(destination: URL,
         expectedSHA256: String,
         progress: @escaping (Double, String) -> Void,
         completion: @escaping (Result<URL, Error>) -> Void) {
        self.destination = destination
        self.expectedSHA256 = expectedSHA256
        self.progressHandler = progress
        self.completion = completion
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 {
            let p = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0), 1)
            let cur = Self.size(totalBytesWritten)
            let total = Self.size(totalBytesExpectedToWrite)
            progressHandler(p, String(format: "下载中 %.0f%% · %@ / %@", p * 100, cur, total))
        } else {
            progressHandler(0, "已下载 \(Self.size(totalBytesWritten))")
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                finish(.failure(NSError(domain: "Yggdrasil", code: http.statusCode,
                                    userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])))
            return
        }
        let temp = destination.appendingPathExtension("part")
        do {
            let dir = destination.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: temp)
            try FileManager.default.moveItem(at: location, to: temp)
            if !expectedSHA256.isEmpty {
                guard let sha = Self.sha256(of: temp) else {
                    throw NSError(domain: "Yggdrasil", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "无法计算 SHA256"])
                }
                if sha.lowercased() != expectedSHA256.lowercased() {
                    try? FileManager.default.removeItem(at: temp)
                    throw NSError(domain: "Yggdrasil", code: 3,
                                  userInfo: [NSLocalizedDescriptionKey: "SHA256 校验失败，已删除下载文件"])
                }
            }
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: temp, to: destination)
            progressHandler(1, "SHA256 校验通过，已保存")
            finish(.success(destination))
        } catch {
            try? FileManager.default.removeItem(at: temp)
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        completion(result)
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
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
        } catch {
            return nil
        }
        guard p.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return text.split(separator: " ").first.map(String.init)
    }
}
