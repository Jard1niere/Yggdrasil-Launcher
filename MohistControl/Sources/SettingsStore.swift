import Foundation
import Combine
import SwiftUI

struct SettingField: Identifiable {
    enum Kind {
        case text
        case password
        case bool
        case integer(min: Int, max: Int)
        case choice([String])
    }
    let key: String
    let label: String
    let group: String
    let help: String
    let defaultValue: String
    let kind: Kind
    var id: String { key }
}

@MainActor
final class SettingsStore: ObservableObject {
    @Published var values: [String: String] = [:]
    @Published var original: [String: String] = [:]
    @Published var dirty = false
    @Published var banner: String? = nil
    @Published var bannerIsError = false
    @Published var loaded = false

    private var fileURL: URL? = nil

    static let groups = ["基础", "世界生成", "性能", "安全与访问", "权限与远程", "资源包"]

    static let fields: [SettingField] = [
        // 基础
        SettingField(key: "motd", label: "服务器标语 MOTD", group: "基础", help: "多人游戏列表里显示的服务器描述，支持 § 颜色代码", defaultValue: "A Minecraft Server", kind: .text),
        SettingField(key: "server-port", label: "服务器端口", group: "基础", help: "默认 25565，范围 1–65535", defaultValue: "25565", kind: .integer(min: 1, max: 65535)),
        SettingField(key: "max-players", label: "最大玩家数", group: "基础", help: "允许同时在线的玩家上限", defaultValue: "20", kind: .integer(min: 1, max: 1000)),
        SettingField(key: "difficulty", label: "游戏难度", group: "基础", help: "peaceful 和平 / easy 简单 / normal 普通 / hard 困难", defaultValue: "easy", kind: .choice(["peaceful", "easy", "normal", "hard"])),
        SettingField(key: "gamemode", label: "默认游戏模式", group: "基础", help: "新玩家进入时的默认模式", defaultValue: "survival", kind: .choice(["survival", "creative", "adventure", "spectator"])),
        SettingField(key: "force-gamemode", label: "强制默认游戏模式", group: "基础", help: "开启后每次进入都强制使用默认模式", defaultValue: "false", kind: .bool),
        SettingField(key: "hardcore", label: "硬核模式", group: "基础", help: "死亡后不能复活（仅新世界生效更稳妥）", defaultValue: "false", kind: .bool),
        SettingField(key: "pvp", label: "允许玩家 PvP", group: "基础", help: "玩家之间是否可以互相伤害", defaultValue: "true", kind: .bool),
        SettingField(key: "enable-status", label: "响应服务器状态查询", group: "基础", help: "关闭后服务器列表可能显示离线", defaultValue: "true", kind: .bool),
        SettingField(key: "hide-online-players", label: "隐藏在线玩家列表", group: "基础", help: "服务器列表不公开在线玩家名单", defaultValue: "false", kind: .bool),

        // 世界生成
        SettingField(key: "level-name", label: "默认世界文件夹", group: "世界生成", help: "对应世界目录名，通常为 world；可在世界管理里切换", defaultValue: "world", kind: .text),
        SettingField(key: "level-seed", label: "世界种子", group: "世界生成", help: "留空为随机；已生成的世界修改此项不会改变地形", defaultValue: "", kind: .text),
        SettingField(key: "level-type", label: "世界类型", group: "世界生成", help: "例如 minecraft\\:normal / minecraft\\:flat / minecraft\\:large_biomes / minecraft\\:amplified", defaultValue: "minecraft\\:normal", kind: .text),
        SettingField(key: "generator-settings", label: "自定义生成器设置", group: "世界生成", help: "JSON 字符串，例如 {\"layers\":[]}", defaultValue: "{}", kind: .text),
        SettingField(key: "allow-nether", label: "允许下界", group: "世界生成", help: "是否允许玩家前往下界", defaultValue: "true", kind: .bool),
        SettingField(key: "generate-structures", label: "生成结构", group: "世界生成", help: "是否生成村庄、遗迹等结构", defaultValue: "true", kind: .bool),
        SettingField(key: "spawn-monsters", label: "生成怪物", group: "世界生成", help: "关闭后不会自然生成敌对生物", defaultValue: "true", kind: .bool),
        SettingField(key: "spawn-animals", label: "生成动物", group: "世界生成", help: "关闭后不会自然生成动物", defaultValue: "true", kind: .bool),
        SettingField(key: "spawn-npcs", label: "生成村民 NPC", group: "世界生成", help: "关闭后不会生成村民", defaultValue: "true", kind: .bool),
        SettingField(key: "spawn-protection", label: "出生点保护", group: "世界生成", help: "出生点周围禁止非 OP 修改的半径（格），0 关闭", defaultValue: "16", kind: .integer(min: 0, max: 1000)),
        SettingField(key: "max-world-size", label: "最大世界边界", group: "世界生成", help: "世界边界半径上限（格）", defaultValue: "29999984", kind: .integer(min: 1, max: 29999984)),
        SettingField(key: "initial-enabled-packs", label: "初始启用数据包", group: "世界生成", help: "逗号分隔，例如 vanilla", defaultValue: "vanilla", kind: .text),
        SettingField(key: "initial-disabled-packs", label: "初始禁用数据包", group: "世界生成", help: "逗号分隔", defaultValue: "", kind: .text),

        // 性能
        SettingField(key: "view-distance", label: "视野距离", group: "性能", help: "玩家能看到的区块半径，3–32；越高越吃性能", defaultValue: "10", kind: .integer(min: 3, max: 32)),
        SettingField(key: "simulation-distance", label: "模拟距离", group: "性能", help: "实体/红石/农作物的模拟半径，3–32", defaultValue: "10", kind: .integer(min: 3, max: 32)),
        SettingField(key: "entity-broadcast-range-percentage", label: "实体广播范围 (%)", group: "性能", help: "实体同步给客户端距离的百分比", defaultValue: "100", kind: .integer(min: 10, max: 1000)),
        SettingField(key: "network-compression-threshold", label: "网络压缩阈值 (字节)", group: "性能", help: "小于此值的包不压缩；-1 关闭压缩", defaultValue: "256", kind: .integer(min: -1, max: 65535)),
        SettingField(key: "max-tick-time", label: "最大 Tick 时间 (ms)", group: "性能", help: "-1 禁用看门狗；默认 60000", defaultValue: "60000", kind: .integer(min: -1, max: 600000)),
        SettingField(key: "max-chained-neighbor-updates", label: "最大连锁方块更新", group: "性能", help: "防止红石/方块更新链导致卡死的上限", defaultValue: "1000000", kind: .integer(min: 0, max: 10000000)),
        SettingField(key: "sync-chunk-writes", label: "同步写入区块", group: "性能", help: "开启更安全，关闭可能提升磁盘性能", defaultValue: "true", kind: .bool),
        SettingField(key: "use-native-transport", label: "使用原生网络传输", group: "性能", help: "Linux 上使用 epoll 优化；macOS 保持默认即可", defaultValue: "true", kind: .bool),
        SettingField(key: "rate-limit", label: "数据包速率限制", group: "性能", help: "每秒数据包上限，0 为不限制", defaultValue: "0", kind: .integer(min: 0, max: 10000)),
        SettingField(key: "enable-jmx-monitoring", label: "启用 JMX 监控", group: "性能", help: "开启 JMX 指标暴露（调试用）", defaultValue: "false", kind: .bool),

        // 安全与访问
        SettingField(key: "online-mode", label: "正版验证 online-mode", group: "安全与访问", help: "开启后只允许正版账号进入；离线客户端请关闭", defaultValue: "true", kind: .bool),
        SettingField(key: "prevent-proxy-connections", label: "阻止代理连接", group: "安全与访问", help: "防止玩家通过代理绕过 IP 检查", defaultValue: "false", kind: .bool),
        SettingField(key: "enforce-secure-profile", label: "强制安全聊天签名", group: "安全与访问", help: "要求玩家使用带签名聊天；离线环境可关闭", defaultValue: "true", kind: .bool),
        SettingField(key: "white-list", label: "启用白名单", group: "安全与访问", help: "只有 whitelist.json 里的玩家能加入", defaultValue: "false", kind: .bool),
        SettingField(key: "enforce-whitelist", label: "白名单强制踢出", group: "安全与访问", help: "开启后移除白名单玩家会立即被踢出", defaultValue: "false", kind: .bool),
        SettingField(key: "allow-flight", label: "允许飞行", group: "安全与访问", help: "关闭时使用飞行作弊的玩家可能被踢出", defaultValue: "false", kind: .bool),
        SettingField(key: "enable-command-block", label: "启用命令方块", group: "安全与访问", help: "是否允许命令方块执行指令", defaultValue: "false", kind: .bool),
        SettingField(key: "player-idle-timeout", label: "挂机踢出时间 (分钟)", group: "安全与访问", help: "0 为不踢出", defaultValue: "0", kind: .integer(min: 0, max: 1440)),
        SettingField(key: "debug", label: "调试模式", group: "安全与访问", help: "输出更多调试日志", defaultValue: "false", kind: .bool),
        SettingField(key: "text-filtering-config", label: "文本过滤配置", group: "安全与访问", help: "文本过滤服务配置 JSON，留空关闭", defaultValue: "", kind: .text),

        // 权限与远程
        SettingField(key: "op-permission-level", label: "OP 权限等级", group: "权限与远程", help: "1–4，默认 4 拥有全部权限", defaultValue: "4", kind: .choice(["1", "2", "3", "4"])),
        SettingField(key: "function-permission-level", label: "函数权限等级", group: "权限与远程", help: "1–4，默认 2", defaultValue: "2", kind: .choice(["1", "2", "3", "4"])),
        SettingField(key: "broadcast-console-to-ops", label: "控制台指令广播给 OP", group: "权限与远程", help: "OP 是否看到控制台执行的指令", defaultValue: "true", kind: .bool),
        SettingField(key: "broadcast-rcon-to-ops", label: "RCON 指令广播给 OP", group: "权限与远程", help: "OP 是否看到 RCON 执行的指令", defaultValue: "true", kind: .bool),
        SettingField(key: "enable-rcon", label: "启用 RCON 远程控制", group: "权限与远程", help: "强烈建议设置强密码并在局域网使用", defaultValue: "false", kind: .bool),
        SettingField(key: "rcon.port", label: "RCON 端口", group: "权限与远程", help: "默认 25575", defaultValue: "25575", kind: .integer(min: 1, max: 65535)),
        SettingField(key: "rcon.password", label: "RCON 密码", group: "权限与远程", help: "启用 RCON 时必须设置密码", defaultValue: "", kind: .password),
        SettingField(key: "enable-query", label: "启用 Query 查询", group: "权限与远程", help: "允许第三方服务查询服务器状态", defaultValue: "false", kind: .bool),
        SettingField(key: "query.port", label: "Query 端口", group: "权限与远程", help: "默认与服务器端口相同 25565", defaultValue: "25565", kind: .integer(min: 1, max: 65535)),
        SettingField(key: "server-ip", label: "绑定 IP", group: "权限与远程", help: "留空监听所有网卡（推荐）", defaultValue: "", kind: .text),

        // 资源包
        SettingField(key: "require-resource-pack", label: "强制资源包", group: "资源包", help: "拒绝资源包的玩家无法进入", defaultValue: "false", kind: .bool),
        SettingField(key: "resource-pack", label: "资源包 URL", group: "资源包", help: "直接下载链接（https）", defaultValue: "", kind: .text),
        SettingField(key: "resource-pack-sha1", label: "资源包 SHA1", group: "资源包", help: "资源包文件的 SHA1 校验值", defaultValue: "", kind: .text),
        SettingField(key: "resource-pack-prompt", label: "资源包提示文案", group: "资源包", help: "玩家下载资源包时看到的提示", defaultValue: "", kind: .text),
    ]

