import SwiftUI

final class FrpUI: ObservableObject {
    @Published var showToken = false
    @Published var showAdvanced = false
    @Published var section = 0
}

// MARK: - 穿透设置

struct FrpSettingsView: View {
    @ObservedObject var controller: ServerController
    @ObservedObject var frp: FrpManager
    @StateObject private var ui = FrpUI()

    var body: some View {
        ScrollView {
            SectionHeading("Tunnel", detail: "SakuraFrp   /   \(frp.state.title)")
            VStack(alignment: .leading, spacing: 18) {
                header
                VStack(alignment: .leading, spacing: 18) {
                    switch ui.section {
                    case 0:
                        statusCard
                        tunnelListCard
                    case 1:
                        accountCard
                        optionsCard
                    default:
                        logCard
                    }
                }
                .pageTransition(on: ui.section)
            }
            .padding(.horizontal, 26).padding(.bottom, 24)
        }
        .background(AppTheme.bg)
        .task {
            if frp.tunnels.isEmpty, !frp.config.token.isEmpty {
                await frp.refreshTunnels()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            SectionSwitch(items: ["连接与隧道", "账号与选项", "日志"], selection: $ui.section)
            Spacer()
            Text(frp.config.autoStartWithServer ? "随服务器自动启动" : "手动启动").font(.system(size: 12)).foregroundStyle(AppTheme.dim)
            Button {
                Task { await frp.refreshTunnels() }
            } label: {
                HStack(spacing: 6) {
                    if frp.loadingTunnels {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text("刷新")
                }
                .font(AppTheme.label(12))
            }
            .buttonStyle(SoftButtonStyle(tint: AppTheme.silver))
            .disabled(frp.loadingTunnels || frp.checkingStatus)
            .help("从 SakuraFrp 重新拉取隧道列表和节点")
        }
    }

    // MARK: Status

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                ZStack {
                    Circle().strokeBorder(statusColor.opacity(0.55), lineWidth: 1).frame(width: 22, height: 22)
                    Circle().fill(statusColor).frame(width: 10, height: 10)
                }
                Text("frpc " + frp.state.title)
                    .font(AppTheme.label(21, bold: true))
                    .foregroundColor(statusColor)
                if let pid = frp.pid {
                    Text("PID \(pid)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(AppTheme.dim)
                }
                Spacer()
                if let saved = frp.savedBanner {
                    Text(saved)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(AppTheme.bright)
                }
            }
            if let err = frp.lastError {
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundColor(AppTheme.text)
                    .lineLimit(3)
                    .textSelection(.enabled)
            } else {
                Text(frp.statusText)
                    .font(.system(size: 11.5))
                    .foregroundColor(AppTheme.dim)
            }

            if let addr = frp.publicAddress {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("公网地址")
                            .font(.system(size: 10))
                            .foregroundColor(AppTheme.dim)
                        Text(addr)
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .foregroundColor(AppTheme.text)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(addr, forType: .string)
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(SoftButtonStyle())
                }
                .padding(10)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            HStack(spacing: 8) {
                Button {
                    frp.start(auto: false)
                } label: {
                    Label("启动穿透", systemImage: "play.fill")
                        .font(.system(size: 11.5, weight: .bold))
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(frp.state == .starting || frp.state == .running)

                Button {
                    frp.stop()
                } label: {
                    Label("停止穿透", systemImage: "stop.fill")
                        .font(AppTheme.label(12))
                }
                .buttonStyle(SoftButtonStyle(tint: AppTheme.text))
                .disabled(frp.state == .stopped)

                Button {
                    Task { await frp.checkStatus() }
                } label: {
                    HStack(spacing: 6) {
                        if frp.checkingStatus { ProgressView().controlSize(.small) }
                        else { Image(systemName: "stethoscope") }
                        Text(frp.checkingStatus ? "检测中…" : "检测状态")
                    }
                    .font(AppTheme.label(12))
                }
                .buttonStyle(SoftButtonStyle(tint: AppTheme.silver))
                .disabled(frp.checkingStatus)
                .help("检查本机 frpc 进程和 SakuraFrp 的隧道在线状态")

                Spacer()

                Button {
                    frp.openFrpcFolder()
                } label: {
                    Label("打开 frpc 目录", systemImage: "folder.fill")
                        .font(AppTheme.label(12))
                }
                .buttonStyle(SoftButtonStyle())
            }

            if let result = frp.checkResult {
                Text(result)
                    .font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .foregroundStyle(AppTheme.text).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("frpc 路径：\(frp.binaryURL.path)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(AppTheme.dim.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .sectionSpacing()
    }

    private var statusColor: Color {
        switch frp.state {
        case .stopped: return AppTheme.dim
        case .starting: return AppTheme.emphasis
        case .running: return AppTheme.bright
        case .failed: return AppTheme.text
        }
    }

    // MARK: Account

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: "person.crop.circle.fill").foregroundColor(AppTheme.silver)
                Text("SakuraFrp 账号").font(AppTheme.label(16, bold: true)).foregroundColor(AppTheme.text)
                if let name = frp.accountName {
                    Text("\(name)\(frp.accountGroup.map { " · \($0)" } ?? "")\(frp.accountSpeed.map { " · \($0)" } ?? "")")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(AppTheme.bright)
                }
                Spacer()
            }
            HStack(spacing: 8) {
                Text("访问密钥")
                    .font(AppTheme.label(12))
                    .foregroundColor(AppTheme.text)
                    .frame(width: 70, alignment: .leading)
                if ui.showToken {
                    TextField("SakuraFrp 用户信息页的访问密钥", text: $frp.config.token)
                        .textFieldStyle(.plain).valueField()
                        .font(AppTheme.mono(11.5))
                } else {
                    SecureField("SakuraFrp 用户信息页的访问密钥", text: $frp.config.token)
                        .textFieldStyle(.plain).valueField()
                        .font(AppTheme.mono(11.5))
                }
                Button(ui.showToken ? "隐藏" : "显示") { ui.showToken.toggle() }
                    .buttonStyle(SoftButtonStyle())
                    .font(.system(size: 10.5, weight: .semibold))
                Button {
                    Task {
                        frp.saveConfig(banner: "访问密钥已保存")
                        await frp.refreshTunnels()
                    }
                } label: {
                    Label("保存并拉取隧道", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(SoftButtonStyle(tint: AppTheme.bright))
                .disabled(frp.loadingTunnels || frp.checkingStatus)
            }
            if let err = frp.apiError {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundColor(AppTheme.text)
                    .textSelection(.enabled)
            }
            Text("访问密钥以明文保存在本机的 frp-config.json 和 frpc.ini 中，请妥善保管这两个文件。")
                .font(.system(size: 10.5))
                .foregroundColor(AppTheme.dim.opacity(0.9))
        }
        .sectionSpacing()
    }

    // MARK: Tunnel list (launcher style)

    private var tunnelListCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.rectangle").foregroundColor(AppTheme.silver)
                Text("我的隧道").font(AppTheme.label(16, bold: true)).foregroundColor(AppTheme.text)
                Text("\(frp.tunnels.count)")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundColor(AppTheme.dim)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Spacer()
                Button {
                    frp.openPanel()
                } label: {
                    Label("管理面板", systemImage: "safari")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(SoftButtonStyle())
                .help("在浏览器打开 SakuraFrp 隧道列表（新建/删除隧道）")
            }

            if frp.loadingTunnels && frp.tunnels.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在获取隧道列表…").font(.system(size: 11.5)).foregroundColor(AppTheme.dim)
                }
                .padding(.vertical, 8)
            } else if frp.tunnels.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(frp.config.token.isEmpty ? "填写上面的访问密钥并点击「保存并拉取隧道」" : "账号下还没有隧道：去 SakuraFrp 管理面板新建一条 TCP 隧道（本地 127.0.0.1:25565）后再点刷新")
                        .font(.system(size: 11.5))
                        .foregroundColor(AppTheme.dim)
                }
                .padding(.vertical, 6)
            } else {
                VStack(spacing: 8) {
                    ForEach(frp.tunnels) { t in
                        tunnelRow(t)
                    }
                }
            }
        }
        .sectionSpacing()
    }

    private func tunnelRow(_ t: SakuraTunnel) -> some View {
        let on = frp.isOn(t)
        let node = frp.nodeLabel(for: t)
        let remote = t.remote ?? "—"
        let local = "\(t.local_ip ?? "127.0.0.1"):\(t.local_port.map(String.init) ?? "25565")"
        return HStack(spacing: 12) {
            Rectangle().fill(on ? AppTheme.silver : AppTheme.graphite).frame(width: 3, height: 34)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(t.name)
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(AppTheme.text)
                    Text("TCP")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundColor(AppTheme.silver)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(AppTheme.silver.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    if t.online == true {
                        Text("在线")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(AppTheme.bright)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(AppTheme.bright.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    Text("ID \(t.id)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(AppTheme.dim)
                }
                Text("\(node) · 远端 \(remote) → \(local)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(AppTheme.dim)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if on, frp.state == .running, let addr = frp.publicAddress {
                    Text("已连接 · \(addr)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(AppTheme.bright)
                } else if on, frp.state == .starting {
                    Text("启动中…")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(AppTheme.emphasis)
                }
            }
            Spacer(minLength: 8)
            Toggle(t.name, isOn: Binding(
                get: { frp.isOn(t) },
                set: { newValue in
                    if newValue { frp.activate(t) } else { frp.deactivate(t) }
                }
            ))
            .labelsHidden()
            .toggleStyle(CheckControl())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Hairline() }
    }

    // MARK: Options

    private var optionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3").foregroundColor(AppTheme.silver)
                Text("frpc 选项").font(AppTheme.label(16, bold: true)).foregroundColor(AppTheme.text)
                Spacer()
            }

            toggleRow(
                title: "随服务器自动启动",
                desc: "点击「启动服务器」时自动拉起 frpc；18 秒内未检测到启动成功会自动重试，最多 3 次",
                isOn: $frp.config.autoStartWithServer
            )
            .onChange(of: frp.config.autoStartWithServer) { _, _ in frp.saveConfig(banner: "已保存") }

            Hairline()

            toggleRow(
                title: "绕过系统代理（--proxy none）",
                desc: "关闭后 frpc 走系统代理或自定义代理；如果开了 Clash 等系统代理建议保持开启",
                isOn: $frp.config.bypassProxy
            )
            .onChange(of: frp.config.bypassProxy) { _, _ in frp.saveConfig(banner: "已保存") }
            if !frp.config.bypassProxy {
                HStack(spacing: 8) {
                    Text("代理 URI")
                        .font(AppTheme.label(12))
                        .foregroundColor(AppTheme.text)
                        .frame(width: 150, alignment: .leading)
                    TextField("socks5://127.0.0.1:7890（留空=系统代理）", text: $frp.config.proxyURI)
                        .textFieldStyle(.plain).valueField()
                        .font(AppTheme.mono(11.5))
                        .onSubmit { frp.saveConfig() }
                }
            }

            Hairline()

            toggleRow(
                title: "持久 RunID（persist_runid）",
                desc: "必须关闭！开启（默认）时 SakuraFrp 节点会在「限速已更新」后立刻断开（ctl connection closed）导致隧道启动超时；关闭后每次用随机 RunID。",
                isOn: $frp.config.persistRunid
            )
            .onChange(of: frp.config.persistRunid) { _, _ in frp.saveConfig(banner: "已保存") }

            Hairline()

            toggleRow(
                title: "Minecraft 局域网探测（minecraft_detect）",
                desc: "监测局域网开房自动改本地端口；macOS 上不可用（Apple 限制），建议保持关闭",
                isOn: $frp.config.minecraftDetect
            )
            .onChange(of: frp.config.minecraftDetect) { _, _ in frp.saveConfig(banner: "已保存") }

            Hairline()

            HStack(spacing: 10) {
                Text("frpc 日志级别")
                    .font(AppTheme.label(12))
                    .foregroundColor(AppTheme.text)
                    .frame(width: 150, alignment: .leading)
                let levels = ["info", "debug", "warn", "error"]
                SectionSwitch(items: levels, selection: Binding(
                    get: { levels.firstIndex(of: frp.config.logLevel) ?? 0 },
                    set: { frp.config.logLevel = levels[$0] }
                ))
                .onChange(of: frp.config.logLevel) { _, _ in frp.saveConfig(banner: "已保存") }
                Spacer()
            }

            Hairline()

            DisclosureGroup(isExpanded: $ui.showAdvanced) {
                VStack(spacing: 9) {
                    row(label: "隧道名称", help: "frpc.ini 的 [段名]，一般自动同步不用改") {
                        TextField("Minecraft", text: $frp.config.name)
                            .textFieldStyle(.plain).valueField()
                            .font(AppTheme.mono(11.5))
                    }
                    row(label: "节点地址", help: "SakuraFrp 节点域名（选择隧道时自动填）") {
                        TextField("node.example.com", text: $frp.config.serverAddr)
                            .textFieldStyle(.plain).valueField()
                            .font(AppTheme.mono(11.5))
                    }
                    row(label: "节点端口", help: "sakura_mode 节点端口，通常 8088") {
                        TextField("8088", value: $frp.config.serverPort, format: .number)
                            .textFieldStyle(.plain).valueField()
                            .font(AppTheme.mono(11.5))
                            .frame(width: 110)
                    }
                    row(label: "本地地址 / 端口", help: "frpc 转发到的本机地址") {
                        HStack(spacing: 6) {
                            TextField("127.0.0.1", text: $frp.config.localIP)
                                .textFieldStyle(.plain).valueField()
                                .font(AppTheme.mono(11.5))
                                .frame(width: 150)
                            Text(":").foregroundColor(AppTheme.dim)
                            TextField("25565", value: $frp.config.localPort, format: .number)
                                .textFieldStyle(.plain).valueField()
                                .font(AppTheme.mono(11.5))
                                .frame(width: 80)
                        }
                    }
                    row(label: "远端端口", help: "SakuraFrp 分配的远程端口") {
                        TextField("远端端口", value: $frp.config.remotePort, format: .number)
                            .textFieldStyle(.plain).valueField()
                            .font(AppTheme.mono(11.5))
                            .frame(width: 110)
                    }
                    HStack {
                        Spacer()
                        Button {
                            frp.saveConfig()
                        } label: {
                            Label("保存手动参数", systemImage: "checkmark.seal.fill")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(SoftButtonStyle(tint: AppTheme.bright))
                    }
                }
                .padding(.top, 8)
            } label: {
                Text("高级 · 手动参数")
                    .font(AppTheme.label(12))
                    .foregroundColor(AppTheme.dim)
            }
        }
        .sectionSpacing()
    }

    // MARK: Log

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text.fill").foregroundColor(AppTheme.dim)
                Text("frpc 日志（最近 400 行）").font(.system(size: 13, weight: .bold)).foregroundColor(AppTheme.text)
                Spacer()
                Button("清空显示") { frp.clearPanelLog() }
                    .buttonStyle(SoftButtonStyle())
                    .font(.system(size: 10.5, weight: .semibold))
            }
            ZStack(alignment: .topLeading) {
                Rectangle().fill(AppTheme.bg)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(frp.logLines.enumerated()), id: \.offset) { _, line in
                            Text(ConsoleText.styled(line))
                                .font(AppTheme.mono(11))
                                .foregroundColor(logColor(line))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(10)
                }
                .frame(height: 348)
            }
        }
        .sectionSpacing()
    }

    private func logColor(_ line: String) -> Color {
        let l = ConsoleText.plain(line).lowercased()
        if l.contains("✗") || l.contains("error") || l.contains("ctl connection closed") || l.contains("failed") || l.contains("[e]") {
            return ConsoleText.color(level: "ERROR", text: l)
        }
        if l.contains("limit") || l.contains("warn") || l.contains("[w]") { return ConsoleText.color(level: "WARN", text: l) }
        if l.contains("start proxy success") || l.contains("started successfully") { return ConsoleText.color(level: "INFO", text: "✓") }
        return ConsoleText.color(level: "INFO", text: l)
    }

    // MARK: Helpers

    private func row<Content: View>(label: String, help: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(AppTheme.label(12))
                    .foregroundColor(AppTheme.text)
                Text(help)
                    .font(.system(size: 10.5))
                    .foregroundColor(AppTheme.dim.opacity(0.9))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 160, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }

    private func toggleRow(title: String, desc: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppTheme.label(12))
                    .foregroundColor(AppTheme.text)
                Text(desc)
                    .font(.system(size: 10.5))
                    .foregroundColor(AppTheme.dim.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(CheckControl())
                .controlSize(.small)
        }
    }

}
