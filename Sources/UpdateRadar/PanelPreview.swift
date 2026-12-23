import SwiftUI
import AppKit

/// 调试用：把菜单栏面板离屏渲染成 PNG，方便在无法操作界面的环境里核对排版
/// 用法：UpdateRadar --render-panel /tmp/panel.png
enum PanelPreview {
    @MainActor
    static func render(to path: String) async {
        let engine = UpdateEngine()
        await engine.checkAll()

        let host = NSHostingView(rootView: MenuBarPanel(engine: engine))
        let fitting = host.fittingSize
        host.frame = NSRect(x: 0, y: 0, width: max(fitting.width, 320), height: max(fitting.height, 160))
        host.layoutSubtreeIfNeeded()

        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            print("render failed: no bitmap rep")
            NSApp.terminate(nil)
            return
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
            print("rendered \(Int(host.bounds.width))x\(Int(host.bounds.height)) -> \(path)")
        }
        NSApp.terminate(nil)
    }

    /// 调试用：把主窗口离屏渲染成 PNG
    /// 用法：UpdateRadar --render-window /tmp/window.png
    @MainActor
    static func renderWindow(to path: String, dark: Bool = false) async {
        if dark { NSApp.appearance = NSAppearance(named: .darkAqua) }
        let engine = UpdateEngine()
        await engine.checkAll()

        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 700),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.contentViewController = NSHostingController(rootView: MainWindow(engine: engine))
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.setFrameOrigin(NSPoint(x: 4000, y: 4000))
        w.orderFront(nil)

        try? await Task.sleep(nanoseconds: 2_500_000_000)

        guard let view = w.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            print("render failed: no content view")
            NSApp.terminate(nil)
            return
        }
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
            print("rendered \(Int(view.bounds.width))x\(Int(view.bounds.height)) -> \(path)")
        }
        NSApp.terminate(nil)
    }
}