import SwiftUI
import AppKit

final class ModsUI: ObservableObject {
    @Published var pendingDelete: InstalledMod? = nil
    @Published var browsing = false
}

struct ModsView: View {
    @ObservedObject var controller: ServerController
    @ObservedObject var modManager: ModManager
    @StateObject private var ui = ModsUI()

    var body: some View {
        ScrollView {
            SectionHeading("Mods", detail: "\(controller.activeProviderTitle)  \(controller.activeMCVersion)   /   \(controller.currentInstanceName)")
            VStack(alignment: .leading, spacing: 18) {
                header
                if let banner = modManager.banner {
                    bannerView(banner)
                }
                if modManager.installingProjectID != nil {
                    installProgressCard
                }
                VStack(alignment: .leading, spacing: 18) {
                    if ui.browsing {
                        searchCard
                        resultsSection
                    } else {
                        installedSection
                    }
                }
                .pageTransition(on: ui.browsing)
            }
            .padding(.horizontal, 26).padding(.bottom, 24)
        }
        .background(AppTheme.bg)
        .task {
            modManager.refreshInstalled(controller: controller)
            if modManager.results.isEmpty && !modManager.searching {
                await modManager.search(controller: controller)
            }
        }
        .onChange(of: controller.serverDir) { _, _ in
            modManager.refreshInstalled(controller: controller)
            Task { await modManager.search(controller: controller) }
        }
        .alert("删除这个模组？", isPresented: Binding(
            get: { ui.pendingDelete != nil },
            set: { if !$0 { ui.pendingDelete = nil } }
        )) {
            Button("删除", role: .destructive) {
                if let mod = ui.pendingDelete {
                    modManager.delete(mod: mod, controller: controller)
                }
                ui.pendingDelete = nil
            }
            Button("取消", role: .cancel) { ui.pendingDelete = nil }
        } message: {
            Text("会把 \(ui.pendingDelete?.displayName ?? "") 移到废纸篓。")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            SectionSwitch(items: ["已安装", "搜索 Modrinth"], selection: Binding(
                get: { ui.browsing ? 1 : 0 }, set: { ui.browsing = $0 == 1 }
            ))
            Spacer()
            Button {
                modManager.importLocal(controller: controller)
            } label: {
                Label("导入本地模组", systemImage: "square.and.arrow.down")
                    .font(AppTheme.label(12))
            }
            .buttonStyle(SoftButtonStyle(tint: AppTheme.silver))
            .disabled(controller.state != .stopped)
            Button {
                controller.openModsFolder()
            } label: {
                Label("mods 文件夹", systemImage: "folder")
                    .font(AppTheme.label(12))
            }
            .buttonStyle(SoftButtonStyle())
        }
    }

