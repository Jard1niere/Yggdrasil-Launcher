import SwiftUI
import AppKit

private enum AppTab: Int, Hashable, CaseIterable {
    case console, players, sources, mods, world, frp

    var title: String {
        switch self {
        case .console: "控制台"
        case .players: "玩家管理"
        case .sources: "服务端源"
        case .mods: "模组管理"
        case .world: "世界与设置"
        case .frp: "穿透设置"
        }
    }

    var piece: Relic {
        switch self {
        case .console: .yggdrasil
        case .players: .ravens
        case .sources: .hammer
        case .mods: .knot
        case .world: .serpent
        case .frp: .bridge
        }
    }
}

final class VersionsUI: ObservableObject {
    @Published var pendingDelete: URL? = nil
}

struct ContentView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var controller: ServerController
    @ObservedObject var versionManager: VersionManager
    @StateObject private var modManager = ModManager()
    @StateObject private var sourceManager = SourceManager()
    @StateObject private var worldManager = WorldManager()
    @StateObject private var settingsStore = SettingsStore()
    @StateObject private var playerManager = PlayerManager()
    @ObservedObject private var frp = FrpManager.shared
    @ViewState private var tab = AppTab.console
    @ViewState private var command = ""
    @ViewState private var expanded = false
    @Namespace private var menuSelection

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let compact = tab != .console
            let coverWidth = compact ? min(365, width * 0.26) : min(width * 0.392, 554)
            HStack(spacing: 0) {
                ServerCover(controller: controller, frp: frp, tab: tab)
                    .frame(width: coverWidth)
                    .frame(width: expanded ? 0 : coverWidth, alignment: .trailing)
                    .clipped().allowsHitTesting(!expanded).accessibilityHidden(expanded)
                    .animation(reduceMotion ? nil : AppTheme.layout, value: expanded)
                    .animation(reduceMotion ? nil : AppTheme.layout, value: compact)
                VStack(spacing: 0) {
                    navigation
                    ZStack {
                        switch tab {
                        case .console:
                            ConsoleView(controller: controller, frp: frp, tab: $tab, command: $command, expanded: $expanded)
                        case .players:
                            PlayersView(controller: controller, playerManager: playerManager)
                        case .sources:
                            SourcesView(controller: controller, sourceManager: sourceManager)
                        case .mods:
                            ModsView(controller: controller, modManager: modManager)
                        case .world:
                            WorldSettingsView(controller: controller, worldManager: worldManager, settingsStore: settingsStore)
                        case .frp:
                            FrpSettingsView(controller: controller, frp: frp)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .pageTransition(on: tab)
                    .clipped()
                }
                .frame(width: expanded ? width : width - coverWidth)
                .animation(reduceMotion ? nil : AppTheme.layout, value: expanded)
                .animation(reduceMotion ? nil : AppTheme.layout, value: compact)
            }
        }
        .background(AppTheme.bg)
        .optionMenus()
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(.dark)
        .tint(AppTheme.silver)
        .task {
            versionManager.ensureLoaded()
            if let jar = controller.serverJarURL, let mc = controller.mcVersion(for: jar) {
                versionManager.selectedVersion = mc
            }
            playerManager.configure(controller: controller)
        }
        .onChange(of: tab) { _, _ in expanded = false }
        .onChange(of: controller.serverDir) { _, _ in
            playerManager.configure(controller: controller)
            command = ""
        }
    }

    private var navigation: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { target in
                let selected = tab == target
                Button { tab = target } label: {
                    Text(target.title)
                        .font(AppTheme.label(13, bold: selected))
                        .tracking(0.6).lineLimit(1)
                        .foregroundStyle(selected ? AppTheme.bright : AppTheme.dim)
                        .frame(maxWidth: .infinity).frame(height: 50)
                        .overlay(alignment: .bottom) {
                            if selected {
                                Rectangle().fill(AppTheme.paper).frame(height: 2)
                                    .matchedGeometryEffect(id: "tab", in: menuSelection)
                            }
                        }
                }
                .buttonStyle(QuietButtonStyle(radius: 0))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : AppTheme.selection, value: tab)
        .background(alignment: .bottom) { Hairline() }
        .padding(.horizontal, 26).padding(.top, expanded ? 30 : 17)
    }
}

