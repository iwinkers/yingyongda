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

/// 设置窗口：目前只有「窗口背景」一项
struct SettingsView: View {
    @ObservedObject var engine: UpdateEngine
    @AppStorage(WindowAppearance.key) private var opaqueBackground = false
    @AppStorage(WindowAppearance.sidebarKey) private var sidebarTransparency = 1.0
    /// 发现更新时发系统通知
    @AppStorage("notifyUpdates") private var notifyUpdates = true

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("外观")
                windowBackgroundCard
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
        .onChange(of: opaqueBackground) { _, _ in
            WindowAppearance.applyToOpenWindows()
        }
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
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
            )
    }

    private var windowBackgroundCard: some View {
        card {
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
        }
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
                        .disabled(opaqueBackground)
                    Text("\(Int((sidebarTransparency * 100).rounded()))%")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(opaqueBackground ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
                        .frame(width: 42, alignment: .trailing)
                }
                if opaqueBackground {
                    Text("整窗不透明时侧栏已经是实色，这一项暂时不起作用。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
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
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("检查应用更新")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("检查这台 Mac 上已安装的其他应用，不含「应用搭」自身。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(checkStatusText)
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 12)
                    Button {
                        Task { await engine.checkAll() }
                    } label: {
                        Text(engine.phase.isRunning ? "检查中…" : "立即检查")
                            .frame(minWidth: 58)
                    }
                    .controlSize(.regular)
                    .disabled(engine.phase.isRunning)
                }
            }
        }
    }

    /// 进度与上次检查时间（对象是已装的其它应用，卡片里已有固定说明，这里只报数字）
    private var checkStatusText: String {
        let total = engine.allApps.count
        if engine.phase.isRunning {
            return engine.activity.isEmpty ? "正在检查…" : engine.activity
        }
        let tail = total > 0 ? " · 已装 \(total) 个应用" : ""
        guard let last = engine.lastCheck else { return "还没检查过" + tail }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return "上次检查 \(f.string(from: last))" + tail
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
