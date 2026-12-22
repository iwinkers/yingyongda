import AppKit
import SwiftUI
import Combine

/// 菜单栏图标：左键弹面板，右键弹菜单（应用搭自身的检查更新 / 自动更新，以及全部应用扫描）
@MainActor
final class StatusItemController: NSObject {
    private let engine: UpdateEngine
    private let statusItem: NSStatusItem
    private var popover: NSPopover?
    private var cancellables = Set<AnyCancellable>()
    private var selfChecking = false
    private var autoTimer: Timer?

    /// 应用搭自身是否自动更新（右键菜单可勾选，持久化在 UserDefaults）
    private var autoUpdateSelf: Bool {
        get { UserDefaults.standard.bool(forKey: "autoUpdateSelf") }
        set { UserDefaults.standard.set(newValue, forKey: "autoUpdateSelf") }
    }

    var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
    }

    init(engine: UpdateEngine) {
        self.engine = engine
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        if let button = statusItem.button {
            let icon = NSImage(systemSymbolName: "arrow.down.app.fill", accessibilityDescription: "应用搭")
            icon?.isTemplate = true
            button.image = icon
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(handleClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "应用搭"
        }

        engine.$updates
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateTitle() }
            .store(in: &cancellables)
        engine.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateTitle() }
            .store(in: &cancellables)

        updateTitle()
        scheduleSelfUpdateTimer()
    }

    // MARK: - 自动更新调度

    /// 每 6 小时静默检查一次；勾选自动更新时启动 30 秒后先跑一轮，发现新版直接替换重启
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

    private func runAutoSelfUpdate() {
        guard autoUpdateSelf, !selfChecking else { return }
        selfChecking = true
        Task { @MainActor in
            let result = await SelfUpdate.check()
            selfChecking = false
            guard case .newer = result else { return }
            if case .newer(_, let hasPackage) = result, hasPackage {
                engine.appendLog("应用搭发现新版本，自动更新")
                performSelfUpdate()
            } else {
                engine.appendLog("应用搭有新版本，但发布未附 zip 安装包")
            }
        }
    }

    // MARK: - 图标标题

    private func updateTitle() {
        guard let button = statusItem.button else { return }
        let n = engine.updates.count
        button.title = n > 0 ? " \(n)" : ""
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        button.toolTip = "应用搭 v\(appVersion)"
    }

    // MARK: - 点击

    @objc private func handleClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRight = event?.type == .rightMouseUp
            || event?.modifierFlags.contains(.control) == true
        if isRight {
            showMenu()
        } else {
            togglePopover(sender)
        }
    }

    private func togglePopover(_ sender: NSStatusBarButton) {
        if let pop = popover, pop.isShown {
            pop.performClose(nil)
            return
        }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = false
        pop.contentViewController = NSHostingController(rootView: MenuBarPanel(engine: engine))
        // 先激活 App 再显示，否则 transient 面板会因为激活变化立刻自动关闭
        NSApp.activate(ignoringOtherApps: true)
        pop.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        popover = pop
        logPanel("popover shown=\(pop.isShown)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.logPanel("after 0.4s shown=\(self.popover?.isShown ?? false)")
        }
    }

    private func logPanel(_ text: String) {
        let line = "[\(Date().formatted(date: .omitted, time: .standard))] \(text)\n"
        if let data = line.data(using: .utf8) {
            let url = URL(fileURLWithPath: "/tmp/radar-panel.log")
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    // MARK: - 右键菜单

    private func showMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false

        // 首行直接显示当前版本，不做开关
        let versionItem = NSMenuItem(title: "应用搭 \(appVersion)", action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        versionItem.image = NSImage(systemSymbolName: "app.badge", accessibilityDescription: nil)
        menu.addItem(versionItem)

        menu.addItem(.separator())

        // 以下两项针对应用搭自身
        let selfCheckItem = NSMenuItem(title: selfChecking ? "正在检查应用搭更新…" : "检查应用搭更新",
                                       action: #selector(checkSelf), keyEquivalent: "")
        selfCheckItem.target = self
        selfCheckItem.isEnabled = !selfChecking
        selfCheckItem.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
        menu.addItem(selfCheckItem)

        let selfUpdateItem = NSMenuItem(title: "自动更新应用搭",
                                        action: #selector(toggleAutoUpdateSelf), keyEquivalent: "")
        selfUpdateItem.target = self
        selfUpdateItem.state = autoUpdateSelf ? .on : .off
        selfUpdateItem.image = NSImage(systemSymbolName: "arrow.down.app", accessibilityDescription: nil)
        menu.addItem(selfUpdateItem)

        menu.addItem(.separator())

        // 全部已安装应用的扫描与更新
        let checking = engine.phase.isRunning
        let n = engine.autoInstallableCount
        let busy = engine.installs.values.contains { !$0.finished }

        let scanItem = NSMenuItem(title: checking ? "正在检查已装应用…" : "检查所有应用",
                                  action: #selector(checkNow), keyEquivalent: "")
        scanItem.target = self
        scanItem.isEnabled = !checking
        scanItem.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        menu.addItem(scanItem)

        let autoItem = NSMenuItem(title: n > 0 ? "更新所有应用（\(n) 个可用）" : "更新所有应用（无可用）",
                                  action: #selector(autoUpdate), keyEquivalent: "")
        autoItem.target = self
        autoItem.isEnabled = n > 0 && !busy && !checking
        autoItem.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
        menu.addItem(autoItem)

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "打开主窗口", action: #selector(openMain), keyEquivalent: "o")
        openItem.target = self
        menu.addItem(openItem)

        let logItem = NSMenuItem(title: "更新日志…", action: #selector(showLogs), keyEquivalent: "l")
        logItem.target = self
        menu.addItem(logItem)

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出应用搭", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        // 交给系统按图标位置弹出菜单（比手算 popUp 坐标稳）
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    // MARK: - 应用搭自身更新

    @objc private func checkSelf() {
        guard !selfChecking else { return }
        selfChecking = true
        Task { @MainActor in
            let result = await SelfUpdate.check()
            selfChecking = false
            switch result {
            case .newer(let version, let hasPackage) where hasPackage:
                if autoUpdateSelf {
                    engine.appendLog("应用搭 \(version) 可用，按「自动更新」设置直接更新")
                    performSelfUpdate()
                    return
                }
                let alert = NSAlert()
                alert.messageText = "应用搭 \(version) 可用"
                alert.informativeText = "当前版本 \(appVersion)。是否立即更新？更新完成后应用搭会自动重启。"
                alert.addButton(withTitle: "立即更新")
                alert.addButton(withTitle: "稍后")
                present(alert) { response in
                    if response == .alertFirstButtonReturn {
                        self.performSelfUpdate()
                    }
                }
            case .newer(let version, _):
                let alert = NSAlert()
                alert.messageText = "应用搭 \(version) 可用"
                alert.informativeText = "该版本未提供 zip 安装包，请在发布页手动下载。"
                alert.addButton(withTitle: "打开发布页")
                alert.addButton(withTitle: "好")
                present(alert) { response in
                    if response == .alertFirstButtonReturn,
                       let page = SelfUpdate.pendingRelease?.pageURL,
                       let url = URL(string: page) {
                        NSWorkspace.shared.open(url)
                    }
                }
            default:
                let alert = NSAlert()
                alert.messageText = "检查应用搭更新"
                alert.informativeText = result.message
                alert.addButton(withTitle: "好")
                present(alert)
            }
        }
    }

    @objc private func toggleAutoUpdateSelf() {
        autoUpdateSelf.toggle()
        engine.appendLog("应用搭自动更新：\(autoUpdateSelf ? "已开启" : "已关闭")")
        if autoUpdateSelf {
            runAutoSelfUpdate()
        }
    }

    private func performSelfUpdate() {
        guard let info = SelfUpdate.pendingRelease else { return }
        selfChecking = true
        popover?.performClose(nil)
        Task { @MainActor in
            do {
                try await SelfUpdate.install(info) { phase in
                    self.engine.appendLog("应用搭自更新：\(phase)")
                }
                NSApp.terminate(nil)
            } catch {
                selfChecking = false
                let alert = NSAlert()
                alert.messageText = "应用搭更新失败"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "好")
                present(alert)
            }
        }
    }

    private func present(_ alert: NSAlert, completion: ((NSApplication.ModalResponse) -> Void)? = nil) {
        // 菜单刚收起时立刻弹窗会抢不到焦点，延后一拍再弹
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            let response = alert.runModal()
            completion?(response)
        }
    }

    @objc private func checkNow() {
        Task { await engine.checkAll() }
    }

    @objc private func autoUpdate() {
        Task { await engine.installAll() }
    }

    @objc private func openMain() {
        popover?.performClose(nil)
        MainWindowController.shared.show(engine: engine)
    }

    @objc private func showLogs() {
        popover?.performClose(nil)
        MainWindowController.shared.show(engine: engine)
        NotificationCenter.default.post(name: .radarShowLogs, object: nil)
    }

    @objc private func openSettings() {
        popover?.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        // SwiftUI 的 Settings 场景在不同系统版本上对应不同 selector
        if !NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
