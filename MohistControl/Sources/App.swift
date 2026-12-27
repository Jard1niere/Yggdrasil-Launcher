import SwiftUI
import AppKit

@main
struct YggdrasilApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var controller = ServerController.shared
    @StateObject private var versionManager = VersionManager()

    var body: some Scene {
        WindowGroup("Yggdrasil") {
            ContentView(controller: controller, versionManager: versionManager)
                .frame(minWidth: 1080, minHeight: 680)
                .sheet(isPresented: $controller.showEulaSheet) {
                    EulaSheet(controller: controller)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandMenu("服务器") {
                Button("启动服务器") { controller.start() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Button("停止服务器") { controller.stop() }
                    .keyboardShortcut("x", modifiers: [.command, .shift])
                Button("重启服务器") { controller.restart() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Divider()
                Button("清空控制台日志") { controller.clearLogs() }
                Button("打开服务器文件夹") { controller.openServerFolder() }
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = ServerController.shared
    }
}
