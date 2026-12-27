import SwiftUI
import AppKit

/// 调试用：离屏渲染确认面板成 PNG，方便核对排版
enum PanelPreview {
    /// 调试用：把卸载确认面板离屏渲染成 PNG
    /// 用法：UpdateRadar --render-uninstall <应用名或 bundle id> /tmp/uninstall.png
    @MainActor
    static func renderUninstall(target: String, to path: String) async {
        let engines = UpdateEngine()
        let apps = AppScanner.scan()
        guard let app = apps.first(where: {
            $0.bundleId.caseInsensitiveCompare(target) == .orderedSame
                || $0.name.localizedCaseInsensitiveContains(target)
        }) else {
            print("no app matched: \(target)")
            NSApp.terminate(nil)
            return
        }
        let plan = Uninstaller.plan(for: app)
        let host = NSHostingView(rootView: UninstallSheet(app: app, engine: engines, initialItems: plan))
        host.frame = NSRect(x: 0, y: 0, width: 680, height: 580)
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

    /// 调试用：把设置窗口渲染成 PNG
    /// 用法：UpdateRadar --render-settings /tmp/settings.png
    @MainActor
    static func renderSettings(to path: String) async {
        if ProcessInfo.processInfo.environment["RENDER_DARK"] == "1" {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        let host = NSHostingView(rootView: SettingsView(engine: UpdateEngine()))
        // 透明底上白字看不见：铺窗口底色，截图才和真窗口一致
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let fit = host.fittingSize
        host.frame = NSRect(x: 0, y: 0, width: 560, height: max(fit.height, 150))
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(nanoseconds: 600_000_000)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            print("render failed: no bitmap rep")
            NSApp.terminate(nil)
            return
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
            print("rendered settings \(path)")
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

        // 调试用：RENDER_SELECT=2 预勾选前两个可更新项，方便看多选更新条
        if let n = Int(ProcessInfo.processInfo.environment["RENDER_SELECT"] ?? ""), n > 0 {
            engine.selected = Set(engine.updates.filter { $0.canAutoInstall }.prefix(n).map(\.id))
        }

        let rw = CGFloat(Double(ProcessInfo.processInfo.environment["RENDER_W"] ?? "") ?? 1360)
        let rh = CGFloat(Double(ProcessInfo.processInfo.environment["RENDER_H"] ?? "") ?? 760)
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: rw, height: rh),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.contentViewController = NSHostingController(rootView: MainWindow(engine: engine))
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.setFrame(NSRect(x: 0, y: 0, width: rw, height: rh), display: true)
        WindowAppearance.apply(to: w)
        w.orderBack(nil)

        let wait = Double(ProcessInfo.processInfo.environment["RENDER_WAIT"] ?? "") ?? 2.5
        try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))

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