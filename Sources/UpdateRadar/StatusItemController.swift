import AppKit
import SwiftUI
import Combine

/// 菜单栏图标：左键弹面板，右键弹菜单（检查更新 / 自动更新 / 显示版本号）
@MainActor
final class StatusItemController: NSObject {
    private let engine: UpdateEngine
    private let statusItem: NSStatusItem
    private var popover: NSPopover?
    private var cancellables = Set<AnyCancellable>()

    private let showVersionKey = "showVersionInBar"

    private var showVersion: Bool {
        get { UserDefaults.standard.bool(forKey: showVersionKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: showVersionKey)
            updateTitle()
        }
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
    }

    // MARK: - 图标标题

    private func updateTitle() {
        guard let button = statusItem.button else { return }
        if showVersion {
            button.title = " v\(appVersion)"
        } else {
            let n = engine.updates.count
            button.title = n > 0 ? " \(n)" : ""
        }
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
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

        let checking = engine.phase.isRunning
        let checkItem = NSMenuItem(title: checking ? "正在检查…" : "检查更新",
                                   action: #selector(checkNow), keyEquivalent: "")
        checkItem.target = self
        checkItem.isEnabled = !checking
        checkItem.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        menu.addItem(checkItem)

        let n = engine.autoInstallableCount
        let busy = engine.installs.values.contains { !$0.finished }
        let autoItem = NSMenuItem(title: n > 0 ? "自动更新（\(n) 个）" : "自动更新（无可用）",
                                  action: #selector(autoUpdate), keyEquivalent: "")
        autoItem.target = self
        autoItem.isEnabled = n > 0 && !busy && !checking
        autoItem.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
        menu.addItem(autoItem)

        let verItem = NSMenuItem(title: "显示版本号", action: #selector(toggleVersion), keyEquivalent: "")
        verItem.target = self
        verItem.state = showVersion ? .on : .off
        verItem.image = NSImage(systemSymbolName: "number", accessibilityDescription: nil)
        menu.addItem(verItem)

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "打开主窗口", action: #selector(openMain), keyEquivalent: "o")
        openItem.target = self
        menu.addItem(openItem)

        let logItem = NSMenuItem(title: "更新日志…", action: #selector(showLogs), keyEquivalent: "l")
        logItem.target = self
        menu.addItem(logItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出应用搭", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        // 交给系统按图标位置弹出菜单（比手算 popUp 坐标稳）
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func checkNow() {
        Task { await engine.checkAll() }
    }

    @objc private func autoUpdate() {
        Task { await engine.installAll() }
    }

    @objc private func toggleVersion() {
        showVersion.toggle()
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

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
