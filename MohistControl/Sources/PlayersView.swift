import SwiftUI
import AppKit

enum PlayerActionMode {
    case kick
    case ban
}

@MainActor
final class PlayersUI: ObservableObject {
    @Published var isPresented = false
    @Published var mode: PlayerActionMode = .kick
    @Published var targetName = ""
    @Published var reason = ""
    @Published var durationIndex = 1
    @Published var customValue = "1"
    @Published var customUnit = 1
    @Published var localError: String? = nil

    let durations: [(title: String, seconds: TimeInterval?)] = [
        ("10 分钟", 600),
        ("1 小时", 3600),
        ("6 小时", 21600),
        ("1 天", 86400),
        ("7 天", 604800),
        ("30 天", 2592000),
        ("永久", nil),
        ("自定义…", -1)
    ]

    func openKick(_ player: String) {
        mode = .kick
        targetName = player
        reason = ""
        localError = nil
        isPresented = true
    }

    func openBan(_ player: String) {
        mode = .ban
        targetName = player
        reason = ""
        durationIndex = 1
        customValue = "1"
        customUnit = 1
        localError = nil
        isPresented = true
    }

    func resolveDuration() -> TimeInterval? {
        if durationIndex < durations.count - 1 {
            return durations[durationIndex].seconds
        }
        // custom
        let raw = customValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let v = Double(raw), v > 0 else { return nil }
        let mult: TimeInterval = customUnit == 0 ? 60 : (customUnit == 1 ? 3600 : 86400)
        return v * mult
    }

    func expiryPreview() -> String {
        if mode == .kick { return "" }
        if durationIndex == 6 { return "永久封禁，直到手动解封" }
        guard let d = resolveDuration() else { return "请输入大于 0 的时长" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return "将于 \(f.string(from: Date().addingTimeInterval(d))) 自动解封"
    }
}

private struct PlayerAvatar: View {
    let name: String
    let uuid: String?
    let online: Bool
    let allowName: Bool
    @ViewState private var face: CGImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let identity = SkinIdentity(name: name, uuid: uuid, allowName: allowName)
        ZStack {
            if let face {
                Image(decorative: face, scale: 1).resizable().interpolation(.none)
                    .help(ifMatchedByName(identity) ? "Mojang 同名皮肤 · \(name)" : "Minecraft 皮肤 · \(name)")
            } else {
                PlayerMark(name: name, online: online)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: face != nil)
        .task(id: identity) {
            face = nil
            guard let identity else { return }
            while !Task.isCancelled {
                let result = await PlayerSkin.shared.face(for: identity)
                guard !Task.isCancelled else { return }
                face = result
                try? await Task.sleep(for: .seconds(result == nil ? 125 : 21_600))
            }
        }
    }

    private func ifMatchedByName(_ identity: SkinIdentity?) -> Bool {
        if case .username = identity { return true }
        return false
    }
}

struct PlayersView: View {
    @ObservedObject var controller: ServerController
    @ObservedObject var playerManager: PlayerManager
    @StateObject private var ui = PlayersUI()
    @ViewState private var section = 0
    @ViewState private var refreshID = 0
    @ViewState private var versions: [VersionPlaytime] = []
    @ViewState private var selectedVersion = ""

    private var onlineCount: Int { playerManager.players.filter { $0.online }.count }
    private var opCount: Int { playerManager.players.filter { $0.op }.count }
    private var bannedCount: Int { playerManager.players.filter { $0.banned }.count }
    private var whiteCount: Int { playerManager.players.filter { $0.whitelisted }.count }

