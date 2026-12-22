import SwiftUI
import AppKit

@main
struct UpdateRadarApp: App {
    @StateObject private var engine: UpdateEngine
    private let statusController: StatusItemController

    init() {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "--install"), idx + 1 < args.count {
            Headless.installTest(args[idx + 1])
        }
        if args.contains("--headless-check") {
            Headless.run()
        }
        if args.contains("--self-check") {
            Headless.selfCheck()
        }
        let created = UpdateEngine()
        _engine = StateObject(wrappedValue: created)
        statusController = StatusItemController(engine: created)
        // 启动即做一次检测，30 分钟内不重复
        Task { @MainActor in
            await created.checkIfNeeded()
        }
        // 首次启动主动露出主窗口，之后安静待在菜单栏；--show-window 可强制露出
        let defaults = UserDefaults.standard
        let forceShow = CommandLine.arguments.contains("--show-window")
        if forceShow {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainWindowController.shared.show(engine: created)
            }
        } else if !defaults.bool(forKey: "hasLaunchedBefore") {
            defaults.set(true, forKey: "hasLaunchedBefore")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainWindowController.shared.show(engine: created)
            }
        }
    }

    var body: some Scene {
        Settings { SettingsView(engine: engine) }
        .commands {
            CommandGroup(after: .toolbar) {
                Toggle("检查 App Store 更新", isOn: Binding(
                    get: { !engine.skipAppStore },
                    set: { engine.skipAppStore = !$0 }
                ))

                Menu("已忽略的应用") {
                    if engine.ignoredAppNames.isEmpty {
                        Text("暂无")
                    } else {
                        ForEach(engine.ignoredAppNames, id: \.id) { item in
                            Button("恢复检查：\(item.name)") {
                                engine.unignore(bundleId: item.id)
                            }
                        }
                    }
                }

                Divider()

                Button("更新日志…") {
                    NotificationCenter.default.post(name: .radarShowLogs, object: nil)
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            }
        }
    }
}

struct MenuBarLabel: View {
    @ObservedObject var engine: UpdateEngine

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "arrow.down.app.fill")
            if !engine.updates.isEmpty {
                Text("\(engine.updates.count)")
            }
        }
        .task { await engine.checkIfNeeded() }
    }
}

extension Color {
    init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&value)
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            opacity: 1
        )
    }
}

extension InstalledApp {
    var icon: NSImage {
        NSWorkspace.shared.icon(forFile: path.path)
    }
}

struct ChannelBadge: View {
    let channel: UpdateChannel

    var body: some View {
        Text(channel.rawValue)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(hex: channel.badgeColorHex).opacity(0.16))
            .foregroundStyle(Color(hex: channel.badgeColorHex))
            .clipShape(Capsule())
    }
}

struct AppIconView: View {
    let app: InstalledApp
    var size: CGFloat = 34

    var body: some View {
        Image(nsImage: app.icon)
            .resizable()
            .frame(width: size, height: size)
    }
}

extension Notification.Name {
    static let radarShowLogs = Notification.Name("radarShowLogs")
}
