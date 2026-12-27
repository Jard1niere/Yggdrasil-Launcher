import SwiftUI
import AppKit

enum WorldSettingsSection { case worlds, settings }

@MainActor
final class WorldEditorUI: ObservableObject {
    @Published var isPresented = false
    @Published var editingWorld: WorldInfo? = nil
    @Published var folderName = ""
    @Published var displayName = ""
    @Published var seed = ""
    @Published var levelType = "normal"
    @Published var gameMode = "survival"
    @Published var difficulty = "easy"
    @Published var allowNether = true
    @Published var generateStructures = true
    @Published var spawnMonsters = true
    @Published var spawnAnimals = true
    @Published var spawnNPCs = true
    @Published var spawnProtection = "16"
    @Published var localError: String? = nil

    var isEditing: Bool { editingWorld != nil }

    func openCreate() {
        editingWorld = nil
        localError = nil
        folderName = "world2"
        displayName = ""
        seed = ""
        levelType = "normal"
        gameMode = "survival"
        difficulty = "easy"
        allowNether = true
        generateStructures = true
        spawnMonsters = true
        spawnAnimals = true
        spawnNPCs = true
        spawnProtection = "16"
        isPresented = true
    }

    func openEdit(_ world: WorldInfo, controller: ServerController) {
        editingWorld = world
        localError = nil
        folderName = world.name
        displayName = world.meta?.levelName ?? world.name
        seed = ""
        levelType = "normal"
        switch world.meta?.gameType {
        case 1: gameMode = "creative"
        case 2: gameMode = "adventure"
        case 3: gameMode = "spectator"
        default: gameMode = "survival"
        }
        switch world.meta?.difficulty {
        case 0: difficulty = "peaceful"
        case 1: difficulty = "easy"
        case 2: difficulty = "normal"
        case 3: difficulty = "hard"
        default: difficulty = "easy"
        }
        let props = ServerProperties.read(url: controller.serverDir.appendingPathComponent("server.properties"))
        allowNether = (props["allow-nether"] ?? "true").lowercased() == "true"
        generateStructures = (props["generate-structures"] ?? "true").lowercased() == "true"
        spawnMonsters = (props["spawn-monsters"] ?? "true").lowercased() == "true"
        spawnAnimals = (props["spawn-animals"] ?? "true").lowercased() == "true"
        spawnNPCs = (props["spawn-npcs"] ?? "true").lowercased() == "true"
        spawnProtection = props["spawn-protection"] ?? "16"
        isPresented = true
    }
}

final class WorldSettingsUI: ObservableObject {
    @Published var section: WorldSettingsSection = .worlds
    @Published var showAlert = false
    @Published var alertTitle = ""
    @Published var alertMessage = ""
    @Published var alertConfirmLabel = "确定"
    var confirmAction: (() -> Void)? = nil

    func ask(title: String, message: String, confirm: String, action: @escaping () -> Void) {
        alertTitle = title
        alertMessage = message
        alertConfirmLabel = confirm
        confirmAction = action
        showAlert = true
    }
}