    var body: some View {
        VStack(spacing: 0) {
            SectionHeading("Players", detail: section == 0
                           ? "\(controller.currentInstanceName)   /   \(controller.state.title)"
                           : "全部实例   /   按游戏版本统计")
            toolbar.padding(.horizontal, 26).padding(.bottom, 16)
            Group {
                if section == 0 {
                    roster.task(id: refreshID) { await refreshRoster() }
                } else if let version = versions.first(where: { $0.id == selectedVersion }) {
                    totals(version).id(version.id)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .pageTransition(on: section)
            .padding(.horizontal, 26)
        }
        .background(AppTheme.bg)
        .onChange(of: controller.serverDir) { _, _ in
            ui.isPresented = false
            selectedVersion = ""
            refreshID += 1
        }
        .sheet(isPresented: $ui.isPresented) {
            PlayerActionSheet(controller: controller, playerManager: playerManager, ui: ui)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            SectionSwitch(items: ["玩家列表", "累计时长"], selection: $section)
            Spacer()
            if section == 0 {
                Text("每 2 秒自动刷新").font(AppTheme.label(11)).foregroundStyle(AppTheme.dim)
            } else {
                Text("服务器版本").font(AppTheme.label(12)).foregroundStyle(AppTheme.dim)
                ValuePicker("服务器版本", selection: $selectedVersion, options: versions.map {
                    ValueOption($0.id, $0.id, $0.instances.joined(separator: " · "))
                }, fallback: "读取中…")
                .frame(width: 156)
                .task(id: refreshID) { await refreshTotals() }
            }
            Button { refreshID += 1 } label: {
                Label("刷新", systemImage: "arrow.clockwise").font(AppTheme.label(12))
            }.buttonStyle(SoftButtonStyle())
        }
    }

    private func refreshRoster() async {
        playerManager.configure(controller: controller)
        while !Task.isCancelled {
            await playerManager.refreshSessions(controller: controller)
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            playerManager.refresh(controller: controller)
        }
    }

    private func refreshTotals() async {
        while !Task.isCancelled {
            let current = ServerInstance(id: controller.serverDir.path, name: controller.currentInstanceName,
                                         path: controller.serverDir, coreTitle: controller.activeProviderTitle,
                                         mcVersion: controller.activeCore?.mcVersion)
            let instances = [current] + controller.instances.filter { $0.id != current.id }
            do {
                let result = try await VersionPlaytime.read(instances: instances)
                try Task.checkCancellation()
                versions = result
                if !result.contains(where: { $0.id == selectedVersion }) {
                    selectedVersion = result.first { $0.id == current.mcVersion }?.id
                        ?? result.first { $0.instances.contains(current.name) }?.id ?? result.first?.id ?? ""
                }
                try await Task.sleep(for: .seconds(30))
            } catch { return }
        }
    }

    // MARK: - Summary

    private var summaryCard: some View {
        HStack(spacing: 15) {
            metric("在线玩家", onlineCount)
            metric("历史玩家", playerManager.players.count)
            metric("管理员", opCount)
            metric("已封禁", bannedCount)
            metric("白名单", whiteCount)
        }
        .padding(.vertical, 4)
    }

    private func metric(_ title: String, _ count: Int) -> some View {
        metric(title, String(count))
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(AppTheme.label(12)).foregroundStyle(AppTheme.dim)
            Text(value).font(AppTheme.figures(40)).foregroundStyle(AppTheme.text).lineLimit(1).minimumScaleFactor(0.72)
        }
        .padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Hairline() }
    }

    // MARK: - Roster

