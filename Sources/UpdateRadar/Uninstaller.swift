import Foundation
import AppKit

/// 卸载计划里的一项
struct UninstallItem: Identifiable, Hashable {
    let path: String
    let label: String
    let needsAdmin: Bool
    /// 该项是否为后台项（登录项 / LaunchAgent）的 plist，删除前要先 bootout
    let isLaunchdPlist: Bool

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
}

struct UninstallReport {
    var removed: [String] = []
    var failed: [String] = []
    var notes: [String] = []
    var succeeded: Bool { failed.isEmpty }
}

/// 干净卸载：删应用本体 + 用户级残留 + 系统级残留，并回收 launchd 后台项、隐私授权、LaunchServices 注册
enum Uninstaller {
    private static var fm: FileManager { .default }

    // MARK: - 规划

    static func plan(for app: InstalledApp) -> [UninstallItem] {
        let home = NSHomeDirectory()
        let bid = app.bundleId.trimmingCharacters(in: .whitespaces)
        let name = app.name.trimmingCharacters(in: .whitespaces)
        let nameUsable = name.count >= 2 && name != bid

        var items: [UninstallItem] = []
        var seen = Set<String>()

        func add(_ raw: String, _ label: String, admin: Bool = false, launchd: Bool = false) {
            let p = raw.hasPrefix("~") ? home + raw.dropFirst() : raw
            guard !p.isEmpty, !seen.contains(p), fm.fileExists(atPath: p) else { return }
            seen.insert(p)
            items.append(UninstallItem(path: p, label: label, needsAdmin: admin, isLaunchdPlist: launchd))
        }

        // 1. 应用本体
        add(app.path.path, "应用本体")

        // 2. 以 bundle id / 应用名命名的用户级目录
        let userRoots: [(String, String)] = [
            ("~/Library/Application Support/", "应用数据"),
            ("~/Library/Caches/", "缓存"),
            ("~/Library/Logs/", "日志"),
        ]
        for (root, label) in userRoots {
            if !bid.isEmpty { add(root + bid, label) }
            if nameUsable { add(root + name, label) }
        }

        // 3. 固定路径
        if !bid.isEmpty {
            add("~/Library/Containers/\(bid)", "沙盒容器")
            add("~/Library/Saved Application State/\(bid).savedState", "窗口恢复状态")
            add("~/Library/WebKit/\(bid)", "网页数据")
            add("~/Library/HTTPStorages/\(bid)", "网络缓存")
            add("~/Library/HTTPStorages/\(bid).binarycookies", "网络 Cookie")
            add("~/Library/Cookies/\(bid).binarycookies", "Cookie")
            add("~/Library/Application Scripts/\(bid)", "应用脚本")
            add("~/Library/Preferences/\(bid).plist", "偏好设置")

            // Sparkle 更新器的下载/暂存缓存
            add("~/Library/Caches/\(bid).ShipIt", "更新器缓存")
            add("~/Library/Caches/\(bid).ShipIt2", "更新器缓存")

            // 沙盒脚本目录常带 TeamID 前缀（3JTPEA4UU7.com.xxx），按包含关系再扫一遍
            for p in children(of: "~/Library/Application Scripts", where: {
                isRelated($0, bid: bid, name: name, nameUsable: nameUsable)
            }) {
                add(p, "应用脚本（沙盒组）")
            }

            // 崩溃报告
            for p in crashReports(under: "~/Library/Logs/DiagnosticReports", bid: bid, name: name, nameUsable: nameUsable) {
                add(p, "崩溃报告")
            }
            for p in crashReports(under: "~/Library/Logs/CrashReporter", bid: bid, name: name, nameUsable: nameUsable) {
                add(p, "崩溃报告")
            }

            // ByHost 偏好
            for p in children(of: "~/Library/Preferences/ByHost", where: { $0.hasPrefix(bid) }) {
                add(p, "偏好设置（按主机）")
            }
            // 共享容器（group.com.xxx / 含 bundle id）
            for p in children(of: "~/Library/Group Containers", where: { isRelated($0, bid: bid, name: name, nameUsable: nameUsable) }) {
                add(p, "共享容器")
            }
            // 用户级后台项
            for p in launchdPlists(under: "~/Library/LaunchAgents", bid: bid, name: name, nameUsable: nameUsable) {
                add(p, "登录项 / 后台服务", launchd: true)
            }
        }

        // 4. 系统级（需要管理员）
        if !bid.isEmpty {
            add("/Library/Application Support/\(bid)", "应用数据（系统级）", admin: true)
            add("/Library/Caches/\(bid)", "缓存（系统级）", admin: true)
            add("/Library/Preferences/\(bid).plist", "偏好设置（系统级）", admin: true)
            add("/Library/Logs/\(bid)", "日志（系统级）", admin: true)
            for p in launchdPlists(under: "/Library/LaunchAgents", bid: bid, name: name, nameUsable: nameUsable) {
                add(p, "后台服务（系统级）", admin: true, launchd: true)
            }
            for p in launchdPlists(under: "/Library/LaunchDaemons", bid: bid, name: name, nameUsable: nameUsable) {
                add(p, "守护进程（系统级）", admin: true, launchd: true)
            }
            // pkg 安装收据：不清会在 pkgutil 里继续列着这个应用
            add("/private/var/db/receipts/\(bid).bom", "安装收据（pkg）", admin: true)
            add("/private/var/db/receipts/\(bid).plist", "安装收据（pkg）", admin: true)
            for p in crashReports(under: "/Library/Logs/DiagnosticReports", bid: bid, name: name, nameUsable: nameUsable) {
                add(p, "崩溃报告（系统级）", admin: true)
            }
        }
        if nameUsable {
            add("/Library/Application Support/\(name)", "应用数据（系统级）", admin: true)
        }

        return items
    }