private struct ServerCover: View {
    @ObservedObject var controller: ServerController
    @ObservedObject var frp: FrpManager
    let tab: AppTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var showDetails = false

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let margin = max(19, width * 0.068)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    instanceMenu
                    Spacer(minLength: 2)
                    Circle().fill(controller.state == .running ? AppTheme.ink : .clear)
                        .overlay(Circle().strokeBorder(AppTheme.ink, lineWidth: 1.2))
                        .frame(width: 8, height: 8)
                    Text(controller.state.title).font(.system(size: 12, weight: .semibold)).fixedSize()
                }
                .frame(height: 36).padding(.top, 32)
                Hairline(color: AppTheme.ink)
                Text("Yggdrasil")
                    .font(AppTheme.display(width * 0.18)).tracking(-width * 0.007)
                    .lineLimit(1).minimumScaleFactor(0.72)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8).padding(.bottom, 7)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 5) {
                    Text(controller.activeProviderTitle.uppercased()).fontWeight(.bold)
                    Spacer(minLength: 3)
                    Text("MINECRAFT  \(controller.activeMCVersion)")
                }
                .font(AppTheme.mono(11)).tracking(0.5).lineLimit(1).minimumScaleFactor(0.7)
                Exhibit(piece: tab.piece).padding(.horizontal, -margin * 0.64)
                    .padding(.vertical, 10)
                HStack {
                    Text(controller.javaLabel)
                    Spacer(minLength: 5)
                    if let pid = controller.pid { Text("PID \(String(pid))") }
                }
                .font(AppTheme.mono(10.5)).foregroundStyle(AppTheme.graphite)
                .lineLimit(1).minimumScaleFactor(0.75).padding(.bottom, 13)
                ServerControls(controller: controller)
                memory.padding(.vertical, 17)
                Hairline(color: AppTheme.ink.opacity(0.3))
                HStack(spacing: 5) {
                    Button { controller.openServerFolder() } label: {
                        HStack { Text("服务器文件夹"); Image(systemName: "arrow.up.right") }.padding(.horizontal, 6).frame(height: 32)
                    }
                    Spacer(minLength: 3)
                    Button { showDetails = true } label: {
                        HStack(spacing: 6) {
                            Text("实例信息")
                            Image(systemName: "chevron.up").font(.system(size: 10, weight: .semibold))
                        }
                        .padding(.horizontal, 6).frame(height: 32)
                    }
                    .popover(isPresented: $showDetails, arrowEdge: .top) {
                        InstanceDetails(controller: controller, frp: frp)
                    }
                }
                .font(AppTheme.label(12)).buttonStyle(QuietButtonStyle(light: true))
                .padding(.top, 9).padding(.bottom, 15)
            }
            .padding(.horizontal, margin)
            .frame(width: width, height: geometry.size.height)
            .foregroundStyle(AppTheme.ink)
        }
        .background(LinearGradient(colors: [.white, AppTheme.paper, Color(white: 0.866)], startPoint: .topLeading, endPoint: .bottomTrailing))
        .environment(\.colorScheme, .light)
    }

    private var instanceMenu: some View {
        let canSwitch = controller.state == .stopped && !controller.isRecoveringServer
        let selection = Binding(
            get: { controller.serverDir.path },
            set: { path in
                if let instance = controller.instances.first(where: { $0.path.path == path }) {
                    controller.switchInstance(instance)
                }
            }
        )
        return ValuePicker("当前实例", selection: selection,
                           options: controller.instances.map { ValueOption($0.path.path, $0.name, $0.subtitle) },
                           lock: canSwitch ? nil : "停服后可以切换实例",
                           fallback: controller.currentInstanceName, borderless: true)
        .frame(width: min(170, max(110, CGFloat(controller.currentInstanceName.count) * 7.5 + 22)), height: 26)
        .help(canSwitch ? "切换服务器实例" : "停服后可以切换实例")
    }

    private var memory: some View {
        HStack(spacing: 5) {
            Text("内存").font(.system(size: 11.5, weight: .medium)).fixedSize()
                .accessibilityLabel("内存分配")
            if controller.state != .stopped { Image(systemName: "lock").font(.system(size: 10)) }
            Spacer(minLength: 2)
            ForEach([2.0, 4.0, 6.0, 8.0], id: \.self) { size in
                let selected = controller.memoryGB == size
                Button { controller.memoryGB = size } label: {
                    Text("\(Int(size))G").font(AppTheme.mono(12))
                        .foregroundStyle(selected ? AppTheme.ink : AppTheme.graphite)
                        .frame(maxWidth: 54, minHeight: 26)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(AppTheme.ink.opacity(selected ? 1 : 0.16)).frame(height: selected ? 2 : 1)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(QuietButtonStyle(light: true)).disabled(controller.state != .stopped)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : AppTheme.press, value: controller.memoryGB)
        .help(controller.state == .stopped ? "下次启动时生效" : "停止服务器后可调整内存")
    }
}

private struct ServerControls: View {
    @ObservedObject var controller: ServerController
    var compact = false

    var body: some View {
        let stopped = controller.state == .stopped
        let stopping = controller.state == .stopping
        let starting = controller.state == .starting
        let height: CGFloat = compact ? 33 : 52
        let accent = compact ? AppTheme.paper : AppTheme.ink
        HStack(spacing: 8) {
            Button {
                if stopped { controller.start() } else { controller.stop() }
            } label: {
                HStack(spacing: 8) {
                    if starting || stopping { ProgressView().controlSize(.mini) }
                    else { Image(systemName: stopped ? "play.fill" : "stop.fill").font(.system(size: 11)) }
                    Text(stopped ? "启动服务器" : (stopping ? "正在停止" : "停止服务器"))
                        .font(AppTheme.label(compact ? 12 : 14, bold: true)).tracking(0.6)
                }
                .foregroundStyle(compact ? AppTheme.ink : AppTheme.bright)
                .frame(maxWidth: compact ? 118 : .infinity, minHeight: height)
                .background(accent)
            }
            .buttonStyle(QuietButtonStyle(light: compact, radius: 0))
            .disabled(stopping || controller.isRecoveringServer || (starting && controller.pid == nil))
            if controller.isServerHostManaged && (starting || stopping) {
                Button { controller.forceStop() } label: {
                    Image(systemName: "bolt.slash").frame(width: height, height: height)
                        .overlay(Rectangle().strokeBorder(accent, lineWidth: 1))
                }
                .buttonStyle(QuietButtonStyle(light: !compact, radius: 0))
                .help("强制结束服务器").accessibilityLabel("强制结束服务器")
            } else {
                Button { controller.restart() } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: compact ? 14 : 19, weight: .medium))
                        .foregroundStyle(accent).frame(width: height, height: height)
                        .overlay(Rectangle().strokeBorder(accent, lineWidth: 1))
                }
                .buttonStyle(QuietButtonStyle(light: !compact, radius: 0))
                .disabled(starting || stopping || controller.isRecoveringServer)
                .help(controller.hasAttachedServer ? "安全重启并托管" : "安全重启服务器").accessibilityLabel("重启服务器")
            }
        }
    }
}

