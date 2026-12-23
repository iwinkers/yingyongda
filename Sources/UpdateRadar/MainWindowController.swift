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
        w.title = "应用搭"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.titleVisibility = .visible
        w.titlebarAppearsTransparent = true
        w.toolbarStyle = .unified
        w.setContentSize(NSSize(width: 1040, height: 700))
        w.minSize = NSSize(width: 920, height: 580)
        w.center()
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
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }
}