    private static func isRelated(_ entry: String, bid: String, name: String, nameUsable: Bool) -> Bool {
        if entry.contains(bid) { return true }
        let stripped = entry.hasPrefix("group.") ? String(entry.dropFirst("group.".count)) : entry
        if stripped == bid { return true }
        if nameUsable, entry == name { return true }
        return false
    }

    private static func children(of dir: String, where predicate: (String) -> Bool) -> [String] {
        let home = NSHomeDirectory()
        let path = dir.hasPrefix("~") ? home + dir.dropFirst() : dir
        guard let names = try? fm.contentsOfDirectory(atPath: path) else { return [] }
        return names.filter(predicate).map { (path as NSString).appendingPathComponent($0) }.sorted()
    }

    /// 崩溃报告文件（.ips / .crash / .diag），文件名带应用名或 bundle id
    private static func crashReports(under dir: String, bid: String, name: String, nameUsable: Bool) -> [String] {
        let suffixes = [".ips", ".crash", ".diag", ".hang"]
        return children(of: dir) { entry in
            guard suffixes.contains(where: { entry.lowercased().hasSuffix($0) }) else { return false }
            if entry.contains(bid) { return true }
            if nameUsable, entry.hasPrefix(name) { return true }
            return false
        }
    }

    /// 程序坞里是否固定了这个应用（只做提示，不自动改程序坞）
    private static func dockHasPinned(_ appPath: String) -> Bool {
        let plistPath = NSHomeDirectory() + "/Library/Preferences/com.apple.dock.plist"
        guard let data = fm.contents(atPath: plistPath),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil)
        else { return false }

        var found = false
        func walk(_ node: Any) {
            if found { return }
            if let text = node as? String {
                let decoded = text.removingPercentEncoding ?? text
                if decoded.contains(appPath) { found = true }
            } else if let array = node as? [Any] {
                array.forEach(walk)
            } else if let dict = node as? [String: Any] {
                dict.values.forEach(walk)
            }
        }
        walk(root)
        return found
    }

    private static func launchdPlists(under dir: String, bid: String, name: String, nameUsable: Bool) -> [String] {
        children(of: dir) { entry in
            guard entry.hasSuffix(".plist") else { return false }
            return isRelated(entry, bid: bid, name: name, nameUsable: nameUsable)
        }
    }

    // MARK: - 执行

    static func uninstall(
        app: InstalledApp,
        items: [UninstallItem],
        progress: @escaping (String) -> Void
    ) async -> UninstallReport {
        var report = UninstallReport()
        let bid = app.bundleId

        // 1. 退出正在运行的实例
        if !bid.isEmpty {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
            if !running.isEmpty {
                progress("正在退出 \(app.name)…")
                running.forEach { $0.terminate() }
                var waited = 0
                while running.contains(where: { !$0.isTerminated }), waited < 16 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    waited += 1
                }
                running.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
        }

        // 2. 先摘掉后台项，避免进程被 launchd 拉起
        let userPlist = items.filter { $0.isLaunchdPlist && !$0.needsAdmin }
        for item in userPlist {
            let label = (item.path as NSString).lastPathComponent.replacingOccurrences(of: ".plist", with: "")
            progress("正在停用后台服务：\(label)")
            _ = await Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
        }

        // 3. 删除用户级文件
        for item in items where !item.needsAdmin {
            progress("正在删除 \(item.label)…")
            do {
                try fm.removeItem(atPath: item.path)
                report.removed.append(item.path)
            } catch {
                report.failed.append("\(item.label)：\(error.localizedDescription)")
            }
        }

        // 4. 系统级文件（一次提权处理全部）
        let adminItems = items.filter(\.needsAdmin)
        if !adminItems.isEmpty {
            progress("正在删除 \(adminItems.count) 项系统级残留…")
            var script: [String] = []
            for item in adminItems {
                if item.isLaunchdPlist {
                    let label = (item.path as NSString).lastPathComponent.replacingOccurrences(of: ".plist", with: "")
                    script.append("launchctl bootout system/\(label) >/dev/null 2>&1 || true")
                }
                script.append("rm -rf \(shellQuote(item.path))")
            }
            let command = script.joined(separator: "; ")
            let result = await elevate(command)
            if result.code == 0 {
                adminItems.forEach { report.removed.append($0.path) }
            } else {
                report.failed.append("系统级残留：\(result.output.isEmpty ? "管理员授权被取消" : result.output)")
            }
        }

        // 5. 隐私授权（摄像头 / 麦克风 / 屏幕录制 / 完全磁盘访问等）
        if !bid.isEmpty {
            progress("正在回收隐私授权…")
            _ = await Shell.run("/usr/bin/tccutil", ["reset", "All", bid])
        }

        // 6. 注销 LaunchServices 注册，避免图标 / 打开方式残留
        progress("正在清理系统注册信息…")
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        _ = await Shell.run(lsregister, ["-u", app.path.path])

        var notes = [
            "通知与「登录项与扩展」条目由系统数据库维护，删除应用后系统会自动回收；若「系统设置 › 通用 › 登录项与扩展」里仍显示残留，点一下即可移除。"
        ]
        if dockHasPinned(app.path.path) {
            notes.append("程序坞里还留着「\(app.name)」的图标：右键 › 选项 › 从程序坞中移除即可（为避免动到系统设置，程序坞不自动改）。")
        }
        report.notes = notes
        return report
    }

    private static func shellQuote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 用系统授权弹窗执行需要 root 的命令
    private static func elevate(_ command: String) async -> (code: Int32, output: String) {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        return await Shell.run("/usr/bin/osascript", ["-e", script])
    }
}