private struct InstanceDetails: View {
    @ObservedObject var controller: ServerController
    @ObservedObject var frp: FrpManager

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(controller.currentInstanceName).font(AppTheme.display(22)).tracking(-0.7)
            HStack {
                Text(controller.eulaAccepted ? "EULA 已同意" : "EULA 未同意")
                Spacer()
                Text("Yggdrasil  " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""))
            }.font(AppTheme.mono()).foregroundStyle(AppTheme.dim)
            Divider()
            AddressRow(label: "局域网", address: controller.serverAddress)
            AddressRow(label: "本机", address: controller.localAddress)
            if frp.state == .running, let address = frp.publicAddress {
                AddressRow(label: "公网", address: address)
            } else { LabeledContent("公网穿透", value: frp.state.title) }
            Divider()
            LabeledContent("Java", value: controller.javaLabel)
            LabeledContent("核心", value: controller.serverJarName.isEmpty ? "未安装" : controller.serverJarName)
            HStack {
                Button("编辑 server.properties") { controller.openServerProperties() }
                Button("打开 latest.log") { controller.openLatestLog() }
            }.buttonStyle(SoftButtonStyle())
        }
        .textSelection(.enabled).font(.system(size: 12)).foregroundStyle(AppTheme.text)
        .padding(22).frame(width: 395).background(AppTheme.bg).preferredColorScheme(.dark)
    }
}

