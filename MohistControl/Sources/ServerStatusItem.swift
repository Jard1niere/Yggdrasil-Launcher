import AppKit
import SwiftUI
import Darwin

private struct ProcessReading {
    let ticks: UInt64
    let cpuTicks: UInt64
    let birth: UInt64
    let measuredAt: ContinuousClock.Instant
    let footprint: UInt64
    let resident: UInt64

    static func read(_ pid: pid_t) -> ProcessReading? {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { ptr in
            proc_pid_rusage(pid, RUSAGE_INFO_V4, UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self))
        }
        guard result == 0 else { return nil }
        return ProcessReading(ticks: mach_absolute_time(), cpuTicks: usage.ri_user_time + usage.ri_system_time,
                              birth: usage.ri_proc_start_abstime, measuredAt: .now,
                              footprint: usage.ri_phys_footprint, resident: usage.ri_resident_size)
    }

    // Both rusage CPU counters and mach_absolute_time use native Mach ticks.
    // Report one fully occupied logical core as 100%, as Activity Monitor does.
    func cpuPercent(since previous: ProcessReading) -> Double? {
        let elapsed = previous.measuredAt.duration(to: measuredAt)
        guard birth == previous.birth, ticks > previous.ticks, cpuTicks >= previous.cpuTicks,
              elapsed >= .milliseconds(500), elapsed < .seconds(4) else { return nil }
        return 100 * Double(cpuTicks - previous.cpuTicks) / Double(ticks - previous.ticks)
    }

    static func format(bytes: UInt64) -> String {
        if bytes < 1_073_741_824 { return String(format: "%.1f MiB", Double(bytes) / 1_048_576) }
        return String(format: "%.2f GiB", Double(bytes) / 1_073_741_824)
    }
}

private struct ProcessMetrics {
    let pid: pid_t
    let usage: ProcessReading?
    let cpuPercent: Double?

    init(pid: pid_t, previous: ProcessMetrics? = nil) {
        self.pid = pid
        let reading = ProcessReading.read(pid)
        usage = reading
        if let previous, previous.pid == pid, let baseline = previous.usage {
            cpuPercent = reading?.cpuPercent(since: baseline)
        } else {
            cpuPercent = nil
        }
    }

    var cpuText: String {
        cpuPercent.map { String(format: "%.1f%%", $0) } ?? (usage == nil ? "无法读取" : "采样中")
    }
    var machineText: String {
        let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
        return cpuPercent.map { String(format: "整机 %.1f%%", $0 / Double(cores)) } ?? "Java 进程"
    }
    var memoryText: String { usage.map { ProcessReading.format(bytes: $0.footprint) } ?? "—" }
    var memoryDetail: String {
        guard let usage else { return "暂时无法读取 Java 进程内存" }
        return "macOS 进程内存，含压缩内存。常驻内存 \(ProcessReading.format(bytes: usage.resident))"
    }
}

private struct ServerSample {
    let pid: pid_t
    let started: Date
    let players: [String]
    let count: Int
    let capacity: Int
    let managed: Bool
    let phase: String
}