// A stack of isometric terrain slices, simplified at toolbar size.
private struct WorldBackupMark: View {
    let side: CGFloat

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 32, y: size.height / 32)
            func facet(_ vertices: [CGPoint], white: Double) {
                var path = Path()
                path.addLines(vertices)
                path.closeSubpath()
                context.fill(path, with: .color(Color(white: white)))
            }
            let front = CGPoint(x: 16, y: 16)
            let left = CGPoint(x: 1, y: 8.5)
            let right = CGPoint(x: 31, y: 8.5)
            facet([left, CGPoint(x: 16, y: 1), right, front], white: 0.97)
            let layers = side < 18 ? 2 : 3
            let spacing: CGFloat = layers == 2 ? 9 : 5.75
            let thickness = spacing - (layers == 2 ? 3 : 1.9)
            for layer in 0..<layers {
                let y = CGFloat(layer) * spacing
                let shade = Double(layer) * 0.12
                for edge in [left, right] {
                    facet([CGPoint(x: edge.x, y: edge.y + y), CGPoint(x: 16, y: 16 + y),
                           CGPoint(x: 16, y: 16 + y + thickness), CGPoint(x: edge.x, y: edge.y + y + thickness)],
                          white: (edge == left ? 0.82 : 0.59) - shade)
                }
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

private struct BackupNoteEditor: View {
    let backup: WorldBackup
    let save: (String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var draft = ""
    @ViewState private var errorMessage: String?
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                WorldBackupMark(side: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text("备份备注").font(AppTheme.label(16, bold: true))
                    Text(backup.name).font(AppTheme.mono()).foregroundStyle(AppTheme.dim)
                        .textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                }
            }
            TextField("留空时显示原文件名", text: $draft)
                .textFieldStyle(.plain).valueField().focused($editing)
                .accessibilityLabel("备份备注").onSubmit(commit)
            if let errorMessage {
                Text(errorMessage).font(AppTheme.label(12)).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if !draft.isEmpty {
                    Button("清空") { draft = ""; editing = true }.buttonStyle(QuietButtonStyle())
                }
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction)
                Button("保存", action: commit).buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 430).background(AppTheme.bg)
        .onAppear { draft = backup.note; editing = true }
    }

    private func commit() {
        guard draft.utf8.count <= WorldBackup.noteCapacity else {
            errorMessage = "备注太长，请缩短后保存。"
            return
        }
        do {
            try save(draft)
            dismiss()
        } catch CocoaError.fileWriteFileExists {
            errorMessage = "这份备份或备注已变更，请刷新列表后重试。"
        } catch {
            errorMessage = "保存失败：\(error.localizedDescription)"
        }
    }
}

struct WorldSettingsView: View {
    @ObservedObject var controller: ServerController
    @ObservedObject var worldManager: WorldManager
    @ObservedObject var settingsStore: SettingsStore
    @StateObject private var ui = WorldSettingsUI()
    @StateObject private var editor = WorldEditorUI()
    @StateObject private var iconManager = ServerIconManager()
    @ViewState private var editingBackup: WorldBackup?

