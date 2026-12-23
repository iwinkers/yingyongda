import SwiftUI
import AppKit

/// 纯 AppKit 入口：不声明任何 SwiftUI 设置场景，应用内不再有设置面板
@main
enum AppMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var engine: UpdateEngine?
    private var statusController: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "--install"), idx + 1 < args.count {
            Headless.installTest(args[idx + 1])
        }
        if args.contains("--headless-check") {
            Headless.run()
        }
        if args.contains("--headless-feeds") {
            Headless.feeds()
        }
        if args.contains("--self-check") {
            Headless.selfCheck()
        }
        if let idx = args.firstIndex(of: "--plan-uninstall"), idx + 1 < args.count {
            Headless.uninstallPlan(args[idx + 1])
        }
        if let idx = args.firstIndex(of: "--uninstall"), idx + 1 < args.count {
            Headless.uninstall(args[idx + 1])
        }
        if args.contains("--btm-list") {
            Headless.btmList()
        }
        if let idx = args.firstIndex(of: "--btm-remove"), idx + 1 < args.count {
            Headless.btmRemove(args[idx + 1])
        }
        if let idx = args.firstIndex(of: "--render-uninstall"), idx + 2 < args.count {
            let target = args[idx + 1]
            let out = args[idx + 2]
            Task { @MainActor in await PanelPreview.renderUninstall(target: target, to: out) }
            return
        }
        if let idx = args.firstIndex(of: "--render-panel"), idx + 1 < args.count {
            let out = args[idx + 1]
            Task { @MainActor in await PanelPreview.render(to: out) }
            return
        }
        if let idx = args.firstIndex(of: "--render-window"), idx + 1 < args.count {
            let out = args[idx + 1]
            let dark = args.contains("--dark")
            Task { @MainActor in await PanelPreview.renderWindow(to: out, dark: dark) }
            return
        }

        installAppMenu()

        let created = UpdateEngine()
        engine = created
        statusController = StatusItemController(engine: created)

        // 启动即做一次检测，30 分钟内不重复
        Task { @MainActor in
            await created.checkIfNeeded()
        }

        // 首次启动主动露出主窗口，之后安静待在菜单栏；--show-window 可强制露出
        let defaults = UserDefaults.standard
        if args.contains("--show-window") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainWindowController.shared.show(engine: created)
            }
        } else if !defaults.bool(forKey: "hasLaunchedBefore") {
            defaults.set(true, forKey: "hasLaunchedBefore")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainWindowController.shared.show(engine: created)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// 只保留必需的应用菜单（无「设置…」），窗口菜单提供关闭
    private func installAppMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于应用搭",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏应用搭", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出应用搭", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = mainMenu
    }
}

struct MenuBarLabel: View {
    @ObservedObject var engine: UpdateEngine

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "arrow.down.app.fill")
            if !engine.updates.isEmpty {
                Text("\(engine.updates.count)")
            }
        }
        .task { await engine.checkIfNeeded() }
    }
}

extension Color {
    init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&value)
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            opacity: 1
        )
    }
}

extension InstalledApp {
    var icon: NSImage {
        NSWorkspace.shared.icon(forFile: path.path)
    }
}

struct ChannelBadge: View {
    let channel: UpdateChannel

    var body: some View {
        Text(channel.rawValue)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(hex: channel.badgeColorHex).opacity(0.16))
            .foregroundStyle(Color(hex: channel.badgeColorHex))
            .clipShape(Capsule())
    }
}

struct AppIconView: View {
    let app: InstalledApp
    var size: CGFloat = 34

    var body: some View {
        Image(nsImage: app.icon)
            .resizable()
            .frame(width: size, height: size)
    }
}

extension Notification.Name {
    static let radarShowLogs = Notification.Name("radarShowLogs")
}