private actor ServerSampler {
    let directory: URL
    let socket: String
    private let port: Int
    private let capacity: Int
    private var pid: pid_t
    private var start: TimeInterval?
    private var roster = ServerRoster()
    private var log = ServerLogReader()
    private var nextPing = ContinuousClock.now
    private var lastMax: Int?
    private var managedBefore = false

    init(directory: URL, pid: pid_t) {
        self.directory = directory
        self.pid = pid
        start = ServerRestart.processStartTime(pid)
        socket = ServerHostProtocol.socketPath(for: directory)
        let url = directory.appendingPathComponent("server.properties")
        let props = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let lines = props.split(whereSeparator: \.isNewline)
        func value(_ key: String) -> Int? {
            guard let line = lines.first(where: { $0.hasPrefix(key + "=") }) else { return nil }
            return Int(line.dropFirst(key.count + 1))
        }
        port = value("server-port") ?? 25565
        capacity = value("max-players") ?? 20
    }

    // A cached public server-list sample can lag player events or contain only twelve names.
    // Prefer the console roster and ask the host to reconcile it when counts diverge.
    func sample(refreshList: Bool) -> ServerSample? {
        let host = ServerHostProtocol.status(socket)
        if let current = host?.pid, current != pid {
            pid = current
            start = ServerRestart.processStartTime(pid)
            roster = ServerRoster()
            log = ServerLogReader()
            lastMax = nil
            nextPing = .now
        }
        guard let started = ServerRestart.processStartTime(pid), start == nil || started == start else { return nil }
        start = started
        let managed = host?.pid == pid && host?.ok == true
        let ready = !managed || (host?.ready == true && host?.stopping == false)
        let shouldPing = ready && (!managed || refreshList || .now >= nextPing)
        let status = shouldPing ? MinecraftStatus.fetch(port: port) : nil
        if shouldPing { nextPing = .now.advanced(by: .seconds(6)) }
        if let max = status?.max, max >= 0 { lastMax = max }
        if managed, let host {
            managedBefore = true
            let names = host.players
            if ready && (refreshList || (status != nil && status?.online != names.count)) {
                _ = ServerHostProtocol.request(ServerHostRequest(action: "list", expectedPID: pid), socketPath: socket)
            }
            roster.reconcile(sample: names, count: names.count)
        } else if !managedBefore {
            log.read(ServerLogReader.url(in: directory, managed: false)) { roster.consume(ServerRoster.clean($0)) }
            if let status { roster.reconcile(sample: status.sample?.map(\.name) ?? [], count: status.online) }
        }
        let players = roster.players
        let phase: String
        if host?.restarting == true { phase = "正在重启" }
        else if host?.stopping == true { phase = "正在保存" }
        else if !ready { phase = "启动中" }
        else if managed { phase = "运行中" }
        else { phase = managedBefore ? "重新连接中" : "外部服务" }
        return ServerSample(pid: pid, started: Date(timeIntervalSince1970: started),
                            players: players, count: managedBefore ? players.count : status?.online ?? players.count,
                            capacity: lastMax ?? capacity, managed: managed && ready, phase: phase)
    }
}

private struct ModerationTarget: Equatable {
    let name: String
    let ban: Bool
    let pid: pid_t
    let managed: Bool
    var title: String { ban ? "永久封禁" : "踢出" }

    func command(reason: String) -> String {
        "\(ban ? "ban" : "kick") \(name) \(ModerationReasonField.clean(reason))"
    }

    // Use the console channel understood by already-running hosts. Check the
    // current roster again after the operator has finished editing the reason.
    func send(reason: String, socket: String) -> ServerHostReply? {
        guard managed, ServerRoster.validName(name), let current = ServerHostProtocol.status(socket),
              current.pid == pid, current.ready, !current.stopping, current.players.contains(name) else {
            return ServerHostReply(ok: false, error: "玩家已离线或服务状态已变更，请重新选择。")
        }
        let request = ServerHostRequest(action: "command", command: command(reason: reason), expectedPID: pid)
        return ServerHostProtocol.request(request, socketPath: socket)
    }
}

// Use screen coordinates throughout. On a secondary display the status item's
// backing window can still be on the primary display when a click arrives.
private struct MenuAnchor {
    let center: CGFloat
    let visible: NSRect
    let top: CGFloat

    func frame(height: CGFloat) -> NSRect {
        let width = min(386, visible.width - 16)
        let left = min(max(visible.minX + 8, center - width / 2), visible.maxX - width - 8)
        let height = min(ceil(height), top - visible.minY - 8)
        return NSRect(x: left.rounded(), y: top - height, width: width, height: height)
    }
}

@MainActor
private final class MenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
}

