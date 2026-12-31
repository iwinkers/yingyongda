import Foundation

/// 命令行自检：`应用搭.app/Contents/MacOS/UpdateRadar --headless-check`
/// 用于验证检测结果，不启动界面
enum Headless {
    /// 体检自检：`--health`，命令行跑一遍应用体检并打印结果
    /// 注意：体检主体在 MainActor 上跑，主线程不能阻塞等待，这里用 RunLoop 轮流让出
    static func health() -> Never {
        var done = false
        Task { @MainActor in
            let apps = AppScanner.scan()
            let checker = HealthChecker()
            let started = Date()
            await checker.run(apps: apps)
            let cost = String(format: "%.1f", Date().timeIntervalSince(started))
            print("扫描 \(apps.count) 个应用，体检 \(cost)s，发现 \(checker.issues.count) 项")
            var lastKind: HealthIssue.Kind?
            for issue in checker.issues {
                if issue.kind != lastKind {
                    print("\n[ \(issue.kind.title) ] \(issue.kind.advice)")
                    lastKind = issue.kind
                }
                print("  · \(issue.app.name) — \(issue.detail)")
            }
            done = true
        }
        while !done {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        exit(0)
    }

    /// 自更新自检：`--self-check`，只查 GitHub 上应用搭自己的最新版本
    static func selfCheck() -> Never {
        let sema = DispatchSemaphore(value: 0)
        Task {
            print("当前版本：\(SelfUpdate.currentVersion)")
            print("仓库：\(SelfUpdate.repo)")
            let result = await SelfUpdate.check()
            switch result {
            case .newer(let v, let hasPackage):
                print("结果：有新版本 \(v)，zip=\(hasPackage ? "有" : "无")")
                if let info = SelfUpdate.pendingRelease {
                    print("发布页：\(info.pageURL)")
                    print("安装包：\(info.zipURL ?? "无")")
                }
            case .upToDate(let v):
                print("结果：已是最新（\(v)）")
            case .noRelease:
                print("结果：仓库尚无 Release 发布")
            case .failed(let m):
                print("结果：检查失败 — \(m)")
            }
            sema.signal()
        }
        sema.wait()
        exit(0)
    }

    /// 真装一次自身：`--self-update`，和列表里点「更新」走同一条 SelfUpdate 链路
    static func selfUpdate() -> Never {
        let sema = DispatchSemaphore(value: 0)
        Task {
            print("当前版本：\(SelfUpdate.currentVersion)")
            let result = await SelfUpdate.check()
            guard case .newer(let v, let hasPackage) = result else {
                print("没有可更新的版本：\(result.message)")
                sema.signal(); exit(0)
            }
            guard hasPackage, let info = SelfUpdate.pendingRelease else {
                print("✗ \(v) 没有 zip 安装包")
                sema.signal(); exit(3)
            }
            do {
                try await SelfUpdate.install(info) { phase in print("  · \(phase)") }
                print("✓ \(v) 已就绪，即将退出交给替换脚本")
            } catch {
                print("✗ 自更新失败：\(error.localizedDescription)")
                sema.signal(); exit(1)
            }
            sema.signal()
            Thread.sleep(forTimeInterval: 1.2)
            exit(0)
        }
        sema.wait()
        exit(1)
    }

    /// 逐个应用打印 appcast 结果：`--headless-feeds`
    static func feeds() -> Never {
        let sema = DispatchSemaphore(value: 0)
        Task {
            let apps = AppScanner.scan()
            print("扫描到 \(apps.count) 个应用")
            await withTaskGroup(of: String.self) { group in
                for app in apps {
                    group.addTask {
                        guard let feed = app.feedURL, !feed.isEmpty else {
                            return "\(app.name)\t\(app.version)\t(无 feedURL)"
                        }
                        let e = await UpdateEngine.sparkleEntry(for: app)
                        return "\(app.name)\t本机 \(app.version)\tappcast=\(e?.shortVersion ?? "nil")\t\(feed)"
                    }
                }
                var lines: [String] = []
                for await l in group { lines.append(l) }
                for l in lines.sorted() { print(l) }
            }
            sema.signal()
        }
        sema.wait()
        exit(0)
    }

    static func run() -> Never {
        let sema = DispatchSemaphore(value: 0)
        Task {
            let defaults = UserDefaults.standard
            let skipStore = defaults.bool(forKey: "skipAppStore")
            let ignored = Set((defaults.dictionary(forKey: "ignoredApps") as? [String: String] ?? [:]).keys)
            let apps = AppScanner.scan().filter { !ignored.contains($0.bundleId) }
            let masIDs = await loadMasIDs()
            var updates: [AppUpdate] = []

            if skipStore { print("（已跳过 App Store 检测）") }
            if !ignored.isEmpty { print("（已忽略 \(ignored.count) 个应用）") }

            await withTaskGroup(of: AppUpdate?.self) { group in
                for app in apps {
                    group.addTask {
                        await UpdateEngine.evaluate(app: app, masIDs: masIDs, skipStore: skipStore).update
                    }
                }
                for await result in group {
                    if let result { updates.append(result) }
                }
            }

            print("扫描应用：\(apps.count) 个")
            print("可更新：\(updates.count) 个")
            print(String(repeating: "-", count: 96))
            for u in updates.sorted(by: { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }) {
                let auto = u.canAutoInstall ? "自动" : "手动"
                let token = u.caskToken.map { " token=\($0)" } ?? ""
                let store = u.storeID.map { " id=\($0)" } ?? ""
                let kind = AppKind.describe(u.app.path) ?? "?"
                let size = u.displayBytes.map { SizeText.of($0) } ?? "-"
                let date = u.releasedAt.map { DateText.short($0) } ?? "-"
                let url = u.downloadURL.map { " \($0)" } ?? ""
                print("[\(u.channel.rawValue)|\(auto)] \(u.app.name)  \(u.app.version) → \(u.latestVersion)  [\(kind) \(size) \(date)]\(store)\(token)")
                if !url.isEmpty { print("     包：\(url)") }
                if let page = u.pageURL { print("     页：\(page)") }
            }
            sema.signal()
        }
        sema.wait()
        exit(0)
    }

    /// 开发者名字自检：`--developers`，逐个打印识别结果
    static func developers() -> Never {
        let sema = DispatchSemaphore(value: 0)
        Task {
            let apps = AppScanner.scan()
            for app in apps {
                let name = await AppDeveloper.detect(app) ?? "-"
                print("\(app.name)\t\(name)")
            }
            sema.signal()
        }
        sema.wait()
        exit(0)
    }

    /// 包大小探针：`--probe-size <下载地址>`，验证 HEAD / 镜像兜底能否拿到字节数
    static func probeSize(_ urlString: String) -> Never {
        let sema = DispatchSemaphore(value: 0)
        Task {
            let size = await PackageSize.resolve(urlString)
            print(size.map { "大小：\($0) 字节（\(SizeText.of($0))）" } ?? "大小：取不到")
            sema.signal()
        }
        sema.wait()
        exit(0)
    }

    /// 日期自检：`--probe-date <cask token>` 看 Homebrew 渠道能否取到版本日期
    static func probeDate(_ token: String) -> Never {
        let sema = DispatchSemaphore(value: 0)
        Task {
            if let cask = await HomebrewChecker.fetchCask(token: token) {
                let date = await HomebrewChecker.releaseDate(for: cask)
                print("cask=\(cask.token) 版本=\(cask.version) 源=\(cask.rubySourcePath ?? "-") 日期=\(date.map { DateText.short($0) } ?? "取不到")")
            } else {
                print("cask=\(token) 取不到")
            }
            sema.signal()
        }
        sema.wait()
        exit(0)
    }

    /// 自动更新自检：`--auto-test <应用名片段>`，只对匹配的应用跑一轮自动更新
    static func autoTest(_ filter: String) -> Never {
        Task { @MainActor in
            let engine = UpdateEngine()
            var found: [AppUpdate] = []
            for app in AppScanner.scan() where app.name.localizedCaseInsensitiveContains(filter) {
                if let update = await UpdateEngine.evaluate(app: app, masIDs: [], skipStore: true).update {
                    found.append(update)
                }
            }
            let desc = found
                .map { "\($0.app.name) \($0.app.version)→\($0.latestVersion) 可自动=\($0.canAutoInstall)" }
                .joined(separator: "，")
            print("匹配 \(found.count) 个：\(desc)")
            engine.autoUpdateApps = true
            engine.updates = found.filter { $0.canAutoInstall }
            await engine.runAutoUpdates()
            for update in engine.updates {
                let now = Installer.readVersion(update.app.path) ?? "读不到"
                print("结果 \(update.app.name)：当前 \(now)，目标 \(update.latestVersion)")
            }
            exit(0)
        }
        // 主线程在这里必须让出执行权（主 actor 任务跑在主队列上），否则会互相等死
        RunLoop.main.run()
        exit(0)
    }

    /// 命令行安装自检：`--install <应用名片段>`，真实执行一次下载安装
    static func uninstall(_ target: String) -> Never {
        let apps = AppScanner.scan()
        guard let app = apps.first(where: {
            $0.bundleId.caseInsensitiveCompare(target) == .orderedSame
                || $0.name.localizedCaseInsensitiveContains(target)
        }) else {
            print("✗ 没有匹配到应用：\(target)")
            exit(2)
        }
        let plan = Uninstaller.plan(for: app)
        print("卸载：\(app.name)  \(app.version)  \(app.bundleId)")
        print("计划删除 \(plan.count) 项：")
        plan.forEach { print("  \($0.needsAdmin ? "[管理员] " : "")\($0.label)  →  \($0.path)") }

        let sema = DispatchSemaphore(value: 0)
        var report: UninstallReport?
        Task {
            let result = await Uninstaller.uninstall(app: app, items: plan) { line in
                print("  · \(line)")
            }
            report = result
            sema.signal()
        }
        sema.wait()

        guard let report else { print("✗ 未取得结果"); exit(1) }
        print("已删除 \(report.removed.count) 项，失败 \(report.failed.count) 项")
        report.failed.forEach { print("  ✗ \($0)") }
        report.notes.forEach { print("  ℹ \($0)") }
        let leftovers = plan.filter { FileManager.default.fileExists(atPath: $0.path) && !$0.needsAdmin }
        if !leftovers.isEmpty {
            print("仍有残留：")
            leftovers.forEach { print("  ⚠ \($0.path)") }
        } else {
            print("✓ 用户级残留已全部清除")
        }
        exit(report.failed.isEmpty ? 0 : 1)
    }

    static func uninstallPlan(_ target: String) -> Never {
        let apps = AppScanner.scan()
        let matched = apps.filter {
            $0.bundleId.caseInsensitiveCompare(target) == .orderedSame
                || $0.name.localizedCaseInsensitiveContains(target)
                || $0.path.lastPathComponent.localizedCaseInsensitiveContains(target)
        }
        guard let app = matched.first else {
            print("✗ 没有匹配到应用：\(target)")
            exit(2)
        }
        print("目标：\(app.name)  \(app.version)  \(app.bundleId)")
        print("路径：\(app.path.path)")
        let plan = Uninstaller.plan(for: app)
        print("计划删除 \(plan.count) 项：")
        for item in plan {
            print("  \(item.needsAdmin ? "[管理员] " : "")\(item.label)  →  \(item.path)")
        }
        exit(0)
    }

    static func installTest(_ target: String) -> Never {
        let sema = DispatchSemaphore(value: 0)
        Task {
            let apps = AppScanner.scan()
            var updates: [AppUpdate] = []
            await withTaskGroup(of: AppUpdate?.self) { group in
                for app in apps {
                    group.addTask { await UpdateEngine.evaluate(app: app, masIDs: []).update }
                }
                for await r in group { if let r { updates.append(r) } }
            }

            guard let update = updates.first(where: {
                $0.app.name.localizedCaseInsensitiveContains(target) ||
                $0.app.path.lastPathComponent.localizedCaseInsensitiveContains(target)
            }) else {
                print("✗ 没有匹配到可更新的目标：\(target)")
                sema.signal(); exit(2)
            }

            print("目标：\(update.app.name)  \(update.app.version) → \(update.latestVersion)  [\(update.channel.rawValue)]")
            print("包地址：\(update.downloadURL ?? "无")")

            guard update.canAutoInstall, let url = update.downloadURL else {
                print("✗ 该目标不支持自动安装")
                sema.signal(); exit(3)
            }

            var ok = false
            do {
                let v = try await Installer.installArchive(
                    app: update.app,
                    downloadURL: url,
                    expectedVersion: update.latestVersion,
                    expectedSHA256: update.sha256
                ) { phase, fraction in
                    let pct = fraction.map { String(format: "%.0f%%", $0 * 100) } ?? ""
                    print("  · \(phase) \(pct)")
                }
                print("✓ 安装完成，当前版本：\(v)")
                ok = true
            } catch {
                print("✗ 安装失败：\(error.localizedDescription)")
            }
            sema.signal()
            exit(ok ? 0 : 1)
        }
        sema.wait()
        exit(1)
    }

    private static func loadMasIDs() async -> Set<String> {
        let masPath = "/opt/homebrew/bin/mas"
        guard FileManager.default.fileExists(atPath: masPath) else { return [] }
        let r = await Shell.run(masPath, ["list"])
        guard r.code == 0 else { return [] }
        var ids = Set<String>()
        for line in r.output.split(separator: "\n") {
            if let first = line.split(separator: " ").first, let id = Int(first) {
                ids.insert(String(id))
            }
        }
        return ids
    }
}

extension Headless {
    /// 列出「登录项与扩展」数据库里的全部记录：`--btm-list`
    static func btmList() -> Never {
        let items = BackgroundItemsDB.load()
        print("共 \(items.count) 条记录，其中失效 \(items.filter(\.isOrphan).count) 条")
        for item in items {
            let flag = item.isOrphan ? "✗ 失效" : "✓"
            print("  [\(flag)] \(item.name)  |  \(item.kind)  |  \(item.bundleId.isEmpty ? "-" : item.bundleId)  |  \(item.path ?? "路径未知")")
        }
        exit(0)
    }

