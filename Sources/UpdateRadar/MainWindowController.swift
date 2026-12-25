import AppKit
import SwiftUI

/// 非活动窗口被第一次点击时，让点击直接落到控件上，而不是只用来激活窗口
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 主窗口用 AppKit 显式管理：菜单栏型应用（LSUIElement）下 SwiftUI 的 Window 场景不可靠
final class MainWindowController: NSObject, NSWindowDelegate {
    static let shared = MainWindowController()
    private var window: NSWindow?

    /// 窗口大小与位置存在 UserDefaults 里的键名
    private static let frameAutosaveName = "MainWindowFrame"

    /// 自己显式存一份（AppKit 自带的 autosave 在关闭/退出时不一定来得及写盘）
    private static let frameKey = "mainWindowFrame"

    private static func savedFrameRect() -> NSRect? {
        guard let s = UserDefaults.standard.string(forKey: frameKey) else { return nil }
        let r = NSRectFromString(s)
        return (r.width > 200 && r.height > 200) ? r : nil
    }

    /// 还原出来的位置是否仍落在某块屏幕上（拔掉外接屏后不至于跑到看不见的地方）
    private static func frameIsOnScreen(_ frame: NSRect) -> Bool {
        let probe = NSRect(x: frame.minX + 40, y: frame.maxY - 40, width: 120, height: 40)
        return NSScreen.screens.contains { $0.visibleFrame.intersects(probe) }
    }

    private func trace(_ message: String) {
        let line = "[\(Date().formatted(date: .omitted, time: .standard))] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let url = URL(fileURLWithPath: "/tmp/radar-window.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    func show(engine: UpdateEngine) {
        // 菜单栏应用默认是 accessory，activate 不会真正抢到焦点，窗口会是灰的
        // 打开窗口时临时切成 regular，关闭后再切回去
        NSApp.setActivationPolicy(.regular)

        if let existing = window {
            trace("show() 复用窗口 visible=\(existing.isVisible) frame=\(existing.frame)")
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            existing.orderFrontRegardless()
            trace("复用后 visible=\(existing.isVisible)")
            return
        }

        trace("show() 新建窗口")
        let hosting = NSHostingController(rootView: MainWindow(engine: engine))
        let w = NSWindow(contentViewController: hosting)
        w.title = ""
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.titleVisibility = .visible
        w.titlebarAppearsTransparent = true
        w.toolbarStyle = .unified
        // 常驻系统原生工具栏：标题栏高度恒定，红绿灯位置固定，同时提供系统原生的侧边栏开关
        let toolbar = NSToolbar(identifier: "MainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        w.toolbar = toolbar
        w.setContentSize(NSSize(width: 1040, height: 700))
        w.minSize = NSSize(width: 920, height: 580)
        // 记住上次关闭时的窗口大小与位置；没有可用记录时才用默认尺寸并居中
        let restored = w.setFrameUsingName(Self.frameAutosaveName)
        w.setFrameAutosaveName(Self.frameAutosaveName)
        if let saved = Self.savedFrameRect(),
           saved.width >= w.minSize.width, saved.height >= w.minSize.height,
           Self.frameIsOnScreen(saved) {
            w.setFrame(saved, display: true)
        }
        if !restored || w.frame.width < w.minSize.width || w.frame.height < w.minSize.height || !Self.frameIsOnScreen(w.frame) {
            w.setContentSize(NSSize(width: 1040, height: 700))
            w.center()
        }
        w.isReleasedWhenClosed = false
        w.isOpaque = true
        w.backgroundColor = .windowBackgroundColor
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        w.delegate = self
        window = w
        trace("已创建 frame=\(w.frame)")

        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
        // 启动即弹出的窗口常常拿不到 key，导致第一次点击只激活窗口、点不到按钮
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKey()
        }
        trace("orderFront 后 visible=\(w.isVisible) frame=\(w.frame) screen=\(w.screen.map { "\($0.frame)" } ?? "nil")")
    }

    func windowWillClose(_ notification: Notification) {
        trace("windowWillClose")
        if let w = window {
            UserDefaults.standard.set(NSStringFromRect(w.frame), forKey: Self.frameKey)
            UserDefaults.standard.synchronize()
        }
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }
}


// MARK: - 系统原生工具栏

extension MainWindowController: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .flexibleSpace]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar,
                 itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard itemIdentifier == .toggleSidebar else { return nil }
        let item = NSToolbarItem(itemIdentifier: .toggleSidebar)
        item.label = "侧边栏"
        item.paletteLabel = "侧边栏"
        item.toolTip = "隐藏或显示侧边栏"
        let button = NSButton(
            image: NSImage(systemSymbolName: "sidebar.leading", accessibilityDescription: "侧边栏")!,
            target: self,
            action: #selector(toggleSidebarFromToolbar(_:))
        )
        button.bezelStyle = .toolbar
        item.view = button
        return item
    }

    @objc private func toggleSidebarFromToolbar(_ sender: Any?) {
        NotificationCenter.default.post(name: .radarToggleSidebar, object: nil)
    }
}
