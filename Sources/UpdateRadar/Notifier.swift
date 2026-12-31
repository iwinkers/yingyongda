import Foundation
import UserNotifications
import AppKit

extension Notification.Name {
    /// 点通知 / 菜单里挑「全部可更新」时发，主窗口收到后切页
    static let radarOpenUpdates = Notification.Name("radarOpenUpdates")
}

/// 发现更新时发系统通知。只在新版本第一次出现时提醒，避免每轮检测都刷屏
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    private let center = UNUserNotificationCenter.current()
    /// 已经通知过的「bundleId → 版本」，同一个版本不重复提醒
    private let announcedKey = "announcedVersions"

    /// 设置里的开关，默认开着
    var enabled: Bool {
        get {
            if let v = UserDefaults.standard.object(forKey: "notifyUpdates") as? Bool { return v }
            return true
        }
        set { UserDefaults.standard.set(newValue, forKey: "notifyUpdates") }
    }

    /// 启动时挂上代理；开着开关就顺手要一次授权
    func bootstrap() {
        center.delegate = self
        if enabled { requestAuthorization() }
    }

    /// 仅在系统尚未决定（notDetermined）时才申请；已授权 / 已拒绝都静默，不重复弹框
    func requestAuthorization() {
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            self.center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    /// 检测完成后调用：有新版本才提醒
    func updatesFound(_ updates: [AppUpdate]) {
        guard enabled, !updates.isEmpty else { return }

        var announced = (UserDefaults.standard.dictionary(forKey: announcedKey) as? [String: String]) ?? [:]
        // 已经不在更新列表里的应用不再占位，下次有新版本还能提醒
        let alive = Set(updates.map(\.app.bundleId))
        announced = announced.filter { alive.contains($0.key) }

        let fresh = updates.filter { announced[$0.app.bundleId] != $0.latestVersion }
        guard !fresh.isEmpty else { return }

        for update in fresh { announced[update.app.bundleId] = update.latestVersion }
        UserDefaults.standard.set(announced, forKey: announcedKey)

        let content = UNMutableNotificationContent()
        if fresh.count == 1, let one = fresh.first {
            content.title = "\(one.app.name) 有新版本"
            content.body = "\(one.app.version) → \(one.latestVersion)，点开看看"
        } else {
            content.title = "\(fresh.count) 个应用可以更新"
            let names = fresh.prefix(4).map(\.app.name).joined(separator: "、")
            content.body = fresh.count > 4 ? "\(names) 等" : names
        }
        content.sound = .default
        content.userInfo = ["action": "openUpdates"]

        let request = UNNotificationRequest(identifier: "updates-\(UUID().uuidString)",
                                            content: content,
                                            trigger: nil)
        center.add(request)
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// 应用在前台时也把横幅弹出来
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    /// 点通知：把窗口叫到前台并切到「全部可更新」
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .radarOpenUpdates, object: nil)
        }
        completionHandler()
    }
}