    /// 删除指定名称或 bundle id 的后台项：`--btm-remove <名称|bundleid>`
    static func btmRemove(_ target: String) -> Never {
        let sema = DispatchSemaphore(value: 0)
        Task {
            let all = BackgroundItemsDB.load()
            let matched = all.filter { $0.name == target || $0.bundleId == target }
            guard !matched.isEmpty else {
                print("没找到：\(target)")
                sema.signal()
                return
            }
            print("匹配 \(matched.count) 条：")
            for m in matched { print("  \(m.name)  \(m.storeFile)#\(m.recordIndex)") }
            let result = await BackgroundItemsDB.remove(matched)
            print(result.succeeded ? "已移除 \(result.removed) 条" : "失败：\(result.failed.joined(separator: " / "))")
            sema.signal()
        }
        sema.wait()
        exit(0)
    }

    /// 调试：按扫描器的规则列出本机全部应用（含 iOS 包装应用）
    static func listApps() {
        let apps = AppScanner.scan()
        let ios = apps.filter { AppScanner.isIOSWrapper($0.path) }
        print("共 \(apps.count) 个应用（其中 iOS 应用 \(ios.count) 个）")
        for a in apps {
            let tag = AppScanner.isIOSWrapper(a.path) ? "iOS" : "mac"
            let kind = AppKind.describe(a.path) ?? "?"
            print("  [\(tag)] \(a.name)  \(a.bundleId)  \(a.version)  \(kind)  \(a.path.path)")
        }
        exit(0)
    }