private struct AddressRow: View {
    let label: String
    let address: String
    @ViewState private var copied = false

    var body: some View {
        HStack {
            Text(label).foregroundStyle(AppTheme.dim)
            Spacer()
            Text(address).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            Button {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(address, forType: .string)
            } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 28, height: 28) }
            .buttonStyle(QuietButtonStyle()).help("复制\(label)地址")
            .task(id: copied) {
                if copied {
                    try? await Task.sleep(for: .seconds(1.4))
                    copied = false
                }
            }
        }
    }
}

private struct ConsoleView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var controller: ServerController
    @ObservedObject var frp: FrpManager
    @Binding var tab: AppTab
    @Binding var command: String
    @Binding var expanded: Bool
    @FocusState private var editing: Bool
    @ViewState private var follow = true
    @ViewState private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            if !expanded {
                readings.transition(.opacity)
            }
            if let note = controller.worldConflict ?? controller.lastError {
                Label(note, systemImage: "exclamationmark.triangle")
                    .font(AppTheme.label(12))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 9).textSelection(.enabled)
            }
            toolbar
            Hairline()
            logStream
            commandBar
        }
        .foregroundStyle(AppTheme.text)
        .padding(.horizontal, 26).padding(.bottom, 22)
    }

    private var readings: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let left = proxy.size.width * 0.637
                HStack(spacing: 0) {
                    Uptime(start: controller.startedAt, external: controller.hasAttachedServer)
                        .frame(width: left).padding(.trailing, 23)
                    Button { tab = .players } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            caption("在线玩家", action: "arrow.up.right")
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(String(controller.players.count)).font(AppTheme.figures(85)).tracking(-2.2)
                                    .contentTransition(reduceMotion ? .identity : .numericText())
                                    .animation(reduceMotion ? nil : AppTheme.selection, value: controller.players.count)
                                Text("/ \(controller.maxPlayers)")
                                    .font(AppTheme.figures(31)).foregroundStyle(AppTheme.dim)
                            }
                            .lineLimit(1).minimumScaleFactor(0.6).frame(height: 88)
                            Ruler(value: controller.players.count, total: controller.maxPlayers)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .padding(.horizontal, 9)
                    }
                    .buttonStyle(QuietButtonStyle()).help("查看玩家")
                }
            }
            .frame(height: 132).padding(.top, 22).padding(.bottom, 18)
            Hairline()
            HStack(spacing: 20) {
                Button {
                    controller.copyAddress()
                    copied = true
                } label: {
                    address(copied ? "地址已复制" : "局域网地址", value: controller.serverAddress, action: copied ? "checkmark" : "doc.on.doc")
                }
                .help("复制局域网地址")
                .task(id: copied) {
                    if copied {
                        try? await Task.sleep(for: .seconds(1.4))
                        copied = false
                    }
                }
                Rectangle().fill(AppTheme.line).frame(width: 1, height: 39)
                Button { tab = .frp } label: {
                    address("公网穿透", value: frp.state == .running ? (frp.publicAddress ?? "已连接") : frp.state.title,
                            action: "arrow.up.right")
                }.help("穿透设置")
            }
            .buttonStyle(QuietButtonStyle()).padding(.vertical, 8)
            Hairline()
        }
    }

    private func caption(_ label: String, action: String) -> some View {
        HStack {
            Text(label).tracking(1)
            Spacer()
            Image(systemName: action).font(.system(size: 12))
        }
        .font(AppTheme.label(12)).foregroundStyle(AppTheme.dim)
    }

    private func address(_ label: String, value: String, action: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            caption(label, action: action)
            Text(value).font(AppTheme.mono(15)).lineLimit(1).minimumScaleFactor(0.77).truncationMode(.middle)
        }.padding(.horizontal, 9).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Text("Console").font(AppTheme.display(25)).tracking(-1)
            if expanded {
                Text(controller.currentInstanceName + "   /   " + controller.state.title)
                    .font(AppTheme.mono(11)).foregroundStyle(AppTheme.dim)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if expanded { ServerControls(controller: controller, compact: true) }
            Button { follow.toggle() } label: {
                HStack(spacing: 7) {
                    Image(systemName: follow ? "arrow.down.to.line" : "pause.fill")
                    Text(follow ? "跟随日志" : "已暂停跟随")
                }
                .font(.system(size: 12)).padding(.horizontal, 7).frame(height: 30)
            }.buttonStyle(QuietButtonStyle()).foregroundStyle(AppTheme.silver)
            toolButton("doc.text", "打开 latest.log") { controller.openLatestLog() }
            toolButton("trash", "清空控制台日志") { controller.clearLogs() }
            toolButton(expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", expanded ? "收起控制台" : "展开控制台") {
                expanded.toggle()
            }
        }
        .frame(height: 62)
    }

    private func toolButton(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13.5)).foregroundStyle(AppTheme.silver)
                .frame(width: 34, height: 34).contentShape(Rectangle())
        }.buttonStyle(QuietButtonStyle()).help(title).accessibilityLabel(title)
    }

    private var logStream: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(controller.logs) { line in
                        ConsoleLine(line: line).id(line.id)
                    }
                }
                .padding(.trailing, 12).padding(.vertical, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .defaultScrollAnchor(.bottom)
            .onChange(of: controller.logs.last?.id) { _, last in
                if let last, follow { proxy.scrollTo(last, anchor: .bottom) }
            }
            .onChange(of: follow) { _, enabled in
                if let last = controller.logs.last?.id, enabled { proxy.scrollTo(last, anchor: .bottom) }
            }
            .onChange(of: expanded) { _, _ in
                if let last = controller.logs.last?.id, follow { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    private var commandBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "chevron.right").font(.system(size: 14, weight: .bold))
            TextField(controller.hasAttachedServer ? "外部服务器只读" : (controller.canSendServerCommands ? "输入服务器指令…" : "服务器就绪后可输入指令"), text: $command)
                .textFieldStyle(.plain).font(AppTheme.mono(13))
                .focused($editing).onSubmit(send)
                .disabled(!controller.canSendServerCommands)
            Button(action: send) {
                Image(systemName: "return").font(.system(size: 14, weight: .medium))
                    .frame(width: 46, height: 36)
            }
            .buttonStyle(QuietButtonStyle()).help("发送指令").accessibilityLabel("发送指令")
            .disabled(!controller.canSendServerCommands || command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.leading, 16).padding(.trailing, 6).frame(height: 49)
        .foregroundStyle(AppTheme.text)
        .tint(AppTheme.bright)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(alignment: .leading) {
            Capsule().fill(editing ? AppTheme.bright : AppTheme.graphite).frame(width: 2, height: editing ? 32 : 19)
        }
        .animation(reduceMotion ? nil : AppTheme.press, value: editing)
    }

    private func send() {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard controller.canSendServerCommands, !trimmed.isEmpty else { return }
        controller.sendCommand(trimmed)
        command = ""
    }
}

