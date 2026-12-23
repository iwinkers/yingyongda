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
}