    private func bannerView(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: modManager.bannerIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .foregroundColor(modManager.bannerIsError ? AppTheme.text : AppTheme.bright)
        .padding(12)
        .background((modManager.bannerIsError ? AppTheme.text : AppTheme.bright).opacity(0.1),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var searchCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(AppTheme.dim)
                TextField("搜索 Modrinth 模组，例如 JEI、Create、Farmer's Delight…", text: $modManager.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundColor(AppTheme.text)
                    .onSubmit { runSearch() }
                if !modManager.query.isEmpty {
                    Button {
                        modManager.query = ""
                        runSearch()
                    } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 26, height: 26)
                            .foregroundColor(AppTheme.dim.opacity(0.7))
                    }
                    .buttonStyle(QuietButtonStyle())
                }
                Button {
                    runSearch()
                } label: {
                    HStack(spacing: 5) {
                        if modManager.searching {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            Image(systemName: "magnifyingglass")
                        }
                        Text("搜索")
                    }
                    .font(.system(size: 11.5, weight: .bold))
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(modManager.searching)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(AppTheme.panel, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            HStack(spacing: 6) {
                Text("热门搜索")
                    .font(.system(size: 10.5))
                    .foregroundColor(AppTheme.dim)
                ForEach(["JEI", "Create", "Farmer's Delight", "Curios"], id: \.self) { term in
                    Button(term) {
                        modManager.query = term
                        runSearch()
                    }
                    .buttonStyle(QuickChipStyle())
                    .disabled(modManager.searching)
                }
                Spacer()
                if modManager.totalHits > 0 {
                    Text("共 \(modManager.totalHits) 个匹配")
                        .font(.system(size: 10.5))
                        .foregroundColor(AppTheme.dim)
                }
            }
        }
        .sectionSpacing()
    }

    private func runSearch() {
        Task { await modManager.search(controller: controller) }
    }

    private var installProgressCard: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small).tint(AppTheme.bright)
            VStack(alignment: .leading, spacing: 2) {
                Text("正在安装模组")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(AppTheme.text)
                Text(modManager.installStatus.isEmpty ? "准备中…" : modManager.installStatus)
                    .font(.system(size: 11))
                    .foregroundColor(AppTheme.dim)
                    .lineLimit(2)
            }
            Spacer()
        }
        .padding(12)
        .background(AppTheme.bright.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var resultsSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass.circle.fill").foregroundColor(AppTheme.silver)
                Text("搜索结果")
                    .font(AppTheme.label(16, bold: true))
                    .foregroundColor(AppTheme.text)
                Text("Modrinth · \(controller.activeProviderTitle) \(controller.activeMCVersion)")
                    .font(.system(size: 10.5))
                    .foregroundColor(AppTheme.dim)
                Spacer()
            }
            if modManager.searching && modManager.results.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在搜索 Modrinth…")
                        .font(.system(size: 11.5))
                        .foregroundColor(AppTheme.dim)
                }
                .padding(.vertical, 16)
            } else if modManager.results.isEmpty {
                Text("没有找到结果。可以换个关键词，或检查当前服务端版本/加载器")
                    .font(.system(size: 11.5))
                    .foregroundColor(AppTheme.dim)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 18)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 12)], alignment: .leading, spacing: 12) {
                    ForEach(modManager.results) { hit in
                        resultRow(hit)
                    }
                }
            }
        }
        .sectionSpacing()
    }

    private func resultRow(_ hit: ModrinthHit) -> some View {
        let installing = modManager.installingProjectID == hit.project_id
        let installed = modManager.isInstalled(hit)
        let running = controller.state != .stopped
        let busy = modManager.installingProjectID != nil
        let canInstall = !installed && !busy && !running

        return HStack(alignment: .top, spacing: 12) {
            if let icon = hit.icon_url, let url = URL(string: icon) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.renderingMode(.original).resizable().scaledToFill().frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(hit.title)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(AppTheme.text)
                        .lineLimit(1)
                    if installed {
                        Text("已安装")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(AppTheme.bright)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(AppTheme.bright.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                Text("\(hit.author ?? "未知作者") · \(formatCount(hit.downloads ?? 0)) 次下载")
                    .font(.system(size: 10.5))
                    .foregroundColor(AppTheme.dim)
                Text(hit.description)
                    .font(.system(size: 11.5))
                    .foregroundColor(AppTheme.text.opacity(0.8))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Button {
                Task { await modManager.install(hit: hit, controller: controller) }
            } label: {
                HStack(spacing: 5) {
                    if installing {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Image(systemName: installed ? "checkmark" : "arrow.down.circle")
                    }
                    Text(installing ? "安装中" : (installed ? "已安装" : "安装"))
                }
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(canInstall ? .white : AppTheme.dim)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(canInstall ? AppTheme.action : Color.white.opacity(0.06))
                )
            }
            .buttonStyle(QuietButtonStyle())
            .disabled(!canInstall)
            .help(running ? "请先停止服务器" : (installed ? "已经安装" : "一键下载并安装"))
        }
        .padding(11)
    }

    private var installedSection: some View {
        let disabledCount = modManager.installedMods.filter { !$0.enabled }.count
        let enabledCount = modManager.installedMods.filter { $0.enabled }.count
        let running = controller.state != .stopped
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Text("本地模组")
                    .font(AppTheme.label(16, bold: true))
                    .foregroundColor(AppTheme.text)
                Text("启用 \(enabledCount) · 禁用 \(disabledCount)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(AppTheme.dim)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Spacer()
                if disabledCount > 0 {
                    Button("全部启用") { modManager.setAll(enabled: true, controller: controller) }
                        .font(.system(size: 10.5, weight: .semibold))
                        .buttonStyle(SoftButtonStyle(tint: AppTheme.bright))
                        .disabled(running)
                }
                if enabledCount > 0 {
                    Button("全部禁用") { modManager.setAll(enabled: false, controller: controller) }
                        .font(.system(size: 10.5, weight: .semibold))
                        .buttonStyle(SoftButtonStyle(tint: AppTheme.emphasis))
                        .disabled(running)
                }
                Text(running ? "停服后可修改模组" : "下次启动生效")
                    .font(.system(size: 10.5))
                    .foregroundColor(AppTheme.dim)
            }
            if modManager.installedMods.isEmpty {
                Text("当前实例还没有本地模组。可从 Modrinth 搜索或导入文件。")
                    .font(.system(size: 11.5))
                    .foregroundColor(AppTheme.dim)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 18)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(modManager.installedMods.enumerated()), id: \.element) { index, mod in
                        installedRow(mod)
                        if index < modManager.installedMods.count - 1 {
                            Hairline()
                        }
                    }
                }
            }
        }
        .padding(.vertical, 15)
        .overlay(alignment: .top) { Hairline() }
    }

    private func installedRow(_ mod: InstalledMod) -> some View {
        let running = controller.state != .stopped
        return HStack(spacing: 11) {
            Rectangle().fill(mod.enabled ? AppTheme.silver : AppTheme.graphite)
                .frame(width: 3, height: 27)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(mod.displayName)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundColor(AppTheme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !mod.enabled {
                        Text("已禁用")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(AppTheme.emphasis)
                            .padding(.horizontal, 5).padding(.vertical, 1.5)
                            .background(AppTheme.emphasis.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                Text("\(ByteCountFormatter.string(fromByteCount: mod.size, countStyle: .file)) · \(mod.enabled ? "已启用" : "已禁用")")
                    .font(.system(size: 10.5))
                    .foregroundColor(AppTheme.dim)
            }
            Spacer(minLength: 6)
            Toggle(mod.displayName, isOn: Binding(
                get: { mod.enabled },
                set: { _ in modManager.toggle(mod: mod, controller: controller) }
            ))
            .labelsHidden()
            .toggleStyle(CheckControl())
            .controlSize(.small)
            .disabled(running)
            .help(mod.enabled ? "点击禁用此模组" : "点击重新启用此模组")
            Button {
                ui.pendingDelete = mod
            } label: {
                Image(systemName: "trash")
                    .font(AppTheme.label(12))
            }
            .buttonStyle(SoftButtonStyle(tint: AppTheme.text))
            .disabled(running)
            .help("删除模组")
        }
        .padding(.horizontal, 3)
        .padding(.vertical, 10)
        .opacity(mod.enabled ? 1 : 0.68)
    }

    private func formatCount(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000) }
        return "\(n)"
    }

}

struct QuickChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(AppTheme.dim)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.white.opacity(configuration.isPressed ? 0.15 : 0.07), in: Capsule())
    }
}