    /// 调试：打印清理扫描结果
    static func clean(_ kind: String) {
        let items: [CleanItem]
        switch kind {
        case "orphans": items = Cleanup.orphans()
        case "installers": items = Cleanup.installersAndBackups()
        case "duplicates": items = Cleanup.duplicates()
        default: items = []
        }
        if kind == "junk" {
            let cats = Cleanup.junkCategories()
            let total = cats.reduce(Int64(0)) { $0 + $1.size }
            print("系统垃圾 \(cats.count) 类 共 \(Cleanup.humanSize(total))")
            for c in cats {
                print("  \(c.name)  \(Cleanup.humanSize(c.size))\(c.permanent ? "（永久）" : "")")
                for i in c.items { print("    \(i.path)  \(Cleanup.humanSize(i.size))") }
            }
        } else if kind == "space" {
            let r = Cleanup.spaceReport()
            print("磁盘 共 \(Cleanup.humanSize(r.total)) 可用 \(Cleanup.humanSize(r.free))")
            for d in r.dirs { print("  \(d.name)  \(Cleanup.humanSize(d.size))") }
            for f in r.bigFiles.prefix(15) { print("  大文件 \(f.name)  \(Cleanup.humanSize(f.size))") }
        } else {
            let total = items.reduce(Int64(0)) { $0 + $1.size }
            print("\(kind): \(items.count) 项 共 \(Cleanup.humanSize(total))")
            for i in items.prefix(25) {
                print("  [\(i.detail)] \(i.name) \(Cleanup.humanSize(i.size))  \(i.path)")
            }
        }
        exit(0)
    }
}