    var body: some View {
        VStack(spacing: 0) {
            SectionHeading(ui.section == .worlds ? "Worlds" : "Settings", detail: "\(controller.currentInstanceName)   /   \(worldManager.worlds.count) 个世界")
            header
            Hairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if ui.section == .worlds {
                        worldsContent
                    } else {
                        settingsContent
                    }
                }
                .padding(.horizontal, 26).padding(.vertical, 18)
            }
            .pageTransition(on: ui.section)
        }
        .background(AppTheme.bg)
        .task {
            worldManager.refresh(controller: controller)
            settingsStore.load(controller: controller)
            iconManager.refresh(controller: controller)
        }
        .onChange(of: ui.section) { _, newValue in
            if newValue == .settings && !settingsStore.loaded {
                settingsStore.load(controller: controller)
            }
            if newValue == .worlds {
                worldManager.refresh(controller: controller)
            }
            if newValue == .settings {
                iconManager.refresh(controller: controller)
            }
        }
        .onChange(of: controller.serverDir) { _, _ in
            editor.isPresented = false
            editingBackup = nil
            worldManager.refresh(controller: controller)
            settingsStore.load(controller: controller)
            iconManager.refresh(controller: controller)
        }
        .sheet(isPresented: $editor.isPresented) {
            WorldEditorSheet(controller: controller, worldManager: worldManager, editor: editor)
        }
        .sheet(item: $editingBackup) { backup in
            BackupNoteEditor(backup: backup) { draft in
                try worldManager.saveNote(draft, for: backup, controller: controller)
            }
        }
        .alert(ui.alertTitle, isPresented: $ui.showAlert) {
            Button(ui.alertConfirmLabel, role: .destructive) {
                ui.confirmAction?()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(ui.alertMessage)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            SectionSwitch(items: ["世界管理", "服务端设置"], selection: Binding(
                get: { ui.section == .worlds ? 0 : 1 }, set: { ui.section = $0 == 0 ? .worlds : .settings }
            ))
            Spacer()
            if controller.state != .stopped {
                Text(ui.section == .worlds ? "运行中 · 可编辑备份备注" : "运行中只读")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(AppTheme.emphasis)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(AppTheme.emphasis.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(.horizontal, 26)
        .padding(.bottom, 12)
    }

    // MARK: - Worlds

    private var worldsContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let banner = worldManager.banner {
                bannerView(text: banner, error: worldManager.bannerIsError)
            }
            if worldManager.busy {
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small).tint(AppTheme.bright)
                    Text(worldManager.status.isEmpty ? "正在处理…" : worldManager.status)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(AppTheme.text)
                    Spacer()
                }
                .padding(12)
                .background(AppTheme.bright.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            worldsSummary
            if worldManager.scanning && worldManager.worlds.isEmpty {
                ProgressView("正在读取世界…").controlSize(.small).frame(maxWidth: .infinity, minHeight: 90)
            } else if worldManager.worlds.isEmpty {
                emptyCard(icon: "globe", title: "还没有发现世界", subtitle: "启动一次服务器后会自动生成 world 世界")
            } else {
                ForEach(worldManager.worlds) { world in
                    worldCard(world)
                }
            }
            backupsSection
        }
    }

    private var worldsSummary: some View {
        HStack(spacing: 14) {
            infoStat(title: "世界数量", value: "\(worldManager.worlds.count)")
            infoStat(title: "总大小", value: formatSize(worldManager.worlds.reduce(0) { $0 + $1.size }))
            infoStat(title: "备份", value: "\(worldManager.backups.count)")
            Spacer()
            Button {
                editor.openCreate()
            } label: {
                Label("新建世界", systemImage: "plus.circle.fill")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(controller.state == .stopped ? AppTheme.action : Color.white.opacity(0.07))
                    )
            }
            .buttonStyle(QuietButtonStyle())
            .disabled(controller.state != .stopped || worldManager.busy)
            Button {
                worldManager.refresh(controller: controller)
                settingsStore.load(controller: controller)
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
                    .font(AppTheme.label(12))
            }
            .buttonStyle(SoftButtonStyle())
            Button {
                controller.openServerFolder()
            } label: {
                Label("打开服务器文件夹", systemImage: "folder")
                    .font(AppTheme.label(12))
            }
            .buttonStyle(SoftButtonStyle())
        }
        .padding(.vertical, 4)
    }

    private func infoStat(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(AppTheme.label(11)).foregroundStyle(AppTheme.dim)
            Text(value).font(AppTheme.figures(25)).foregroundStyle(AppTheme.text).lineLimit(1)
        }
        .frame(minWidth: 62, alignment: .leading)
    }

    private func worldCard(_ world: WorldInfo) -> some View {
        let running = controller.state != .stopped || worldManager.busy
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(world.displayName)
                            .font(AppTheme.display(23)).tracking(-0.5)
                            .foregroundColor(AppTheme.text)
                        Text(world.name)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(AppTheme.dim)
                        if world.isDefault {
                            Text("默认世界")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(AppTheme.bright)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(AppTheme.bright.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        if world.meta?.hardcore == true {
                            Text("硬核")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(AppTheme.text)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(AppTheme.text.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                    Text("文件夹 \(world.name) · 版本 \(world.versionText) · 修改于 \(formatDate(world.modified)) · \(formatSize(world.size)) · \(world.fileCount) 个文件")
                        .font(.system(size: 10.5))
                        .foregroundColor(AppTheme.dim)
                }
                Spacer()
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .leading), count: 3), spacing: 10) {
                metaCell("种子", world.seedText)
                metaCell("出生点", world.spawnText)
                metaCell("默认游戏模式", world.gameModeText)
                metaCell("难度", world.difficultyText)
                metaCell("最后游玩", world.meta?.lastPlayed.map { formatDate($0) } ?? "—")
                metaCell("LevelName", world.meta?.levelName ?? "—")
            }

            HStack(spacing: 8) {
                if !world.isDefault {
                    Button {
                        worldManager.setDefaultWorld(world, controller: controller)
                    } label: {
                        Label("设为默认世界", systemImage: "star.fill")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(SoftButtonStyle(tint: AppTheme.bright))
                    .disabled(running)
                }
                Button {
                    editor.openEdit(world, controller: controller)
                } label: {
                    Label("编辑世界", systemImage: "pencil")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(SoftButtonStyle(tint: AppTheme.silver))
                .disabled(running)

                Button {
                    Task { await worldManager.backup(world: world, controller: controller) }
                } label: {
                    Label { Text("备份世界") } icon: { WorldBackupMark(side: 14) }
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(SoftButtonStyle(tint: AppTheme.silver))
                .disabled(running)

                Button {
                    worldManager.reveal(world.url)
                } label: {
                    Label("在 Finder 中显示", systemImage: "folder")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(SoftButtonStyle())

                Spacer()

                Button {
                    ui.ask(
                        title: "删除世界 \(world.name)？",
                        message: world.isDefault
                            ? "这是当前默认世界，删除后服务器下次启动会找不到它。世界文件夹会被移到废纸篓。"
                            : "世界文件夹及其中所有区块、玩家数据都会被移到废纸篓。",
                        confirm: "删除世界"
                    ) {
                        worldManager.deleteWorld(world, controller: controller)
                    }
                } label: {
                    Label("删除世界", systemImage: "trash")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(SoftButtonStyle(tint: AppTheme.text))
                .disabled(running)
            }
        }
        .sectionSpacing()
    }

    private func metaCell(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10.5)).foregroundColor(AppTheme.dim)
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(AppTheme.text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Hairline() }
    }

    private var backupsSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                WorldBackupMark(side: 21)
                Text("世界备份")
                    .font(AppTheme.label(16, bold: true))
                    .foregroundColor(AppTheme.text)
                Text("\(worldManager.backups.count)")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundColor(AppTheme.dim)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Spacer()
                Text("备份文件在 backups/worlds/")
                    .font(.system(size: 10.5))
                    .foregroundColor(AppTheme.dim)
            }
            if worldManager.backups.isEmpty {
                Text("点击「备份世界」生成第一份 zip 备份。")
                    .font(.system(size: 11.5))
                    .foregroundColor(AppTheme.dim)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 18)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(worldManager.backups.enumerated()), id: \.element.id) { index, backup in
                        backupRow(backup)
                        if index < worldManager.backups.count - 1 {
                            Hairline()
                        }
                    }
                }
            }
        }
        .sectionSpacing()
    }

    private func backupRow(_ backup: WorldBackup) -> some View {
        let running = controller.state != .stopped || worldManager.busy
        return HStack(spacing: 11) {
            WorldBackupMark(side: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(backup.title)
                    .font(backup.note.isEmpty ? AppTheme.mono(12) : AppTheme.label(13, bold: true))
                    .foregroundColor(AppTheme.text)
                    .lineLimit(1)
                    .truncationMode(backup.note.isEmpty ? .middle : .tail)
                    .help(backup.note.isEmpty ? backup.name : backup.note + "\n" + backup.name)
                Text("世界 \(backup.worldName) · \(formatSize(backup.size)) · \(formatDate(backup.modified))")
                    .font(.system(size: 10.5))
                    .foregroundColor(AppTheme.dim)
            }
            Spacer(minLength: 6)
            Button {
                editingBackup = backup
            } label: {
                Label("备注", systemImage: "square.and.pencil").font(AppTheme.label(11))
            }
            .buttonStyle(SoftButtonStyle())
            .disabled(worldManager.busy)
            .help(backup.note.isEmpty ? "添加备份备注" : "编辑备份备注")
            Button {
                worldManager.reveal(backup.url)
            } label: {
                Label("Finder", systemImage: "folder")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(SoftButtonStyle())
            Button {
                ui.ask(
                    title: "从备份恢复世界？",
                    message: "将先自动把当前 \(backup.worldName) 备份一份，然后用 \(backup.title) 覆盖它。服务器保持停止状态。",
                    confirm: "恢复世界"
                ) {
                    Task { await worldManager.restore(backup: backup, controller: controller) }
                }
            } label: {
                Label("恢复", systemImage: "arrow.uturn.backward")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(SoftButtonStyle(tint: AppTheme.bright))
            .disabled(running)
            Button {
                ui.ask(
                    title: "删除备份 \(backup.title)？",
                    message: "备份 zip 会被移到废纸篓。",
                    confirm: "删除备份"
                ) {
                    worldManager.deleteBackup(backup, controller: controller)
                }
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(SoftButtonStyle(tint: AppTheme.text))
            .disabled(worldManager.busy)
            .opacity(worldManager.busy ? 0.45 : 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - Settings

    private var settingsContent: some View {
        VStack(alignment: .leading, spacing: 16) {

            if let banner = settingsStore.banner {
                bannerView(text: banner, error: settingsStore.bannerIsError)
            }
            settingsActionBar
            serverIconCard
            ForEach(SettingsStore.groups, id: \.self) { group in
                settingsGroupCard(group)
            }
        }
    }

    // MARK: - Server icon

    private var serverIconCard: some View {
        let running = controller.state != .stopped
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "photo.on.rectangle.angled").foregroundColor(AppTheme.emphasis)
                Text("服务器图标")
                    .font(AppTheme.label(16, bold: true))
                    .foregroundColor(AppTheme.text)
                Text("server-icon.png")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(AppTheme.dim)
                Spacer()
                if let updated = iconManager.updatedAt {
                    Text("更新于 \(formatDate(updated))")
                        .font(.system(size: 10))
                        .foregroundColor(AppTheme.dim)
                }
            }

            HStack(alignment: .center, spacing: 16) {
                if let img = iconManager.preview {
                    Image(nsImage: img).resizable().interpolation(.high).frame(width: 64, height: 64)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(iconManager.hasIcon ? "已设置服务器图标" : "还没有设置服务器图标")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(iconManager.hasIcon ? AppTheme.bright : AppTheme.text)
                    Text("自动居中裁成 64×64 PNG，显示在多人游戏服务器列表里。修改后需要重启服务器才会生效。")
                        .font(.system(size: 10.5))
                        .foregroundColor(AppTheme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    if running {
                        Text("服务器运行中：请先停止服务器再修改图标")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(AppTheme.emphasis)
                    }
                }
                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 8) {
                    Button {
                        iconManager.pickImage(controller: controller)
                    } label: {
                        Label(iconManager.hasIcon ? "更换图片…" : "选择图片…", systemImage: "photo.badge.plus")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(running ? Color.white.opacity(0.08) : AppTheme.action)
                            )
                    }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(running)

                    HStack(spacing: 8) {
                        if iconManager.hasBackup {
                            Button {
                                iconManager.restoreBackup(controller: controller)
                            } label: {
                                Label("恢复上次", systemImage: "arrow.uturn.backward")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .buttonStyle(SoftButtonStyle(tint: AppTheme.silver))
                            .disabled(running)
                        }
                        Button {
                            iconManager.removeIcon(controller: controller)
                        } label: {
                            Label("移除", systemImage: "trash")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .buttonStyle(SoftButtonStyle(tint: AppTheme.text))
                        .disabled(running || !iconManager.hasIcon)
                        Button {
                            iconManager.revealInFinder(controller: controller)
                        } label: {
                            Label("在 Finder 显示", systemImage: "folder")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .buttonStyle(SoftButtonStyle())
                    }
                }
            }

            if let banner = iconManager.banner {
                HStack(spacing: 6) {
                    Image(systemName: iconManager.bannerIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    Text(banner).font(.system(size: 11, weight: .medium))
                    Spacer()
                }
                .foregroundColor(iconManager.bannerIsError ? AppTheme.text : AppTheme.bright)
            }
        }
        .sectionSpacing()
    }

    private var settingsActionBar: some View {
        let running = controller.state != .stopped
        return HStack(spacing: 10) {
            if settingsStore.dirty {
                HStack(spacing: 5) {
                    Circle().fill(AppTheme.emphasis).frame(width: 6, height: 6)
                    Text("有未保存的更改")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(AppTheme.emphasis)
                }
            } else {
                Text("server.properties")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(AppTheme.dim)
            }
            Spacer()
            Button {
                settingsStore.revert()
            } label: {
                Label("撤销更改", systemImage: "arrow.uturn.backward")
                    .font(AppTheme.label(12))
            }
            .buttonStyle(SoftButtonStyle())
            .disabled(!settingsStore.dirty || running)

            Button {
                settingsStore.reload(controller: controller)
            } label: {
                Label("重新读取", systemImage: "arrow.clockwise")
                    .font(AppTheme.label(12))
            }
            .buttonStyle(SoftButtonStyle())
            .disabled(running)

            Button {
                settingsStore.openServerProperties(controller: controller)
            } label: {
                Label("原始文件", systemImage: "doc.text")
                    .font(AppTheme.label(12))
            }
            .buttonStyle(SoftButtonStyle())

            Button {
                settingsStore.save(controller: controller)
            } label: {
                Label("保存更改", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill((settingsStore.dirty && !running) ? AppTheme.action : Color.white.opacity(0.07))
                    )
            }
            .buttonStyle(QuietButtonStyle())
            .disabled(!settingsStore.dirty || running)
        }
    }

    private func settingsGroupCard(_ group: String) -> some View {
        let fields = SettingsStore.fields(in: group)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: groupIcon(group)).foregroundColor(AppTheme.bright)
                Text(group)
                    .font(AppTheme.label(16, bold: true))
                    .foregroundColor(AppTheme.text)
                Text("\(fields.count) 项")
                    .font(.system(size: 10.5))
                    .foregroundColor(AppTheme.dim)
                Spacer()
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 285), spacing: 30, alignment: .topLeading)], alignment: .leading, spacing: 9) {
                ForEach(fields) { field in
                    settingFieldView(field)
                }
            }
        }
        .sectionSpacing()
    }

    private func groupIcon(_ group: String) -> String {
        switch group {
        case "基础": return "gearshape.fill"
        case "世界生成": return "globe.americas.fill"
        case "性能": return "speedometer"
        case "安全与访问": return "lock.shield.fill"
        case "权限与远程": return "key.fill"
        case "资源包": return "square.stack.3d.up.fill"
        default: return "slider.horizontal.3"
        }
    }

    @ViewBuilder
    private func settingFieldView(_ field: SettingField) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            switch field.kind {
            case .bool:
                HStack {
                    Text(field.label)
                        .font(AppTheme.label(12))
                        .foregroundColor(AppTheme.text)
                    Spacer(minLength: 6)
                    Toggle(field.label, isOn: settingsStore.boolBinding(field))
                        .labelsHidden()
                        .toggleStyle(CheckControl())
                        .controlSize(.small)
                }
            case .choice(let options):
                Text(field.label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(AppTheme.dim)
                ValuePicker(field.label, selection: settingsStore.stringBinding(field),
                            options: options.map { ValueOption($0, $0) }, fallback: settingsStore.stringBinding(field).wrappedValue)
                .frame(maxWidth: .infinity, alignment: .leading)
            case .password:
                Text(field.label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(AppTheme.dim)
                SecureField("", text: settingsStore.stringBinding(field))
                    .textFieldStyle(.plain)
                    .font(AppTheme.mono(11.5))
                    .foregroundColor(AppTheme.text)
                    .valueField()
            case .integer:
                Text(field.label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(AppTheme.dim)
                TextField("", text: settingsStore.stringBinding(field))
                    .textFieldStyle(.plain)
                    .font(AppTheme.mono(11.5))
                    .foregroundColor(AppTheme.text)
                    .valueField()
            case .text:
                Text(field.label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(AppTheme.dim)
                TextField("", text: settingsStore.stringBinding(field))
                    .textFieldStyle(.plain)
                    .font(AppTheme.mono(11.5))
                    .foregroundColor(AppTheme.text)
                    .valueField()
            }
            if !field.help.isEmpty {
                Text(field.help)
                    .font(.system(size: 10.5))
                    .foregroundColor(AppTheme.dim.opacity(0.88))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .disabled(controller.state != .stopped)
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

    private func emptyCard(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 26))
                .foregroundColor(AppTheme.dim.opacity(0.6))
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(AppTheme.dim)
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundColor(AppTheme.dim.opacity(0.7))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .overlay(alignment: .top) { Hairline() }
    }


    private func formatSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func formatDate(_ date: Date) -> String {
        if date == Date.distantPast { return "—" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }
}

struct WorldEditorSheet: View {
    @ObservedObject var controller: ServerController
    @ObservedObject var worldManager: WorldManager
    @ObservedObject var editor: WorldEditorUI

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 9) {
                Image(systemName: editor.isEditing ? "pencil.circle.fill" : "plus.circle.fill")
                    .font(.system(size: 18))
                    .foregroundColor(AppTheme.bright)
                VStack(alignment: .leading, spacing: 1) {
                    Text(editor.isEditing ? "编辑世界 \(editor.editingWorld?.name ?? "")" : "新建世界")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(AppTheme.text)
                    Text(editor.isEditing ? "重命名世界、修改显示名与相关服务端设置" : "会启动一次服务端生成新世界并自动保存退出")
                        .font(.system(size: 11))
                        .foregroundColor(AppTheme.dim)
                }
                Spacer()
            }
            Hairline()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    groupCard("基本信息", icon: "globe.americas.fill") {
                        fieldRow("世界文件夹名", help: "对应服务端目录下的世界文件夹，例如 world / world_skyblock") {
                            TextField("", text: $editor.folderName)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(AppTheme.text)
                                .valueField()
                        }
                        fieldRow("世界显示名 LevelName", help: editor.isEditing ? "写入 level.dat 的 LevelName，可随时改" : "显示在服务器里的世界名称，留空则与文件夹名相同") {
                            TextField("", text: $editor.displayName)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .foregroundColor(AppTheme.text)
                                .valueField()
                        }
                        if editor.isEditing {
                            if let world = editor.editingWorld {
                                HStack(spacing: 8) {
                                    infoPill("种子", world.seedText)
                                    infoPill("MC 版本", world.versionText)
                                    infoPill("出生点", world.spawnText)
                                    Spacer()
                                }
                            }
                            Text("已生成世界的种子和地形类型不可修改；如需新地形请「新建世界」。")
                                .font(.system(size: 10))
                                .foregroundColor(AppTheme.dim)
                        } else {
                            HStack(alignment: .top, spacing: 12) {
                                fieldRow("世界种子", help: "留空为随机种子；可填数字或任意字符串") {
                                    TextField("", text: $editor.seed)
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundColor(AppTheme.text)
                                        .valueField()
                                }
                                fieldRow("世界类型", help: "普通 / 超平坦 / 巨型生物群系 / 放大化") {
                                    ValuePicker("世界类型", selection: $editor.levelType, options: [
                                        ValueOption("normal", "普通 normal"), ValueOption("flat", "超平坦 flat"),
                                        ValueOption("large_biomes", "巨型生物群系 large_biomes"), ValueOption("amplified", "放大化 amplified")
                                    ])
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }

                    groupCard("世界规则与服务端设置", icon: "slider.horizontal.3") {
                        HStack(alignment: .top, spacing: 12) {
                            fieldRow("默认游戏模式", help: "") {
                                ValuePicker("默认游戏模式", selection: $editor.gameMode, options: [
                                    ValueOption("survival", "生存 survival"), ValueOption("creative", "创造 creative"),
                                    ValueOption("adventure", "冒险 adventure"), ValueOption("spectator", "旁观 spectator")
                                ]).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            fieldRow("游戏难度", help: "") {
                                ValuePicker("游戏难度", selection: $editor.difficulty, options: [
                                    ValueOption("peaceful", "和平 peaceful"), ValueOption("easy", "简单 easy"),
                                    ValueOption("normal", "普通 normal"), ValueOption("hard", "困难 hard")
                                ]).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            fieldRow("出生点保护", help: "0–1000 格") {
                                TextField("16", text: $editor.spawnProtection)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundColor(AppTheme.text)
                                    .valueField()
                            }
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 9, alignment: .leading)], alignment: .leading, spacing: 9) {
                            togglePill("允许下界", $editor.allowNether)
                            togglePill("生成结构", $editor.generateStructures)
                            togglePill("生成怪物", $editor.spawnMonsters)
                            togglePill("生成动物", $editor.spawnAnimals)
                            togglePill("生成村民 NPC", $editor.spawnNPCs)
                        }
                        Text("以上选项保存到实例的 server.properties，会影响该实例所有世界；下次启动生效。")
                            .font(.system(size: 10))
                            .foregroundColor(AppTheme.dim)
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 540)

            if let err = editor.localError {
                Text(err).font(AppTheme.label(12)).foregroundColor(AppTheme.text)
            } else if let banner = worldManager.banner, worldManager.bannerIsError {
                Text(banner).font(AppTheme.label(12)).foregroundColor(AppTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if worldManager.busy {
                    ProgressView().controlSize(.small)
                    Text(worldManager.status.isEmpty ? "正在处理…" : worldManager.status)
                        .font(.system(size: 11)).foregroundColor(AppTheme.dim)
                }
                Spacer()
                Button("取消") { editor.isPresented = false }
                    .buttonStyle(SoftButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .disabled(worldManager.busy)
                Button {
                    Task { await save() }
                } label: {
                    Text(editor.isEditing ? "保存修改" : "创建世界")
                        .font(.system(size: 12, weight: .bold))
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(worldManager.busy || editor.folderName.trimmingCharacters(in: .whitespaces).isEmpty || controller.state != .stopped)
            }
        }
        .padding(22)
        .frame(width: 660)
        .background(AppTheme.bg)
        .optionMenus()
        .preferredColorScheme(.dark)
    }

    private func groupCard<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundColor(AppTheme.bright).font(.system(size: 12))
                Text(title).font(.system(size: 12.5, weight: .bold)).foregroundColor(AppTheme.text)
            }
            content()
        }
        .sectionSpacing()
    }

    private func fieldRow<Content: View>(_ label: String, help: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 10.5, weight: .semibold)).foregroundColor(AppTheme.dim)
            content()
            if !help.isEmpty {
                Text(help).font(.system(size: 10.5)).foregroundColor(AppTheme.dim.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func togglePill(_ label: String, _ binding: Binding<Bool>) -> some View {
        HStack {
            Text(label).font(AppTheme.label(12)).foregroundColor(AppTheme.text)
            Spacer()
            Toggle(label, isOn: binding).labelsHidden().toggleStyle(CheckControl()).controlSize(.small)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
    }

    private func infoPill(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 10.5)).foregroundColor(AppTheme.dim)
            Text(value).font(.system(size: 10.5, weight: .semibold, design: .monospaced)).foregroundColor(AppTheme.text).lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func save() async {
        editor.localError = nil
        guard let spawn = Int(editor.spawnProtection), spawn >= 0, spawn <= 1000 else {
            editor.localError = "出生点保护必须是 0–1000 的整数"
            return
        }
        let ok: Bool
        if let world = editor.editingWorld {
            ok = await worldManager.updateWorld(
                world,
                folderName: editor.folderName,
                displayName: editor.displayName,
                gameMode: editor.gameMode,
                difficulty: editor.difficulty,
                allowNether: editor.allowNether,
                generateStructures: editor.generateStructures,
                spawnMonsters: editor.spawnMonsters,
                spawnAnimals: editor.spawnAnimals,
                spawnNPCs: editor.spawnNPCs,
                spawnProtection: spawn,
                controller: controller
            )
        } else {
            ok = await worldManager.createWorld(
                folderName: editor.folderName,
                displayName: editor.displayName,
                seed: editor.seed,
                levelType: editor.levelType,
                gameMode: editor.gameMode,
                difficulty: editor.difficulty,
                allowNether: editor.allowNether,
                generateStructures: editor.generateStructures,
                spawnMonsters: editor.spawnMonsters,
                spawnAnimals: editor.spawnAnimals,
                spawnNPCs: editor.spawnNPCs,
                spawnProtection: spawn,
                controller: controller
            )
        }
        if ok {
            editor.isPresented = false
        }
    }
}