@MainActor
private final class ServerStatusItem: NSObject, ObservableObject, NSApplicationDelegate, NSWindowDelegate {
    @Published var sample: ServerSample?
    @Published var target: ModerationTarget?
    @Published var receipt: String?
    @Published var sending = false
    @Published var maxRosterRows = 7
    private var clearReceipt: Task<Void, Never>?
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    @Published private(set) var metrics: ProcessMetrics?
    private var metricsTimer: Timer?
    private let panel = MenuPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: true)
    private var anchor: MenuAnchor?
    private var outsideClick: Any?
    private lazy var menuView = NSHostingView(rootView: ServerMenu(model: self))
    private var sampler: ServerSampler!
    private var timer: Timer?
    private var sampling = false
    private var missed = 0
    private var listRequested = false
    var instance: String { sampler.directory.lastPathComponent }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        guard let path = args.first(where: { $0.hasPrefix("--server-dir=") })?.dropFirst("--server-dir=".count),
              let id = args.first(where: { $0.hasPrefix("--server-pid=") })?.dropFirst("--server-pid=".count),
              let pid = pid_t(id) else { NSApp.terminate(nil); return }
        sampler = ServerSampler(directory: URL(fileURLWithPath: String(path), isDirectory: true), pid: pid)
        if let button = item.button {
            if let mark = TreeMark.image?.copy() as? NSImage {
                mark.size = NSSize(width: 18, height: 18)
                mark.isTemplate = true
                button.image = mark
            }
            button.imagePosition = .imageLeading
            button.imageScaling = .scaleProportionallyDown
            button.alignment = .center
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.toolTip = "Yggdrasil · \(instance)"
            button.target = self
            button.action = #selector(toggleMenu)
        }
        panel.delegate = self
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        menuView.sizingOptions = [.intrinsicContentSize]
        menuView.wantsLayer = true
        panel.contentView = menuView

        // Keep this clock independent of roster pings, host timeouts and clicks.
        metrics = ProcessMetrics(pid: pid)
        let tick = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let current = self.sample?.pid else { return }
                self.metrics = ProcessMetrics(pid: current, previous: self.metrics)
            }
        }
        tick.tolerance = 0.05
        RunLoop.main.add(tick, forMode: .common)
        metricsTimer = tick
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        schedule(interval: 2.5)
        refresh()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // The status item is owned by the running server. Ignore ordinary
        // quit requests. The monitor exits only after the server PID is gone.
        if sampler == nil { return .terminateNow }
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           let reason = event.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue,
           [kAEShutDown, kAERestart, kAELogOut, kAEReallyLogOut].contains(reason) {
            return .terminateNow
        }
        panel.close()
        return .terminateCancel
    }

    private func schedule(interval: TimeInterval) {
        timer?.invalidate()
        let clock = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        clock.tolerance = interval * 0.08
        RunLoop.main.add(clock, forMode: .common)
        timer = clock
    }

    func windowWillClose(_ notification: Notification) {
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        outsideClick = nil
        anchor = nil
        target = nil
        schedule(interval: 2.5)
    }

    func windowDidResignKey(_ notification: Notification) {
        if panel.isVisible && !pointerOnButton { panel.close() }
    }

    private var pointerOnButton: Bool {
        guard let button = item.button, let window = button.window else { return false }
        return window.convertToScreen(button.convert(button.bounds, to: nil)).contains(NSEvent.mouseLocation)
    }

    @objc private func screenChanged() {
        if panel.isVisible { panel.close() }
    }

    func resizeMenu(height: CGFloat) {
        guard let anchor, height > 0 else { return }
        let frame = anchor.frame(height: height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    @objc private func toggleMenu() {
        guard let button = item.button, let window = button.window else { return }
        if panel.isVisible { panel.close(); return }
        window.contentView?.layoutSubtreeIfNeeded()
        let buttonFrame = window.convertToScreen(button.convert(button.bounds, to: nil))
        let mouse = NSEvent.mouseLocation
        let clicked = NSApp.currentEvent?.type == .leftMouseUp || NSApp.currentEvent?.type == .leftMouseDown
        let point = clicked ? mouse : NSPoint(x: buttonFrame.midX, y: buttonFrame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? window.screen else { return }
        let visible = screen.visibleFrame
        let barHeight = max(NSStatusBar.system.thickness, screen.safeAreaInsets.top)
        var top = min(visible.maxY, screen.frame.maxY - barHeight)
        let localButton = buttonFrame.insetBy(dx: -2, dy: -2).contains(point) && buttonFrame.intersects(screen.frame)
        if localButton && buttonFrame.minY >= top - 12 {
            top = min(top, buttonFrame.minY)
        }
        let center = localButton ? buttonFrame.midX : point.x
        anchor = MenuAnchor(center: center, visible: visible, top: top - 2)
        maxRosterRows = max(1, min(8, Int((top - visible.minY - 400) / 38)))
        listRequested = true
        schedule(interval: 1)
        refresh()
        menuView.layoutSubtreeIfNeeded()
        resizeMenu(height: menuView.intrinsicContentSize.height)
        panel.makeKeyAndOrderFront(nil)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = menuView.layer {
            let slide = CABasicAnimation(keyPath: "transform.translation.y")
            slide.fromValue = layer.isGeometryFlipped ? -18 : 18
            slide.toValue = 0
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            let reveal = CAAnimationGroup()
            reveal.animations = [slide, fade]
            reveal.duration = 0.22
            reveal.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.84, 0.26, 1)
            layer.add(reveal, forKey: "reveal")
        }
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            guard let self, !self.pointerOnButton else { return }
            self.panel.close()
        }
    }

    private func refresh() {
        guard !sampling, let sampler else { return }
        sampling = true
        let fetchList = listRequested
        listRequested = false
        Task {
            let result = await sampler.sample(refreshList: fetchList)
            apply(result)
        }
    }

    private func apply(_ result: ServerSample?) {
        sampling = false
        guard let result else {
            missed += 1
            if missed >= 2 { NSApp.terminate(nil) }
            return
        }
        missed = 0
        if metrics?.pid != result.pid { metrics = ProcessMetrics(pid: result.pid) }
        sample = result
        if let button = item.button {
            let title = " \(result.count)"
            if button.title != title {
                button.title = title
                button.window?.contentView?.layoutSubtreeIfNeeded()
                if let old = anchor, let window = button.window {
                    let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
                    if abs(rect.midX - old.center) < 80 {
                        anchor = MenuAnchor(center: rect.midX, visible: old.visible, top: old.top)
                        resizeMenu(height: menuView.intrinsicContentSize.height)
                    }
                }
            }
        }
        item.button?.toolTip = "Yggdrasil · \(instance) · \(result.phase) · \(result.count) 人在线"
        if listRequested { refresh() }
    }

    func openPanel() {
        panel.close()
        let root = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        NSWorkspace.shared.openApplication(at: root, configuration: .init())
    }

    func moderate(_ name: String, ban: Bool) {
        guard !sending, let sample, sample.players.contains(name), ServerRoster.validName(name) else { return }
        receipt = nil
        target = ModerationTarget(name: name, ban: ban, pid: sample.pid, managed: sample.managed)
    }

    func submit(_ action: ModerationTarget, reason: String) {
        guard !sending, target == action, let sample, sample.pid == action.pid, sample.managed == action.managed,
              sample.players.contains(action.name), ServerRoster.validName(action.name) else { return }
        let summary = "\(action.title) \(action.name) · \(ModerationReasonField.clean(reason))"
        if !action.managed {
            guard sample.phase == "外部服务" else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(action.command(reason: reason), forType: .string)
            target = nil
            showReceipt("已复制指令 · \(summary)")
            return
        }
        sending = true
        let socket = sampler.socket
        Task {
            let reply = await Task.detached { action.send(reason: reason, socket: socket) }.value
            sending = false
            if reply?.ok == true {
                target = nil
                showReceipt("已发送 · \(summary)")
            } else {
                showReceipt(reply?.error ?? "指令发送失败，请检查服务端连接。")
            }
            refresh()
        }
    }

    private func showReceipt(_ message: String) {
        receipt = message
        clearReceipt?.cancel()
        clearReceipt = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            self?.receipt = nil
        }
    }

    func restart() {
        guard let sample, sample.managed,
              confirm("重启 \(instance)？", detail: "将断开当前连接，保存世界并重新启动服务器。", button: "重启") else { return }
        request(ServerHostRequest(action: "restart", expectedPID: sample.pid))
    }

    private func request(_ request: ServerHostRequest) {
        let socket = sampler.socket
        Task {
            let reply = await Task.detached { ServerHostProtocol.request(request, socketPath: socket) }.value
            if reply?.ok != true { inform("指令发送失败", detail: reply?.error ?? "无法连接服务器控制台。") }
            refresh()
        }
    }

    private func confirm(_ title: String, detail: String, button: String) -> Bool {
        panel.close()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "取消").keyEquivalent = "\r"
        alert.addButton(withTitle: button).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func inform(_ title: String, detail: String) {
        panel.close()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }
}