// Isolate the clock from the scroll view and the artwork during periodic updates.
private struct Uptime: View {
    let start: Date?
    let external: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { time in
            let elapsed = max(0, Int(time.date.timeIntervalSince(start ?? time.date)))
            VStack(alignment: .leading, spacing: 7) {
                Text(external ? "外部运行" : "运行时间").tracking(1)
                    .font(AppTheme.label(12)).foregroundStyle(AppTheme.dim)
                Text(String(format: "%02d:%02d:%02d", elapsed / 3600, elapsed % 3600 / 60, elapsed % 60))
                    .font(AppTheme.figures(85)).tracking(1)
                    .lineLimit(1).minimumScaleFactor(0.5).frame(height: 88)
                    .contentTransition(reduceMotion ? .identity : .numericText(value: Double(elapsed)))
                    .animation(reduceMotion ? nil : .timingCurve(0.23, 0.84, 0.24, 1, duration: 0.32), value: elapsed)
                Ruler(value: elapsed % 60, total: 60)
            }
        }
    }
}

private struct Ruler: View {
    let value: Int
    let total: Int

    var body: some View {
        Canvas { context, size in
            let steps = min(72, max(1, total))
            let pitch = size.width / CGFloat(steps)
            let progress = CGFloat(value) / CGFloat(max(1, total))
            for index in 0..<steps {
                let marked = CGFloat(index) / CGFloat(steps) < progress
                let h = index % 5 == 0 ? size.height : size.height * 0.54
                let tick = CGRect(x: CGFloat(index) * pitch, y: size.height - h, width: min(pitch * 0.6, 2), height: h)
                context.fill(Path(tick), with: .color(marked ? .white : Color(white: 0.3)))
            }
        }
        .frame(height: 14).accessibilityHidden(true)
    }
}