    static func fields(in group: String) -> [SettingField] {
        fields.filter { $0.group == group }
    }

    func load(controller: ServerController) {
        let url = controller.serverDir.appendingPathComponent("server.properties")
        fileURL = url
        let props = ServerProperties.read(url: url)
        var merged: [String: String] = [:]
        for field in Self.fields {
            merged[field.key] = props[field.key] ?? field.defaultValue
        }
        values = merged
        original = merged
        dirty = false
        loaded = true
    }

    func stringBinding(_ field: SettingField) -> Binding<String> {
        Binding(
            get: { [weak self] in self?.values[field.key] ?? field.defaultValue },
            set: { [weak self] newValue in
                guard let self else { return }
                self.values[field.key] = newValue
                self.dirty = self.values != self.original
            }
        )
    }

    func boolBinding(_ field: SettingField) -> Binding<Bool> {
        Binding(
            get: { [weak self] in
                let v = self?.values[field.key] ?? field.defaultValue
                return v.lowercased() == "true"
            },
            set: { [weak self] newValue in
                guard let self else { return }
                self.values[field.key] = newValue ? "true" : "false"
                self.dirty = self.values != self.original
            }
        )
    }

    func revert() {
        values = original
        dirty = false
        banner = nil
    }

    func save(controller: ServerController) {
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再保存服务端设置", error: true)
            return
        }
        controller.refreshConfig()
        if let conflict = controller.worldConflict {
            setBanner(conflict, error: true)
            return
        }
        guard let url = fileURL else {
            setBanner("还没有加载配置文件", error: true)
            return
        }
        var normalized = values
        for field in Self.fields {
            let raw = values[field.key] ?? field.defaultValue
            switch field.kind {
            case .bool:
                let lower = raw.lowercased()
                guard lower == "true" || lower == "false" else {
                    setBanner("\(field.label) 只能是 true 或 false", error: true)
                    return
                }
                normalized[field.key] = lower
            case .integer(let minV, let maxV):
                guard let n = Int(raw), n >= minV, n <= maxV else {
                    setBanner("\(field.label) 必须是 \(minV)–\(maxV) 的整数", error: true)
                    return
                }
                normalized[field.key] = String(n)
            case .choice(let options):
                guard options.contains(raw) else {
                    setBanner("\(field.label) 必须是 \(options.joined(separator: " / ")) 之一", error: true)
                    return
                }
            case .text, .password:
                break
            }
        }
        do {
            try ServerProperties.update(url: url, updates: normalized)
            values = normalized
            original = normalized
            dirty = false
            controller.refreshConfig()
            setBanner("已保存到 server.properties，重启服务器后生效", error: false)
        } catch {
            setBanner("保存失败：\(error.localizedDescription)", error: true)
        }
    }

    func reload(controller: ServerController) {
        load(controller: controller)
        setBanner("已重新读取 server.properties", error: false)
    }

    func openServerProperties(controller: ServerController) {
        controller.openServerProperties()
    }

    private func setBanner(_ text: String, error: Bool) {
        banner = text
        bannerIsError = error
    }
}