private struct MenuModerationEditor: View {
    @ObservedObject var model: ServerStatusItem
    let target: ModerationTarget
    let sample: ServerSample
    @ViewState private var reason = ""

    var body: some View {
        let available = sample.pid == target.pid && sample.players.contains(target.name) &&
            sample.managed == target.managed && (sample.managed || sample.phase == "外部服务")
        let tooLong = target.command(reason: reason).utf8.count > 2048
        VStack(alignment: .leading, spacing: 10) {
            Text("\(target.title) \(target.name)").font(AppTheme.label(14, bold: true))
            ModerationReasonField(reason: $reason)
            if !available {
                Text("玩家已离线或服务状态已变更").font(.caption)
            } else if tooLong {
                Text("原因太长，请缩短后重试").font(.caption)
            } else {
                Text("原因 · \(ModerationReasonField.clean(reason))").lineLimit(2).font(.caption).foregroundStyle(AppTheme.silver)
            }
            HStack {
                Spacer()
                Button("取消") { model.target = nil }.buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction)
                Button(target.managed ? "确认\(target.title)" : "复制指令") {
                    model.submit(target, reason: reason)
                }
                .buttonStyle(PrimaryButtonStyle()).disabled(!available || tooLong)
            }
        }
        .disabled(model.sending)
    }
}

