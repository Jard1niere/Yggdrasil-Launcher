import Foundation
import Combine
import AppKit
import UniformTypeIdentifiers

@MainActor
final class ServerIconManager: ObservableObject {
    @Published var hasIcon = false
    @Published var hasBackup = false
    @Published var preview: NSImage? = nil
    @Published var updatedAt: Date? = nil
    @Published var banner: String? = nil
    @Published var bannerIsError = false

    private var currentDir: URL? = nil

    func refresh(controller: ServerController) {
        currentDir = controller.serverDir
        let dir = controller.serverDir
        let url = dir.appendingPathComponent("server-icon.png")
        let bak = dir.appendingPathComponent("server-icon.png.bak")
        hasBackup = FileManager.default.fileExists(atPath: bak.path)
        if let data = try? Data(contentsOf: url), let img = NSImage(data: data) {
            hasIcon = true
            preview = img
            updatedAt = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
        } else {
            hasIcon = false
            preview = nil
            updatedAt = nil
        }
    }

    /// 打开系统选图面板，选择后自动裁成 64×64 PNG 并写入 server-icon.png
    func pickImage(controller: ServerController) {
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再修改图标（改完重启后生效）", error: true)
            return
        }
        let panel = NSOpenPanel()
        panel.title = "选择服务器图标图片（自动裁成 64×64 PNG）"
        panel.message = "支持 PNG / JPG / HEIC / GIF 等图片，会自动居中裁成正方形并缩到 64×64"
        panel.prompt = "设为服务器图标"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            setIcon(from: url, controller: controller)
        }
    }

    /// 从指定图片文件生成图标（测试/拖拽也可复用）
    func setIcon(from source: URL, controller: ServerController) {
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再修改图标", error: true)
            return
        }
        guard let img = NSImage(contentsOf: source) else {
            setBanner("无法读取图片：\(source.lastPathComponent)", error: true)
            return
        }
        guard let png = Self.renderIconPNG(from: img, size: 64) else {
            setBanner("图片处理失败，换一张试试", error: true)
            return
        }
        guard png.count <= 1_000_000 else {
            setBanner("生成的文件过大，换一张简单点的图片", error: true)
            return
        }
        let dir = controller.serverDir
        let dst = dir.appendingPathComponent("server-icon.png")
        let bak = dir.appendingPathComponent("server-icon.png.bak")
        do {
            if FileManager.default.fileExists(atPath: dst.path) {
                try? FileManager.default.removeItem(at: bak)
                try? FileManager.default.copyItem(at: dst, to: bak)
            }
            try png.write(to: dst, options: .atomic)
            refresh(controller: controller)
            setBanner("图标已保存（64×64 PNG）· 重启服务器后生效", error: false)
        } catch {
            setBanner("保存失败：\(error.localizedDescription)", error: true)
        }
    }

    /// 把任意图片居中裁成正方形、缩到 64×64 输出 PNG
    static func renderIconPNG(from image: NSImage, size: Int = 64) -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: size, height: size)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high

        let src = image.size
        guard src.width > 0, src.height > 0 else { return nil }
        let side = min(src.width, src.height)
        let srcRect = NSRect(
            x: (src.width - side) / 2,
            y: (src.height - side) / 2,
            width: side, height: side
        )
        image.draw(
            in: NSRect(x: 0, y: 0, width: size, height: size),
            from: srcRect,
            operation: .copy,
            fraction: 1.0,
            respectFlipped: false,
            hints: [.interpolation: NSImageInterpolation.high.rawValue]
        )
        return rep.representation(using: .png, properties: [:])
    }

    /// 移除服务器图标
    func removeIcon(controller: ServerController) {
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再移除图标", error: true)
            return
        }
        let dir = controller.serverDir
        let dst = dir.appendingPathComponent("server-icon.png")
        if FileManager.default.fileExists(atPath: dst.path) {
            try? FileManager.default.removeItem(at: dst)
        }
        refresh(controller: controller)
        setBanner("已移除服务器图标 · 重启服务器后生效", error: false)
    }

    /// 恢复上一次的图标（server-icon.png.bak）
    func restoreBackup(controller: ServerController) {
        guard controller.state == .stopped else {
            setBanner("请先停止服务器，再恢复图标", error: true)
            return
        }
        let dir = controller.serverDir
        let dst = dir.appendingPathComponent("server-icon.png")
        let bak = dir.appendingPathComponent("server-icon.png.bak")
        guard FileManager.default.fileExists(atPath: bak.path) else {
            setBanner("没有可恢复的上一个图标", error: true)
            return
        }
        do {
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.copyItem(at: bak, to: dst)
            refresh(controller: controller)
            setBanner("已恢复上一个图标 · 重启服务器后生效", error: false)
        } catch {
            setBanner("恢复失败：\(error.localizedDescription)", error: true)
        }
    }

    func revealInFinder(controller: ServerController) {
        let dir = controller.serverDir
        let dst = dir.appendingPathComponent("server-icon.png")
        if FileManager.default.fileExists(atPath: dst.path) {
            NSWorkspace.shared.activateFileViewerSelecting([dst])
        } else {
            NSWorkspace.shared.open(dir)
        }
    }

    private func setBanner(_ text: String, error: Bool) {
        banner = text
        bannerIsError = error
        let txt = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            if self?.banner == txt { self?.banner = nil }
        }
    }
}
