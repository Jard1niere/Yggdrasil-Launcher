import Foundation
import ImageIO
import CoreGraphics

// An offline UUID is local to the server. Only look up a matching name when
// that instance actually uses Mojang's name-based skin provider.
enum SkinIdentity: Hashable {
    case profile(String)
    case username(String)

    init?(name: String, uuid: String?, allowName: Bool) {
        if let uuid, let id = UUID(uuidString: uuid), id.uuid.6 >> 4 == 4 {
            self = .profile(id.uuidString.lowercased().replacingOccurrences(of: "-", with: ""))
        } else if allowName, ServerRoster.validName(name), name.utf8.allSatisfy({ $0 < 128 }) {
            self = .username(name.lowercased())
        } else {
            return nil
        }
    }

    static func restoresNames(in directory: URL) -> Bool {
        let path = directory.appendingPathComponent("config/skinrestorer/config.json")
        guard let data = try? Data(contentsOf: path),
              let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let join = config["join"] as? [String: Any], let fetch = join["autoFetch"] as? [String: Any],
              let providers = fetch["providers"] as? [String] else { return false }
        return fetch["enabled"] as? Bool == true && providers.first == "mojang"
    }

    var key: String {
        switch self {
        case .profile(let uuid): return "uuid-" + uuid
        case .username(let name): return "name-" + name
        }
    }
}

actor PlayerSkin {
    static let shared = PlayerSkin()
    private let session: URLSession
    private let cache: URL
    private var pending: [SkinIdentity: Task<CGImage?, Never>] = [:]
    private var retryAfter: [SkinIdentity: Date] = [:]

    init(session: URLSession = .shared, cache: URL = URL.cachesDirectory.appendingPathComponent("com.yggdrasil.launcher/skins")) {
        self.session = session
        self.cache = cache
    }

    func face(for identity: SkinIdentity) async -> CGImage? {
        if let task = pending[identity] { return await task.value }
        let file = cache.appendingPathComponent(identity.key + ".png")
        let previous = (try? Data(contentsOf: file)).flatMap(Self.face(from:))
        let saved = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let previous, let saved, Date().timeIntervalSince(saved) < 21_600 { return previous }
        if let retry = retryAfter[identity], retry > Date() { return previous }
        let task = Task<CGImage?, Never> {
            guard let bytes = try? await download(identity), let image = Self.face(from: bytes) else {
                retryAfter[identity] = Date().addingTimeInterval(120)
                return previous
            }
            retryAfter[identity] = nil
            try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            try? bytes.write(to: file, options: .atomic)
            return image
        }
        pending[identity] = task
        defer { pending[identity] = nil }
        return await task.value
    }

    private func fetch(_ path: String) async throws -> Data {
        guard let url = URL(string: path) else { throw URLError(.badURL) }
        let (bytes, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 6))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.host == url.host, bytes.count <= 1_048_576 else { throw URLError(.badServerResponse) }
        return bytes
    }

    private struct Profile: Decodable {
        struct Property: Decodable { let name: String; let value: String }
        let id: String
        let name: String
        let properties: [Property]?
    }

    private func download(_ identity: SkinIdentity) async throws -> Data {
        let decoder = JSONDecoder()
        let id: String
        switch identity {
        case .profile(let uuid): id = uuid
        case .username(let name):
            let data = try await fetch("https://api.mojang.com/users/profiles/minecraft/\(name)")
            let account = try decoder.decode(Profile.self, from: data)
            guard account.name.lowercased() == name, account.id.count == 32,
                  account.id.allSatisfy(\.isHexDigit) else { throw URLError(.cannotParseResponse) }
            id = account.id.lowercased()
        }
        let profile = try await fetch("https://sessionserver.mojang.com/session/minecraft/profile/\(id)")
        let account = try decoder.decode(Profile.self, from: profile)
        guard account.id.lowercased() == id,
              let property = account.properties?.first(where: { $0.name == "textures" }),
              let data = Data(base64Encoded: property.value),
              let record = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let textures = record["textures"] as? [String: Any], let skin = textures["SKIN"] as? [String: Any],
              let link = skin["url"] as? String, let url = URL(string: link), url.host == "textures.minecraft.net",
              url.path.hasPrefix("/texture/"), (32...64).contains(url.lastPathComponent.count),
              url.lastPathComponent.allSatisfy(\.isHexDigit) else { throw URLError(.cannotParseResponse) }
        return try await fetch("https://textures.minecraft.net/texture/\(url.lastPathComponent)")
    }

    // Both legacy 64×32 skins and current skins place the face and its outer
    // layer at the same coordinates. Some legacy editors fill unused layers.
    static func face(from bytes: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.png",
              let skin = CGImageSourceCreateImageAtIndex(source, 0, nil),
              skin.width == 64, skin.height == 32 || skin.height == 64,
              let face = skin.cropping(to: CGRect(x: 8, y: 8, width: 8, height: 8)),
              let hat = skin.cropping(to: CGRect(x: 40, y: 8, width: 8, height: 8)),
              let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let area = CGRect(x: 0, y: 0, width: 8, height: 8)
        context.draw(hat, in: area)
        let opaqueHat = stride(from: 3, to: 256, by: 4).allSatisfy { pixels[$0] == 255 }
        context.clear(area)
        context.draw(face, in: area)
        guard stride(from: 3, to: 256, by: 4).contains(where: { pixels[$0] > 0 }) else { return nil }
        if skin.height == 64 || !opaqueHat { context.draw(hat, in: area) }
        return context.makeImage()
    }
}
