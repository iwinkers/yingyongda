import AppKit
import SwiftUI

/// 窗口背景设置
/// 默认透明：窗口本身不铺底色，侧边栏的材料会采到桌面（毛玻璃会跟着桌面动）
/// 开启后整窗不透明：铺一层窗口底色，桌面里动的东西不会再透进来
enum WindowAppearance {
    static let key = "opaqueWindowBackground"

    static var isOpaque: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    /// 把当前设置应用到指定窗口
    static func apply(to window: NSWindow?) {
        guard let w = window else { return }
        w.isOpaque = isOpaque
        w.backgroundColor = isOpaque ? .windowBackgroundColor : .clear
    }

    /// 设置变化后立刻作用于已打开的窗口
    static func applyToOpenWindows() {
        for w in NSApp.windows where w.contentViewController is NSHostingController<MainWindow> {
            apply(to: w)
        }
    }
}

/// 设置窗口：目前只有「窗口背景」一项
struct SettingsView: View {
    @AppStorage(WindowAppearance.key) private var opaqueBackground = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("外观")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 2)

            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("窗口背景")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("默认让侧栏透出桌面的毛玻璃。开启后整个窗口不透明，背景里动的东西不会透进来。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Toggle("", isOn: $opaqueBackground)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
            )
        }
        .padding(20)
        .frame(width: 560)
        .onChange(of: opaqueBackground) { _, _ in
            WindowAppearance.applyToOpenWindows()
        }
    }
}

/// 设置窗口的持有者：自己建一个普通窗口，不占用 SwiftUI 的场景
@MainActor
final class SettingsWindowController: NSObject {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    func show() {
        NSApp.setActivationPolicy(.regular)
        if let w = window {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            return
        }
        let host = NSHostingController(rootView: SettingsView())
        let w = NSWindow(contentViewController: host)
        w.title = "设置"
        w.styleMask = [.titled, .closable]
        w.titlebarAppearsTransparent = false
        w.isReleasedWhenClosed = false
        w.setFrameAutosaveName("")
        if let cv = w.contentView {
            w.setContentSize(cv.fittingSize)
        }
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}