    private var roster: some View {
        VStack(spacing: 0) {
            summaryCard.padding(.bottom, 17)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let banner = playerManager.banner {
                        bannerView(text: banner, error: playerManager.bannerIsError)
                    }
                    rosterCard
                    noteCard
                }
                .padding(.bottom, 22)
            }
        }
    }

    private var rosterCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if playerManager.players.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.plus")
                        .font(.system(size: 28))
                        .foregroundColor(AppTheme.dim.opacity(0.6))
                    Text("还没有玩家记录")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(AppTheme.dim)
                    Text("让朋友进一次服务器，这里就会出现玩家列表")
                        .font(.system(size: 11))
                        .foregroundColor(AppTheme.dim.opacity(0.7))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 34)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(playerManager.players.enumerated()), id: \.element.id) { idx, player in
                        playerRow(player)
                        if idx < playerManager.players.count - 1 {
                            Hairline().padding(.horizontal, 16)
                        }
                    }
                }
                .padding(.bottom, 6)
            }
        }
        .overlay(alignment: .top) { Hairline() }
    }

    private func playerRow(_ player: PlayerRecord) -> some View {
        HStack(alignment: .center, spacing: 12) {
            PlayerAvatar(name: player.name, uuid: player.uuid, online: player.online,
                         allowName: controller.onlineMode || playerManager.restoresNames)
                .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(player.name)
                        .font(.custom("PTMono-Bold", size: 14))
                        .foregroundColor(AppTheme.text)
                    badge(player.online ? "在线" : "离线", color: player.online ? AppTheme.bright : AppTheme.dim)
                    if player.op { badge("OP", color: AppTheme.silver) }
                    if player.banned { badge("已封禁", color: AppTheme.text) }
                    if player.whitelisted { badge("白名单", color: AppTheme.silver) }
                }
                if player.banned {
                    Text("\(playerManager.banExpiryText(for: player) ?? "已封禁") · 原因：\(player.banReason ?? "未说明原因")")
                        .font(.system(size: 10.5))
                        .foregroundColor(AppTheme.text.opacity(0.9))
                        .lineLimit(1)
                } else if let uuid = player.uuid {
                    Text("UUID \(uuid.prefix(8))…")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(AppTheme.dim.opacity(0.75))
                } else {
                    Text("尚未进服记录")
                        .font(.system(size: 10.5))
                        .foregroundColor(AppTheme.dim.opacity(0.75))
                }
            }

            Spacer(minLength: 8)

            if player.online, let session = playerManager.sessions[player.id] {
                SessionClock(session: session).padding(.trailing, 10)
            }

            HStack(spacing: 7) {
                if player.online {
                    Button {
                        ui.openKick(player.name)
                    } label: {
                        Label("踢出", systemImage: "figure.run")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(SoftButtonStyle(tint: AppTheme.emphasis))
                    .disabled(!controller.canSendServerCommands)
                    .help("把在线玩家踢出服务器，可填写原因")
                }
                if player.banned {
                    Button {
                        Task { await playerManager.unban(player: player.name, controller: controller) }
                    } label: {
                        Label("解封", systemImage: "lock.open.fill")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(SoftButtonStyle(tint: AppTheme.bright))
                    .disabled(playerManager.busy)
                    .help("解除该玩家的封禁")
                } else {
                    Button {
                        ui.openBan(player.name)
                    } label: {
                        Label("封禁", systemImage: "hand.raised.fill")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(SoftButtonStyle(tint: AppTheme.text))
                    .disabled(playerManager.busy)
                    .help("封禁该玩家，可选择时长并填写原因")
                }
            }
            .disabled(controller.state != .stopped && !controller.canSendServerCommands)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 12)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .bold))
            .foregroundColor(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var noteCard: some View {
        Text(controller.hasAttachedServer
             ? "当前已连接外部服务端。可在原控制台管理玩家，或点左侧重启按钮交由面板托管。"
             : "停服期间的封禁和解封会写入 banned-players.json。面板会在限时封禁到期后执行 pardon。")
            .font(AppTheme.label(11)).foregroundStyle(AppTheme.dim)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Saved playtime

    private func totals(_ version: VersionPlaytime) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 15) {
                metric("总在线时长", PlayerSession.clock(seconds: version.seconds))
                metric("有记录的玩家", version.players.count)
                metric("服务器实例", version.instances.count)
            }
            .padding(.vertical, 4).padding(.bottom, 17)
            HStack(spacing: 10) {
                Text(version.instances.joined(separator: " · ")).font(AppTheme.mono(11))
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("随世界存档更新").font(AppTheme.label(11))
            }
            .foregroundStyle(AppTheme.dim).padding(.bottom, 12)
            Hairline()
            if version.unreadable > 0 {
                Text("有 \(version.unreadable) 项统计暂时无法读取，稍后可刷新重试")
                    .font(AppTheme.label(12)).foregroundStyle(AppTheme.silver).padding(.top, 14)
            }
            if let first = version.players.first {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(version.players.enumerated()), id: \.element.id) { index, player in
                            timeRow(player, rank: index + 1, longest: first.ticks)
                            Hairline()
                        }
                    }
                    .padding(.bottom, 22)
                }
            } else {
                VStack(spacing: 8) {
                    Text("这个版本还没有在线时长记录").font(AppTheme.label(14, bold: true))
                    Text("玩家进服并保存进度后，时长会显示在这里").font(AppTheme.label(12)).foregroundStyle(AppTheme.dim)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(AppTheme.text)
    }

    private func timeRow(_ player: PlayerTimeTotal, rank: Int, longest: Int64) -> some View {
        HStack(spacing: 14) {
            Text(String(rank)).font(AppTheme.mono(12)).foregroundStyle(AppTheme.dim)
                .frame(minWidth: 24, alignment: .trailing)
            PlayerAvatar(name: player.displayName, uuid: player.id.uuidString, online: true, allowName: player.allowName)
                .frame(width: 32, height: 32)
            Text(player.displayName).font(.custom("PTMono-Bold", size: 14)).lineLimit(1)
                .frame(width: 160, alignment: .leading).help(player.id.uuidString.lowercased())
            GeometryReader { proxy in
                Rectangle().fill(AppTheme.panelLight)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(AppTheme.silver)
                            .frame(width: proxy.size.width * CGFloat(player.ticks) / CGFloat(longest))
                    }
            }
            .frame(height: 3).accessibilityHidden(true)
            Text(PlayerSession.clock(seconds: player.seconds)).font(AppTheme.mono(15))
                .frame(minWidth: 105, alignment: .trailing)
        }
        .padding(.horizontal, 6).padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Common

    private func bannerView(text: String, error: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: error ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .foregroundColor(error ? AppTheme.text : AppTheme.bright)
        .padding(12)
        .background((error ? AppTheme.text : AppTheme.bright).opacity(0.1),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

}

private struct SessionClock: View {
    let session: PlayerSession

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
            let seconds = max(0, Int(tick.date.timeIntervalSince(session.since)))
            VStack(alignment: .trailing, spacing: 3) {
                Text(session.observedOnly ? "本次在线至少" : "本次在线")
                    .font(AppTheme.label(10.5)).foregroundStyle(AppTheme.dim)
                Text(PlayerSession.clock(seconds: seconds)).font(AppTheme.mono(13)).foregroundStyle(AppTheme.text)
            }
        }
        .fixedSize().accessibilityElement(children: .combine)
        .help(session.observedOnly ? "未找到进服日志，从首次确认在线时开始计时" : "进服时间  " + session.since.formatted())
    }
}