private struct ConsoleLine: View {
    let line: LogLine
    var body: some View {
        let parts = ConsoleText(line)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if !parts.time.isEmpty {
                Text(parts.time).font(AppTheme.mono(10.5)).foregroundStyle(AppTheme.dim)
                    .frame(width: 56, alignment: .leading)
                Text(parts.level).font(AppTheme.mono(10))
                    .foregroundStyle(parts.level == "INFO" ? AppTheme.dim : parts.tint)
                    .frame(width: 39, height: 16)
                    .background(parts.level == "INFO" ? Color.clear : parts.tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 4))
            }
            Text(parts.message).foregroundStyle(parts.tint)
                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        .font(AppTheme.mono(12)).textSelection(.enabled)
    }
}

// MARK: - Versions

struct VersionsView: View {
    @ObservedObject var controller: ServerController
    @ObservedObject var versionManager: VersionManager
    @StateObject private var ui = VersionsUI()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let error = versionManager.errorMessage {
                    errorBanner(error)
                }
                downloadCard
                installedCard
                noteCard
            }
            .padding(24)
        }
        .background(AppTheme.bg)
        .alert("删除这个版本？", isPresented: Binding(
            get: { ui.pendingDelete != nil },
            set: { if !$0 { ui.pendingDelete = nil } }
        )) {
            Button("删除", role: .destructive) {
                if let url = ui.pendingDelete { controller.deleteJar(url) }
                ui.pendingDelete = nil
            }
            Button("取消", role: .cancel) { ui.pendingDelete = nil }
        } message: {
            Text("会把 \(ui.pendingDelete?.lastPathComponent ?? "") 移到废纸篓。")
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("版本管理")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(AppTheme.text)
                Text("从官方 api.mohistmc.com 一键下载 Mohist 构建，或删除不再需要的版本")
                    .font(.system(size: 11.5))
                    .foregroundColor(AppTheme.dim)
            }
            Spacer()
            if controller.state != .stopped {
                Text("停止服务器后可管理版本")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(AppTheme.emphasis)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(AppTheme.emphasis.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            Button {
                Task { await versionManager.loadVersions() }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
                    .font(AppTheme.label(12))
            }
            .buttonStyle(SoftButtonStyle())
            .disabled(versionManager.loadingVersions || versionManager.downloading)
        }
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(text).font(.system(size: 11.5, weight: .medium)).lineLimit(3)
            Spacer()
        }
        .foregroundColor(AppTheme.text)
        .padding(12)
        .background(AppTheme.text.opacity(0.1), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var selectedJavaMajor: Int {
        controller.requiredJavaMajor(forMC: versionManager.selectedVersion)
    }

    private var selectedJavaOK: Bool {
        controller.javaAvailable(forMC: versionManager.selectedVersion)
    }

    private var downloadCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill").foregroundColor(AppTheme.bright)
                Text("一键下载版本").font(AppTheme.label(16, bold: true)).foregroundColor(AppTheme.text)
                Spacer()
            }
            HStack(spacing: 10) {
                Text("Minecraft 版本")
                    .font(AppTheme.label(12))
                    .foregroundColor(AppTheme.dim)
                if versionManager.loadingVersions && versionManager.versions.isEmpty {
                    ProgressView().controlSize(.small)
                } else {
                    ValuePicker("Minecraft 版本", selection: Binding(
                        get: { versionManager.selectedVersion },
                        set: { versionManager.selectVersion($0) }
                    ), options: versionManager.versions.map { ValueOption($0, "Mohist \($0)") })
                    .frame(width: 150)
                    .disabled(versionManager.downloading || versionManager.loadingVersions)
                }
                javaBadge(major: selectedJavaMajor, available: selectedJavaOK)
                Spacer()
            }

            if versionManager.loadingBuild {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在获取最新构建信息…").font(.system(size: 11.5)).foregroundColor(AppTheme.dim)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            } else if let build = versionManager.latestBuild {
                buildInfo(build)
            } else {
                Text("请选择一个版本查看最新构建")
                    .font(.system(size: 11.5))
                    .foregroundColor(AppTheme.dim)
            }

            if versionManager.downloading {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: max(0, min(1, versionManager.downloadProgress)))
                        .tint(AppTheme.bright)
                    Text(versionManager.downloadStatus)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(AppTheme.dim)
                }
            } else if !versionManager.downloadStatus.isEmpty {
                Text(versionManager.downloadStatus)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(AppTheme.bright)
            }
        }
        .sectionSpacing()
    }

    private func buildInfo(_ build: MohistBuildInfo) -> some View {
        let version = versionManager.selectedVersion
        let filename = versionManager.jarFilename(version: version, build: build)
        let installed = controller.installedJarURLs.contains { $0.lastPathComponent == filename }
        let running = controller.state != .stopped
        let canDownload = !running && !versionManager.downloading && !installed && selectedJavaOK

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Text("Mohist \(version)")
                            .font(.system(size: 15, weight: .bold, design: .monospaced))
                            .foregroundColor(AppTheme.text)
                        Text("build #\(build.id)")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(AppTheme.silver)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(AppTheme.silver.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    Text(build.changelog)
                        .font(.system(size: 12))
                        .foregroundColor(AppTheme.text.opacity(0.9))
                        .lineLimit(3)
                    Text("提交 \(build.shortCommit) · \(build.dateLabel) · \(build.author)\(build.forgeVersion.map { " · Forge \($0)" } ?? "")")
                        .font(.system(size: 10.5))
                        .foregroundColor(AppTheme.dim)
                }
                Spacer(minLength: 8)
                Button {
                    download(version: version, build: build)
                } label: {
                    HStack(spacing: 6) {
                        if versionManager.downloading {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            Image(systemName: installed ? "checkmark" : "arrow.down.to.line")
                        }
                        Text(installed ? "已安装" : (running ? "请先停止服务器" : (!selectedJavaOK ? "缺少 Java \(selectedJavaMajor)" : "下载并设为当前")))
                    }
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(canDownload ? .white : AppTheme.dim)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(canDownload ? AppTheme.action : Color.white.opacity(0.06))
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canDownload)
            }
        }
        .sectionSpacing()
    }

    private func download(version: String, build: MohistBuildInfo) {
        versionManager.downloadLatest(version: version, build: build, into: controller.serverDir) { result in
            if case .success(let url) = result {
                controller.reloadInstalledJars()
                controller.setActiveJar(url)
            }
        }
    }

    private var installedCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "internaldrive.fill").foregroundColor(AppTheme.silver)
                Text("已安装版本").font(AppTheme.label(16, bold: true)).foregroundColor(AppTheme.text)
                Text("\(controller.installedJarURLs.count)")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundColor(AppTheme.dim)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Spacer()
            }
            if controller.installedJarURLs.isEmpty {
                Text("还没有安装任何 Mohist 版本")
                    .font(.system(size: 12))
                    .foregroundColor(AppTheme.dim)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(controller.installedJarURLs.enumerated()), id: \.element) { index, url in
                        installedRow(url)
                        if index < controller.installedJarURLs.count - 1 {
                            Hairline()
                        }
                    }
                }
            }
        }
        .sectionSpacing()
    }

    private func installedRow(_ url: URL) -> some View {
        let version = controller.mcVersion(for: url) ?? "未知"
        let active = controller.activeJarName == url.lastPathComponent
        let running = controller.state != .stopped
        let javaMajor = controller.requiredJavaMajor(forMC: version)
        let javaOK = controller.javaAvailable(forMC: version)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map {
            ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
        } ?? "—"

        return HStack(spacing: 11) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text("Mohist \(version)")
                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                        .foregroundColor(AppTheme.text)
                    if active {
                        Text("当前")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(AppTheme.bright)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(AppTheme.bright.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    javaBadge(major: javaMajor, available: javaOK)
                }
                Text("\(url.lastPathComponent) · \(size)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(AppTheme.dim)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if !active {
                Button("设为当前") {
                    controller.setActiveJar(url)
                }
                .font(.system(size: 11, weight: .semibold))
                .buttonStyle(SoftButtonStyle(tint: AppTheme.bright))
                .disabled(running)
            }
            Button {
                ui.pendingDelete = url
            } label: {
                Image(systemName: "trash")
                    .font(AppTheme.label(12))
            }
            .buttonStyle(SoftButtonStyle(tint: AppTheme.text))
            .disabled(running)
            .help("删除版本")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func javaBadge(major: Int, available: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: available ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 10.5))
            Text("Java \(major)")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
        }
        .foregroundColor(available ? AppTheme.bright : AppTheme.emphasis)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background((available ? AppTheme.bright : AppTheme.emphasis).opacity(0.11), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .help(available ? "本机已安装 Temurin \(major)" : "本机未安装 Java \(major)，该版本无法启动")
    }

    private var noteCard: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "info.circle.fill")
                .foregroundColor(AppTheme.dim)
                .font(.system(size: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text("版本说明")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(AppTheme.text.opacity(0.9))
                Text("Mohist 1.20.x 使用 Java 17，1.21.x 使用 Java 21；1.12.2 / 1.16.5 等旧版需要 Java 8，本机未安装时仍可下载但无法启动。下载会校验官方 SHA256；删除会把 jar 移到废纸篓。切换版本后下次启动生效。")
                    .font(.system(size: 10.5))
                    .foregroundColor(AppTheme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(13)
        .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

}

// MARK: - EULA

struct EulaSheet: View {
    @ObservedObject var controller: ServerController

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 10) {
                Image(systemName: "doc.text.fill")
                    .font(.system(size: 18))
                    .foregroundColor(AppTheme.bright)
                Text("需要同意 Minecraft EULA")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(AppTheme.text)
            }
            Text("启动 Mohist 服务端前，需要同意 Minecraft 最终用户许可协议（EULA）。同意后会在服务端目录写入 eula.txt = true。")
                .font(.system(size: 12))
                .foregroundColor(AppTheme.dim)
                .fixedSize(horizontal: false, vertical: true)
            Link("打开 Minecraft EULA 全文", destination: URL(string: "https://aka.ms/MinecraftEULA")!)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(AppTheme.silver)
            HStack {
                Button("取消") {
                    controller.showEulaSheet = false
                }
                .buttonStyle(SoftButtonStyle())
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("同意并启动") {
                    controller.acceptEulaAndStart()
                }
                .font(.system(size: 12, weight: .bold))
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 470)
        .background(AppTheme.bg)
        .preferredColorScheme(.dark)
    }
}
