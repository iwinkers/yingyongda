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
        app.setActivationPolicy(.regular)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var engine: UpdateEngine?
    private var autoTimer: Timer?
    private var appCheckTimer: Timer?
    private var selfChecking = false

    private var autoUpdateSelf: Bool {
        get { UserDefaults.standard.bool(forKey: "autoUpdateSelf") }
        set { UserDefaults.standard.set(newValue, forKey: "autoUpdateSelf") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--help") || args.contains("-h") {
            print("""
            应用搭 命令行

            常用
              --list-apps                     列出扫描到的应用
              --headless-check                跑一遍更新检查并打印结果
              --health                        跑一遍应用体检
              --developers                    列出开发者
              --self-check / --self-update    检查 / 执行自身更新

            体检与清理
              --clean <路径>                   清理指定缓存目录
              --btm-list                      列出后台项目
              --plan-uninstall <片段>          预览卸载计划
              --uninstall <片段>               卸载应用

            调试与验收
              --render-window <png> [--filter updates|latest|uninstall|orphans|junk|space|health|installers|duplicates] [--dark]
              --render-settings <png>
              --render-uninstall <png> <片段>
              --install <片段>                 安装 / 更新指定应用
              --probe-size <片段> / --probe-date <片段>
            """)
            exit(0)
        }
        if let idx = args.firstIndex(of: "--install"), idx + 1 < args.count {
            Headless.installTest(args[idx + 1])
        }
        if args.contains("--list-apps") {
            Headless.listApps()
        }
        if args.contains("--headless-check") {
            Headless.run()
        }
        if args.contains("--developers") {
            Headless.developers()
        }
        if let idx = args.firstIndex(of: "--probe-size"), idx + 1 < args.count {
            Headless.probeSize(args[idx + 1])
        }
        if let idx = args.firstIndex(of: "--probe-date"), idx + 1 < args.count {
            Headless.probeDate(args[idx + 1])
        }
        if let idx = args.firstIndex(of: "--auto-test"), idx + 1 < args.count {
            Headless.autoTest(args[idx + 1])
        }
        if args.contains("--headless-feeds") {
            Headless.feeds()
        }
        if let idx = args.firstIndex(of: "--render-settings"), idx + 1 < args.count {
            let out = args[idx + 1]
            Task { @MainActor in await PanelPreview.renderSettings(to: out) }
        }
        if args.contains("--self-check") {
            Headless.selfCheck()
        }
        if args.contains("--self-update") {
            Headless.selfUpdate()
        }
        if let idx = args.firstIndex(of: "--plan-uninstall"), idx + 1 < args.count {
            Headless.uninstallPlan(args[idx + 1])
        }
        if let idx = args.firstIndex(of: "--uninstall"), idx + 1 < args.count {
            Headless.uninstall(args[idx + 1])
        }
        if let idx = args.firstIndex(of: "--clean"), idx + 1 < args.count {
            Headless.clean(args[idx + 1])
        }
        if args.contains("--health") {
            Headless.health()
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
        if let idx = args.firstIndex(of: "--render-window"), idx + 1 < args.count {
            let out = args[idx + 1]
            let dark = args.contains("--dark")
            Task { @MainActor in await PanelPreview.renderWindow(to: out, dark: dark) }
            return
        }

        Notifier.shared.bootstrap()

        // 开机 20 秒后后台把体检的体积缓存算热（体积要遍历几十万个文件，先算好，
        // 用户点「应用体检」时就不用等那 10 秒）。已经算过的包会直接命中缓存，几乎不花时间。
        Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 20 * 1_000_000_000)
            let apps = AppScanner.scan()
            HealthChecker.warmSizes(apps.map { $0.path.path })
        }
        NotificationCenter.default.addObserver(forName: .radarOpenUpdates, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, let engine = self.engine else { return }
                MainWindow.pendingFilter = .updates
                NSApp.activate(ignoringOtherApps: true)
                MainWindowController.shared.show(engine: engine)
                MainWindow.pendingFilter = nil
            }
        }

        installAppMenu()

        let created = UpdateEngine()
        engine = created

        // 启动即做一次检测，30 分钟内不重复
        Task { @MainActor in
            await created.checkIfNeeded()
        }

        scheduleSelfUpdateTimer()
        scheduleAutoCheckTimer()

        // 普通窗口应用：启动即露出主窗口
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NSApp.activate(ignoringOtherApps: true)
            MainWindowController.shared.show(engine: created)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    // MARK: - 应用搭自身更新（后台静默，不再有菜单栏入口）

    /// 每 6 小时静默检查一次；勾选自动更新时启动 30 秒后先跑一轮
    private func scheduleSelfUpdateTimer() {
        let timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.runAutoSelfUpdate() }
        }
        timer.tolerance = 600
        autoTimer = timer
        if autoUpdateSelf {
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                self?.runAutoSelfUpdate()
            }
        }
    }

    /// 开了自动更新时，每 3 小时重新扫一轮（扫完 checkAll 内部会接着自动装）
    private func scheduleAutoCheckTimer() {
        let timer = Timer.scheduledTimer(withTimeInterval: 3 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let engine = self.engine, engine.autoUpdateApps else { return }
                await engine.checkAll()
            }
        }
        timer.tolerance = 300
        appCheckTimer = timer
    }

    private func runAutoSelfUpdate() {
        guard autoUpdateSelf, !selfChecking else { return }
        selfChecking = true
        Task { @MainActor in
            let result = await SelfUpdate.check()
            selfChecking = false
            guard case .newer(_, let hasPackage) = result, hasPackage,
                  let info = SelfUpdate.pendingRelease else { return }
            engine?.appendLog("应用搭发现新版本，自动更新")
            do {
                try await SelfUpdate.install(info) { [weak self] phase in
                    self?.engine?.appendLog("应用搭自更新：\(phase)")
                }
                NSApp.terminate(nil)
            } catch {
                engine?.appendLog("应用搭自更新失败：\(error.localizedDescription)")
            }
        }
    }

    @objc private func resetSidebarOrderFromMenu(_ sender: Any?) {
        UserDefaults.standard.set("updates,latest,uninstall", forKey: "sidebarOrder")
    }

    @objc private func openSettingsFromMenu(_ sender: Any?) {
        SettingsWindowController.shared.show(engine: engine)
    }

    @objc private func focusSearchFromMenu(_ sender: Any?) {
        NotificationCenter.default.post(name: .focusAppSearch, object: nil)
    }

    @objc private func recheckFromMenu(_ sender: Any?) {
        guard let engine else { return }
        Task { @MainActor in await engine.checkAll() }
    }

    @objc private func toggleSidebarFromMenu(_ sender: Any?) {
        NotificationCenter.default.post(name: .radarToggleSidebar, object: nil)
    }

    /// 应用菜单：关于 / 设置… / 隐藏 / 退出（「自动更新应用」只在设置面板里开关）
    private func installAppMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于应用搭",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        appMenu.addItem(.separator())
        let checkItem = NSMenuItem(title: "重新检查应用更新",
                                   action: #selector(recheckFromMenu(_:)),
                                   keyEquivalent: "r")
        checkItem.target = self
        appMenu.addItem(checkItem)
        let settingsItem = NSMenuItem(title: "设置…",
                                      action: #selector(openSettingsFromMenu(_:)),
                                      keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏应用搭", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出应用搭", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let viewMenuItem = NSMenuItem()
        mainMenu.addItem(viewMenuItem)
        let viewMenu = NSMenu(title: "显示")
        let toggleSidebar = NSMenuItem(title: "隐藏/显示侧边栏",
                                       action: #selector(toggleSidebarFromMenu(_:)),
                                       keyEquivalent: "s")
        toggleSidebar.keyEquivalentModifierMask = [.command, .control]
        toggleSidebar.target = self
        viewMenu.addItem(toggleSidebar)
        let searchItem = NSMenuItem(title: "搜索应用",
                                    action: #selector(focusSearchFromMenu(_:)),
                                    keyEquivalent: "f")
        searchItem.target = self
        viewMenu.addItem(searchItem)
        let resetOrder = NSMenuItem(title: "侧边栏恢复默认顺序",
                                    action: #selector(resetSidebarOrderFromMenu(_:)),
                                    keyEquivalent: "")
        resetOrder.target = self
        viewMenu.addItem(resetOrder)
        viewMenuItem.submenu = viewMenu

        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = mainMenu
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
    /// 图标按「包路径 + 版本」缓存：列表滚动时 body 会反复取值，每次都问 NSWorkspace 会拖慢滚动；
    /// 带上版本号，应用更新换了图标后也能自动失效
    var icon: NSImage {
        AppIconCache.image(for: path, version: version)
    }
}

enum AppIconCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 300
        return c
    }()

    static func image(for url: URL, version: String = "") -> NSImage {
        let key = "\(url.path)|\(version)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(img, forKey: key)
        return img
    }

    static func clear() { cache.removeAllObjects() }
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
    static let radarToggleSidebar = Notification.Name("radarToggleSidebar")
}