// MARK: - Action sheet

struct PlayerActionSheet: View {
    @ObservedObject var controller: ServerController
    @ObservedObject var playerManager: PlayerManager
    @ObservedObject var ui: PlayersUI

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                let player = playerManager.players.first { $0.name == ui.targetName }
                PlayerAvatar(name: ui.targetName, uuid: player?.uuid, online: player?.online == true,
                             allowName: controller.onlineMode || playerManager.restoresNames).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ui.mode == .kick ? "踢出玩家" : "封禁玩家")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(AppTheme.text)
                    Text(ui.targetName)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundColor(AppTheme.bright)
                }
                Spacer()
            }

            if ui.mode == .ban {
                groupCard("选择封禁时间", icon: "clock.fill") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), alignment: .leading, spacing: 8) {
                        ForEach(0..<ui.durations.count, id: \.self) { idx in
                            Button {
                                ui.durationIndex = idx
                                ui.localError = nil
                            } label: {
                                Text(ui.durations[idx].title)
                            }
                            .buttonStyle(ChoiceStyle(selected: ui.durationIndex == idx))
                            .accessibilityAddTraits(ui.durationIndex == idx ? .isSelected : [])
                        }
                    }
                    if ui.durationIndex == ui.durations.count - 1 {
                        HStack(spacing: 8) {
                            TextField("数值", text: $ui.customValue)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12, design: .monospaced))
                                .valueField()
                                .frame(width: 110)
                            ValuePicker("封禁时长单位", selection: $ui.customUnit, options: [
                                ValueOption(0, "分钟"), ValueOption(1, "小时"), ValueOption(2, "天")
                            ])
                            .frame(width: 104)
                            Spacer()
                        }
                    }
                    HStack(spacing: 7) {
                        Image(systemName: "calendar.badge.clock")
                            .font(.system(size: 10.5))
                            .foregroundColor(AppTheme.bright)
                        Text(ui.expiryPreview())
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(AppTheme.bright)
                    }
                }
            }

            groupCard(ui.mode == .kick ? "踢出原因" : "封禁原因", icon: "text.bubble.fill") {
                ModerationReasonField(reason: $ui.reason)
            }

            if controller.hasAttachedServer {
                Text("已安全接管外部服务端，玩家管理为只读。封禁与服务器指令需由原服务端控制台操作。")
                    .font(.system(size: 10.5))
                    .foregroundColor(AppTheme.emphasis)
                    .fixedSize(horizontal: false, vertical: true)
            } else if controller.state == .stopped && ui.mode == .ban {
                Text("服务器当前未运行：确认后会直接写入 banned-players.json，下次启动生效；限时封禁到期由面板自动解封。")
                    .font(.system(size: 10.5))
                    .foregroundColor(AppTheme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let err = ui.localError {
                Text(err)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(AppTheme.text)
            }

            HStack(spacing: 10) {
                Spacer()
                Button("取消") { ui.isPresented = false }
                    .buttonStyle(SoftButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .disabled(playerManager.busy)
                Button {
                    submit()
                } label: {
                    HStack(spacing: 6) {
                        if playerManager.busy {
                            ProgressView().controlSize(.small).tint(.white)
                        }
                        Text(ui.mode == .kick ? "确认踢出" : "确认封禁")
                            .font(.system(size: 12, weight: .bold))
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(playerManager.busy || (controller.state != .stopped && !controller.canSendServerCommands))
            }
        }
        .padding(22)
        .frame(width: 560)
        .background(AppTheme.bg)
        .optionMenus()
        .preferredColorScheme(.dark)
    }

    private func submit() {
        ui.localError = nil
        if ui.mode == .kick {
            let ok = playerManager.kick(player: ui.targetName, reason: ui.reason, controller: controller)
            if ok { ui.isPresented = false }
            return
        }
        let isPermanent = ui.durationIndex == 6
        var duration: TimeInterval? = nil
        if !isPermanent {
            guard let d = ui.resolveDuration() else {
                ui.localError = "自定义时长必须是大于 0 的数字"
                return
            }
            duration = d
        }
        Task {
            let ok = await playerManager.ban(
                player: ui.targetName,
                durationSeconds: duration,
                reason: ui.reason,
                controller: controller
            )
            if ok { ui.isPresented = false }
        }
    }

    private func groupCard<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundColor(AppTheme.bright).font(.system(size: 11.5))
                Text(title).font(.system(size: 12, weight: .bold)).foregroundColor(AppTheme.text)
            }
            content()
        }
        .sectionSpacing()
    }
}