private struct ServerMenu: View {
    @ObservedObject var model: ServerStatusItem
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Yggdrasil").font(AppTheme.display(36)).tracking(-1.7)
                    Text(model.instance).font(AppTheme.mono()).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 6) {
                        Circle().fill(model.sample?.managed == true ? AppTheme.ink : AppTheme.graphite).frame(width: 6, height: 6)
                        Text(model.sample?.phase ?? "连接中").font(.system(size: 11, weight: .medium))
                    }
                }
                Spacer(minLength: 4)
                if let mark = TreeMark.image {
                    Image(nsImage: mark).renderingMode(.original).resizable().interpolation(.high)
                        .frame(width: 105, height: 105).accessibilityHidden(true)
                }
            }
            .foregroundStyle(AppTheme.ink)
            .padding(.horizontal, 18).frame(maxWidth: .infinity).frame(height: 126)
            .background(AppTheme.paper)
            VStack(alignment: .leading, spacing: 12) {
                if let sample = model.sample {
                    HStack(spacing: 0) {
                        VStack(spacing: 2) {
                            metric("Java CPU", model.metrics?.cpuText ?? "采样中")
                            Text(model.metrics?.machineText ?? "").font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .help("Java 进程 \(sample.pid) 每秒采样，单核满载为 100%。整机占比按 \(ProcessInfo.processInfo.activeProcessorCount) 个逻辑核心折算。")
                        Divider()
                        metric("进程内存", model.metrics?.memoryText ?? "采样中").help(model.metrics?.memoryDetail ?? "")
                        Divider()
                        TimelineView(.periodic(from: .now, by: 1)) { clock in
                            metric("运行时间", duration(sample.started, now: clock.date))
                        }
                    }
                    .frame(height: 57).padding(.vertical, 8)
                    .overlay(alignment: .bottom) { Hairline() }
                    if let receipt = model.receipt {
                        Text(receipt).font(.caption).lineLimit(2).help(receipt)
                    }
                    if let target = model.target {
                        MenuModerationEditor(model: model, target: target, sample: sample)
                    } else {
                        roster(sample)
                    }
                }
                Divider()
                HStack {
                    Button { model.openPanel() } label: { Label("打开控制面板", systemImage: "macwindow") }
                        .buttonStyle(QuietButtonStyle())
                    Spacer()
                    Button { model.restart() } label: { Label("重启服务器…", systemImage: "arrow.clockwise") }
                        .buttonStyle(QuietButtonStyle()).disabled(model.sample?.managed != true || model.target != nil)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 14)
        }
        .frame(width: 386).fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
            DispatchQueue.main.async { model.resizeMenu(height: height) }
        }
        .foregroundStyle(AppTheme.text).background(AppTheme.bg)
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .preferredColorScheme(.dark).tint(AppTheme.silver)
    }

    @ViewBuilder
    private func roster(_ sample: ServerSample) -> some View {
        HStack {
            Text("在线玩家").font(.system(size: 14, weight: .semibold))
            Spacer()
            Text("\(sample.count) / \(sample.capacity)").monospacedDigit().foregroundStyle(.secondary)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : AppTheme.selection, value: sample.count)
        }
        if sample.players.isEmpty && sample.count == 0 {
            Label("暂无在线玩家", systemImage: "person.2").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 42)
        } else {
            if sample.players.count != sample.count {
                Text("正在同步名单，已读取 \(sample.players.count) 人").font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(sample.players, id: \.self) { name in
                        HStack(spacing: 8) {
                            PlayerMark(name: name, online: true).frame(width: 24, height: 24)
                            Text(name).font(AppTheme.mono(12)).lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 0)
                            Button(sample.managed ? "踢出" : "复制踢出") { model.moderate(name, ban: false) }
                                .accessibilityLabel("踢出 \(name)")
                            Button(sample.managed ? "封禁" : "复制封禁") { model.moderate(name, ban: true) }
                                .accessibilityLabel("封禁 \(name)")
                        }
                        .font(.system(size: 11, weight: .medium)).buttonStyle(SoftButtonStyle()).frame(height: 38)
                        .disabled(!sample.managed && sample.phase != "外部服务")
                    }
                }
            }
            .frame(height: CGFloat(min(model.maxRosterRows, sample.players.count)) * 38)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(AppTheme.figures(21)).tracking(-0.3).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity)
    }

    private func duration(_ start: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60)
    }
}

@main
struct YggdrasilStatusBarHelper {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = ServerStatusItem()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
