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
        ZStack {
            SettingsGlassBackground().ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                section("外观") {
                    HStack(spacing: 12) {
                        Text("侧边栏透明度")
                        Spacer(minLength: 12)
                        GlassSlider(value: $sidebarTransparency)
                        Text("\(Int((sidebarTransparency * 100).rounded()))%")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .trailing)
                    }
                }
                section("更新") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("自动更新应用")
                            Spacer()
                            Toggle("", isOn: $engine.autoUpdateApps)
                                .labelsHidden()
                                .toggleStyle(.switch)
                        }
                        HStack {
                            Text("发现更新时通知")
                            Spacer()
                            Toggle("", isOn: $notifyUpdates)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .onChange(of: notifyUpdates) { _, value in
                                    if value { Notifier.shared.requestAuthorization() }
                                }
                        }
                    }
                }
            }
            .padding(18)
            .frame(width: 380)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            content()
        }
    }
}

/// 设置窗口垫底的系统毛玻璃材料（与主窗口侧栏同源）
private struct SettingsGlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
    }
}

/// 液态玻璃滑杆：原生 SwiftUI Slider 的轨道/滑块由系统自绘、不挂玻璃材质，
/// 这里自绘玻璃轨道与玻璃滑块，拖动驱动绑定；macOS 26 走 glassEffect，低版本退回毛玻璃。
private struct GlassSlider: View {
    @Binding var value: Double
    @Environment(\.colorScheme) private var colorScheme

    private var ratio: Double { min(max(value, 0), 1) }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let trackH: CGFloat = 5
            let knob: CGFloat = 16
            ZStack(alignment: .leading) {
                track(height: trackH)
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: max(trackH, w * ratio), height: trackH)
                knobView(diameter: knob)
                    .offset(x: w * ratio - knob / 2)
            }
            .frame(height: 22)
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                value = min(max(g.location.x / w, 0), 1)
            })
            .accessibilityValue("\(Int(ratio * 100))%")
        }
        .frame(width: 140, height: 22)
    }

    @ViewBuilder
    private func track(height: CGFloat) -> some View {
        if #available(macOS 26.0, *) {
            Capsule()
                .glassEffect(.regular, in: .capsule)
                .frame(height: height)
        } else {
            Capsule()
                .fill(.ultraThinMaterial)
                .frame(height: height)
        }
    }

    @ViewBuilder
    private func knobView(diameter: CGFloat) -> some View {
        if #available(macOS 26.0, *) {
            Circle()
                .glassEffect(.regular, in: .circle)
                .frame(width: diameter, height: diameter)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 0.8))
                .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
        } else {
            Circle()
                .fill(colorScheme == .dark ? Color.white.opacity(0.92) : Color.white)
                .frame(width: diameter, height: diameter)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 0.8))
                .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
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
        let height = min(max(fitting.height, 100), max(100, screenH - 80))
        let width = max(380, fitting.width)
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
        w.styleMask = [.titled, .closable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.isOpaque = false
        w.backgroundColor = .clear
        w.isReleasedWhenClosed = false
        w.setFrameAutosaveName("")
        w.contentMinSize = NSSize(width: 380, height: 100)
        sizeToFit(w)
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}
