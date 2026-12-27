import AppKit
import SwiftUI

/// 窗口背景设置
/// 默认透明：窗口本身不铺底色，侧边栏的材料会采到桌面（毛玻璃会跟着桌面动）
/// 开启后整窗不透明：铺一层窗口底色，桌面里动的东西不会再透进来
enum WindowAppearance {
    static let key = "opaqueWindowBackground"
    /// 侧边栏透明度：1 = 全透（只剩系统毛玻璃），0 = 完全实色挡住桌面
    static let sidebarKey = "sidebarTransparency"

    static var sidebarTransparency: Double {
        let d = UserDefaults.standard
        guard d.object(forKey: sidebarKey) != nil else { return 1 }
        return min(max(d.double(forKey: sidebarKey), 0), 1)
    }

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

/// 设置窗口：外观（侧边栏透明度）与更新（自动更新、通知）
struct SettingsView: View {
    @ObservedObject var engine: UpdateEngine
    @AppStorage(WindowAppearance.sidebarKey) private var sidebarTransparency = 1.0
    /// 发现更新时发系统通知
    @AppStorage("notifyUpdates") private var notifyUpdates = true

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("外观")
                sidebarOpacityCard
            }
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("更新")
                updateCard
            }
        }
        .padding(20)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 2)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(radius: 11)
    }

    private var sidebarOpacityCard: some View {
        card {
            VStack(alignment: .leading, spacing: 8) {
                Text("侧边栏透明度")
                    .font(.system(size: 13.5, weight: .semibold))
                Text("往右更透，左侧边栏只看得到桌面的毛玻璃；往左更实，一直到完全挡住桌面。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Slider(value: $sidebarTransparency, in: 0...1)
                    Text("\(Int((sidebarTransparency * 100).rounded()))%")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 42, alignment: .trailing)
                }
            }
        }
    }

    private var updateCard: some View {
        card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("自动更新应用")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("发现能一键安装的更新时直接装好；App Store 的仍然只提示去商店。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Toggle("", isOn: $engine.autoUpdateApps)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("发现更新时通知")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("有新版本时弹一条系统通知，点通知直接跳到「全部可更新」；同一个版本只提醒一次。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Toggle("", isOn: $notifyUpdates)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .onChange(of: notifyUpdates) { _, value in
                            if value { Notifier.shared.requestAuthorization() }
                        }
                }
            }
        }
    }
}

/// 设置窗口的持有者：自己建一个普通窗口，不占用 SwiftUI 的场景
@MainActor
final class SettingsWindowController: NSObject {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    private var engine: UpdateEngine?

    /// 按内容算窗口高度：设下限、也留出屏幕边距，防止内容被压成一行
    private func sizeToFit(_ w: NSWindow) {
        guard let cv = w.contentView else { return }
        let fitting = cv.fittingSize
        let screenH = (w.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        let height = min(max(fitting.height, 320), max(320, screenH - 80))
        let width = max(560, fitting.width)
        w.setContentSize(NSSize(width: width, height: height))
    }

    func show(engine newEngine: UpdateEngine? = nil) {
        NSApp.setActivationPolicy(.regular)
        if let e = newEngine, e !== engine {
            engine = e
            if let w = window {
                w.contentViewController = NSHostingController(rootView: SettingsView(engine: e))
                sizeToFit(w)
            }
        }
        if let w = window {
            sizeToFit(w)
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            return
        }
        let resolved = engine ?? UpdateEngine()
        engine = resolved
        let host = NSHostingController(rootView: SettingsView(engine: resolved))
        let w = NSWindow(contentViewController: host)
        w.title = "设置"
        w.styleMask = [.titled, .closable]
        w.titlebarAppearsTransparent = false
        w.isReleasedWhenClosed = false
        w.setFrameAutosaveName("")
        w.contentMinSize = NSSize(width: 560, height: 320)
        sizeToFit(w)
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}
