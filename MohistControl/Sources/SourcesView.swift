import SwiftUI
import AppKit

final class SourcesUI: ObservableObject {
    @Published var pendingDelete: InstalledCore? = nil
    @Published var showNewInstance = false
    @Published var newInstanceName = ""
}

struct SourcesView: View {
    @ObservedObject var controller: ServerController
    @ObservedObject var sourceManager: SourceManager
    @StateObject private var ui = SourcesUI()

    var body: some View {
        ScrollView {
            SectionHeading("Cores", detail: "\(controller.currentInstanceName)   /   \(controller.activeCore?.title ?? "未安装核心")")
            VStack(alignment: .leading, spacing: 18) {
                header
                if let banner = sourceManager.banner {
                    bannerView(banner, error: sourceManager.bannerIsError)
                }
                providerRow
                selectionCard
                if sourceManager.installing {
                    installingCard
                }
                installedCard
                noteCard
            }
            .padding(.horizontal, 26).padding(.bottom, 24)
        }
        .background(AppTheme.bg)
        .task {
            await sourceManager.ensureLoaded(controller: controller)
        }
        .onChange(of: controller.serverDir) { _, _ in
            Task { await sourceManager.loadVersions(controller: controller) }
        }
        .alert("删除这个服务端核心？", isPresented: Binding(
            get: { ui.pendingDelete != nil },
            set: { if !$0 { ui.pendingDelete = nil } }
        )) {
            Button("删除", role: .destructive) {
                if let core = ui.pendingDelete { controller.deleteCore(core) }
                ui.pendingDelete = nil
            }
            Button("取消", role: .cancel) { ui.pendingDelete = nil }
        } message: {
            Text("会删除 \(ui.pendingDelete?.title ?? "") 的核心文件（移到废纸篓）；实例的世界、mods 和配置不受影响。")
        }
        .sheet(isPresented: $ui.showNewInstance) {
            NewInstanceSheet(controller: controller, ui: ui)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if controller.state != .stopped {
                Label("停服后可安装或切换核心", systemImage: "lock").font(.system(size: 12)).foregroundStyle(AppTheme.dim)
            }
            Spacer()
            Button {
                Task { await sourceManager.loadVersions(controller: controller) }
            } label: {
                HStack(spacing: 6) {
                    if sourceManager.loading { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise") }
                    Text(sourceManager.loading ? "正在获取版本" : "刷新版本")
                }
                .font(AppTheme.label(12))
            }
            .buttonStyle(SoftButtonStyle(tint: AppTheme.silver))
            .disabled(sourceManager.loading || sourceManager.installing)
            .help("重新读取所选服务端的官方版本目录")
            Button {
                ui.newInstanceName = ""
                ui.showNewInstance = true
            } label: {
                Label("新建实例", systemImage: "plus.square.on.square")
                    .font(AppTheme.label(12))
            }
            .buttonStyle(SoftButtonStyle(tint: AppTheme.silver))
            .disabled(controller.state != .stopped)
            Button {
                controller.openServerFolder()
            } label: {
                Label("实例文件夹", systemImage: "folder")
                    .font(AppTheme.label(12))
            }
            .buttonStyle(SoftButtonStyle())
        }
    }

    private func bannerView(_ text: String, error: Bool) -> some View {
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

    private var providerRow: some View {
        HStack(spacing: 6) {
            ForEach(CoreProvider.allCases, id: \.self) { provider in
                let selected = sourceManager.provider == provider
                Button {
                    Task { await sourceManager.setProvider(provider, controller: controller) }
                } label: {
                    Text(provider.title).font(AppTheme.display(15)).tracking(-0.5)
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(ChoiceStyle(selected: selected))
                .disabled(sourceManager.installing)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(provider.subtitle)
            }
        }
    }

    private var selectionCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                Text("下载 \(sourceManager.provider.title)").font(AppTheme.label(16, bold: true)).foregroundColor(AppTheme.text)
                if sourceManager.loading { ProgressView().controlSize(.small) }
                Spacer()
                Text(sourceManager.provider.subtitle).font(.system(size: 10.5)).foregroundColor(AppTheme.dim)
            }
            if sourceManager.usingCachedCatalog && !sourceManager.loading {
                Label("当前显示本机记录的版本，可点右上角刷新", systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 10.5)).foregroundColor(AppTheme.dim)
            }
            HStack(spacing: 10) {
                Text("Minecraft 版本")
                    .font(AppTheme.label(12))
                    .foregroundColor(AppTheme.dim)
                if sourceManager.mcVersions.isEmpty && sourceManager.loading {
                    ProgressView().controlSize(.small)
                } else {
                    ValuePicker("Minecraft 版本", selection: Binding(
                        get: { sourceManager.selectedMC },
                        set: { newValue in Task { await sourceManager.selectMC(newValue, controller: controller) } }
                    ), options: sourceManager.mcVersions.map { ValueOption($0, $0) }, fallback: "暂无版本")
                    .frame(width: 130)
                    .disabled(sourceManager.loading || sourceManager.installing)
                }
                if sourceManager.releases.count > 1 {
                    Text("核心版本")
                        .font(AppTheme.label(12))
                        .foregroundColor(AppTheme.dim)
                    ValuePicker("核心版本", selection: Binding(
                        get: { sourceManager.selectedRelease?.id ?? "" },
                        set: { sourceManager.selectRelease($0) }
                    ), options: sourceManager.releases.map { ValueOption($0.id, $0.title) })
                    .frame(width: 180)
                    .disabled(sourceManager.loading || sourceManager.installing)
                }
                javaBadge(major: sourceManager.provider == .neoforge ? 21 : controller.requiredJavaMajor(forMC: sourceManager.selectedMC),
                          available: controller.javaURL(forMajor: sourceManager.provider == .neoforge ? 21 : controller.requiredJavaMajor(forMC: sourceManager.selectedMC)) != nil)
                Spacer()
            }
            if sourceManager.loading && sourceManager.releases.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取 \(sourceManager.provider.title) 可用版本…").font(.system(size: 11.5)).foregroundColor(AppTheme.dim)
                }
                .padding(.vertical, 8)
            } else if let release = sourceManager.selectedRelease {
                releaseCard(release)
            } else if sourceManager.loading {
                Text("正在连接官方站点。网络不可用时会保留已读取的目录。")
                    .font(.system(size: 11.5)).foregroundColor(AppTheme.dim)
            } else {
                Text(sourceManager.mcVersions.isEmpty
                     ? "尚未成功读取版本目录。检查网络后点右上角刷新版本。"
                     : "当前没有已缓存的构建详情。点右上角刷新版本，重新读取官方构建。")
                    .font(.system(size: 11.5))
                    .foregroundColor(AppTheme.dim)
            }
        }
        .sectionSpacing()
    }

    private func releaseCard(_ release: SourceRelease) -> some View {
        let running = controller.state != .stopped
        let neededJava = release.isNeoForgeInstaller ? 21 : controller.requiredJavaMajor(forMC: release.mcVersion)
        let javaOK = controller.javaURL(forMajor: neededJava) != nil
        let coreExists = controller.installedCores.contains {
            if release.isNeoForgeInstaller { return $0.provider == .neoforge && $0.version == release.version }
            return $0.id == release.filename
        }
        let canInstall = !running && !sourceManager.installing && !sourceManager.loading && javaOK && !coreExists
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Text(release.title)
                            .font(.system(size: 15, weight: .bold, design: .monospaced))
                            .foregroundColor(AppTheme.text)
                        Text("MC \(release.mcVersion)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundColor(AppTheme.silver)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(AppTheme.silver.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        if coreExists {
                            Text("已安装")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(AppTheme.bright)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(AppTheme.bright.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                    Text(release.detail)
                        .font(.system(size: 11.5))
                        .foregroundColor(AppTheme.text.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("文件 \(release.filename)\(release.sha256 != nil ? " · SHA256 校验" : "")")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(AppTheme.dim)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                Button {
                    Task { await sourceManager.installSelected(controller: controller) }
                } label: {
                    HStack(spacing: 6) {
                        if sourceManager.installing {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            Image(systemName: coreExists ? "checkmark" : "arrow.down.to.line")
                        }
                        Text(installingLabel(running: running, coreExists: coreExists, javaOK: javaOK, neededJava: neededJava))
                    }
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(canInstall ? .white : AppTheme.dim)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(canInstall ? AppTheme.action : Color.white.opacity(0.06))
                    )
                }
                .buttonStyle(QuietButtonStyle())
                .disabled(!canInstall)
            }
            if release.isNeoForgeInstaller {
                Text("NeoForge 使用官方 installer 安装：会在当前实例生成 libraries/ 与 unix_args.txt，首次安装约 20–40 秒；面板启动时自动使用 Java 21 和参数文件。")
                    .font(.system(size: 10))
                    .foregroundColor(AppTheme.dim)
            }
        }
        .sectionSpacing()
    }

    private func installingLabel(running: Bool, coreExists: Bool, javaOK: Bool, neededJava: Int) -> String {
        if sourceManager.installing { return "安装中" }
        if coreExists { return "已安装" }
        if running { return "请先停止服务器" }
        if !javaOK { return "缺少 Java \(neededJava)" }
        return "下载并安装"
    }

    private var installingCard: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small).tint(AppTheme.bright)
            VStack(alignment: .leading, spacing: 2) {
                Text("正在安装服务端核心")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(AppTheme.text)
                Text(sourceManager.status.isEmpty ? "准备中…" : sourceManager.status)
                    .font(.system(size: 11))
                    .foregroundColor(AppTheme.dim)
            }
            Spacer()
        }
        .padding(12)
        .background(AppTheme.bright.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var installedCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Text("已安装核心")
                    .font(AppTheme.label(16, bold: true))
                    .foregroundColor(AppTheme.text)
                Text("\(controller.installedCores.count)")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundColor(AppTheme.dim)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Spacer()
                Text(controller.serverDir.path)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(AppTheme.dim.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if controller.installedCores.isEmpty {
                Text("这个实例还没有服务端核心，从上面选一个来源下载安装吧")
                    .font(.system(size: 11.5))
                    .foregroundColor(AppTheme.dim)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 18)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(controller.installedCores.enumerated()), id: \.element.id) { index, core in
                        coreRow(core)
                        if index < controller.installedCores.count - 1 {
                            Hairline()
                        }
                    }
                }
            }
        }
        .padding(.vertical, 14)
        .overlay(alignment: .top) { Hairline() }
    }

    private func coreRow(_ core: InstalledCore) -> some View {
        let active = controller.activeCoreID == core.id
        let running = controller.state != .stopped
        return HStack(spacing: 11) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text("\(core.title) · MC \(core.mcVersion)")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(AppTheme.text)
                    if active {
                        Text("当前核心")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(AppTheme.bright)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(AppTheme.bright.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                Text("\(core.provider.title) · \(core.detail) · \(core.fileLabel)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(AppTheme.dim)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if !active {
                Button("设为当前") { controller.setActiveCore(core) }
                    .font(.system(size: 11, weight: .semibold))
                    .buttonStyle(SoftButtonStyle(tint: AppTheme.bright))
                    .disabled(running)
            }
            Button {
                ui.pendingDelete = core
            } label: {
                Image(systemName: "trash").font(AppTheme.label(12))
            }
            .buttonStyle(SoftButtonStyle(tint: AppTheme.text))
            .disabled(running)
            .help("删除核心")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func javaBadge(major: Int, available: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: available ? "checkmark.circle.fill" : "xmark.circle.fill").font(.system(size: 10.5))
            Text("Java \(major)").font(.system(size: 10.5, weight: .bold, design: .monospaced))
        }
        .foregroundColor(available ? AppTheme.bright : AppTheme.emphasis)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background((available ? AppTheme.bright : AppTheme.emphasis).opacity(0.11), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var noteCard: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "checkmark.shield.fill").foregroundColor(AppTheme.bright).font(.system(size: 12))
            VStack(alignment: .leading, spacing: 4) {
                Text("可信服务端源说明")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(AppTheme.text.opacity(0.9))
                Text("NeoForge：maven.neoforged.net 官方 Maven（1.21.1 对应 21.1.x，Java 21，支持 NeoForge 模组）；Mohist：api.mohistmc.com 官方 API（Forge/NeoForge + Bukkit 混合，部分版本暂无构建）；Paper：fill.papermc.io 官方 Fill API（高性能插件服，不支持 NeoForge 模组）；Purpur：api.purpurmc.org 官方 API（Paper 分支）；Fabric：meta.fabricmc.net 官方 Meta（Fabric 模组服）。全部使用上游官方 HTTPS 源；带哈希的会在下载后校验。")
                    .font(.system(size: 10.3))
                    .foregroundColor(AppTheme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .sectionSpacing()
    }

}

struct NewInstanceSheet: View {
    @ObservedObject var controller: ServerController
    @ObservedObject var ui: SourcesUI

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "plus.square.on.square").foregroundColor(AppTheme.silver)
                Text("新建服务端实例")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(AppTheme.text)
            }
            Text("会在 ~/Developer/MinecraftServer/instances/ 下创建 <名称> 独立目录，世界、mods、配置互不影响。创建后会切换到新实例，再去「服务端源」安装核心。")
                .font(.system(size: 11.5))
                .foregroundColor(AppTheme.dim)
                .fixedSize(horizontal: false, vertical: true)
            TextField("实例名称，例如 1.21.1-neoforge", text: $ui.newInstanceName)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundColor(AppTheme.text)
                .valueField()
                .onSubmit(create)
            if let err = controller.lastError {
                Text(err).font(.system(size: 11)).foregroundColor(AppTheme.text)
            }
            HStack {
                Button("取消") { ui.showNewInstance = false }
                    .buttonStyle(SoftButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("创建并切换") { create() }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(ui.newInstanceName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 460)
        .background(AppTheme.bg)
        .preferredColorScheme(.dark)
    }

    private func create() {
        guard let instance = controller.createInstance(named: ui.newInstanceName) else { return }
        ui.showNewInstance = false
        controller.switchInstance(instance)
    }
}
