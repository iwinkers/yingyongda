import Foundation
import AppKit

/// 单条应用检测结果：可更新条目（若有）+ 上游当前版本发布时间
struct EvaluateOutcome {
    let update: AppUpdate?
    let releaseDate: Date?
}

@MainActor
final class UpdateEngine: ObservableObject {
    @Published var allApps: [InstalledApp] = []
    @Published var updates: [AppUpdate] = []
    @Published var phase: CheckPhase = .idle
    @Published var lastCheck: Date?
    @Published var activity: String = ""
    @Published var installs: [String: InstallState] = [:]
    /// 多选更新队列：勾选了哪些、当前队里第几个
    @Published var selected: Set<String> = []
    @Published var batchIndex: Int = 0
    @Published var batchTotal: Int = 0
    @Published var logs: [String] = []
    @Published var searchText: String = ""
    @Published var errorBanner: String?
    /// app.id → 开发者名字（空串表示查过但没有）
    @Published var developers: [String: String] = [:]
    /// app.id → 上游当前版本的发布时间（已是最新页用于展示与排序；取不到为 nil）
    @Published var releaseDates: [String: Date] = [:]

    /// 用户不想再检查的 App（bundle id → 名称）
    @Published var ignoredApps: [String: String] = (UserDefaults.standard.dictionary(forKey: "ignoredApps") as? [String: String]) ?? [:] {
        didSet {
            UserDefaults.standard.set(ignoredApps, forKey: "ignoredApps")
            applyIgnores()
        }
    }

    var ignoredBundleIds: Set<String> { Set(ignoredApps.keys) }

    /// 是否跳过 App Store 渠道检测（不发 iTunes 查询）
    @Published var skipAppStore: Bool = UserDefaults.standard.bool(forKey: "skipAppStore") {
        didSet {
            UserDefaults.standard.set(skipAppStore, forKey: "skipAppStore")
            applyIgnores()
        }
    }

    /// 发现更新后是否直接自动装（只装能一键装的渠道，App Store 仍只提示）
    @Published var autoUpdateApps: Bool = UserDefaults.standard.bool(forKey: "autoUpdateApps") {
        didSet {
            UserDefaults.standard.set(autoUpdateApps, forKey: "autoUpdateApps")
            appendLog(autoUpdateApps ? "已开启自动更新应用" : "已关闭自动更新应用")
        }
    }

    /// 自动更新正在跑，避免两轮叠在一起
    private var autoRunning = false

    private var masIDs: Set<String> = []
    private var hasLoadedMAS = false

    init() {
        Installer.cleanStaleWorkDirs()
        restoreCache()
    }

    // MARK: - 重启沿用上次结果

    /// 缓存文件：~/Library/Application Support/UpdateRadar/cache.json
    nonisolated static var cacheURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("UpdateRadar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cache.json")
    }

    /// 启动时先把上次的扫描结果读回内存，界面立刻有内容，不用等全量扫描
    private func restoreCache() {
        guard let data = try? Data(contentsOf: Self.cacheURL),
              let cached = try? JSONDecoder().decode(CachedScan.self, from: data)
        else { return }

        allApps = cached.apps.map(\.app).filter { !ignoredBundleIds.contains($0.bundleId) && !Self.isStoreManaged($0) }
        updates = cached.updates.compactMap(\.update).filter { update in
            if ignoredBundleIds.contains(update.app.bundleId) { return false }
            if Self.isStoreManaged(update.app) { return false }
            if skipAppStore && update.channel == .appStore { return false }
            // 旧缓存里可能留着「App Store 应用」的错误结论，开源发行版要按 GitHub 重判
            if update.channel == .appStore,
               !Self.isStoreManaged(update.app),
               GitHubChecker.repo(for: update.app) != nil { return false }
            return true
        }
        developers = cached.developers ?? [:]
        releaseDates = cached.releaseDates ?? [:]
        lastCheck = cached.lastCheck
        if !allApps.isEmpty { phase = .finished }
    }

    /// 结果有变化就落盘，退出再打开能接着用
    func saveCache() {
        let cached = CachedScan(
            savedAt: Date(),
            lastCheck: lastCheck,
            apps: allApps.map(CachedApp.init),
            updates: updates.map(CachedUpdate.init),
            developers: developers,
            releaseDates: releaseDates
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(cached) else { return }
        try? data.write(to: Self.cacheURL, options: .atomic)
    }

    var isBusy: Bool {
        phase.isRunning || installs.values.contains { !$0.finished }
    }

    var autoInstallableCount: Int {
        updates.filter { $0.canAutoInstall }.count
    }

    // MARK: - 忽略规则

    /// 设置变化后立即从已有结果里摘掉被忽略的条目，不用等下一轮检测
    private func applyIgnores() {
        allApps.removeAll { ignoredBundleIds.contains($0.bundleId) || Self.isStoreManaged($0) }
        updates.removeAll { update in
            if ignoredBundleIds.contains(update.app.bundleId) { return true }
            if skipAppStore && update.channel == .appStore { return true }
            return false
        }
    }

    func ignore(app: InstalledApp) {
        ignoredApps[app.bundleId] = app.name
        appendLog("已忽略：\(app.name)")
        saveCache()
    }

    func unignore(bundleId: String) {
        let name = ignoredApps[bundleId] ?? bundleId
        ignoredApps.removeValue(forKey: bundleId)
        appendLog("已恢复检查：\(name)")
        saveCache()
    }

    /// 卸载完成后把它从列表里摘掉
    func forget(app: InstalledApp) {
        allApps.removeAll { $0.id == app.id }
        developers.removeValue(forKey: app.id)
        updates.removeAll { $0.app.id == app.id }
        installs.removeValue(forKey: app.id)
        ignoredApps.removeValue(forKey: app.bundleId)
        appendLog("已卸载：\(app.name)")
        saveCache()
    }

    /// 供 UI 展示「已忽略的 App」列表
    var ignoredAppNames: [(id: String, name: String)] {
        ignoredApps.map { (id: $0.key, name: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - 检测

    /// 启动时调用：先沿用上次结果，只有「从没扫过」或「距上次超过 6 小时」才重新扫描
    func checkIfNeeded() async {
        if phase.isRunning { return }

        // 一次结果都没有（首次启动 / 缓存被清）才立刻扫描
        guard !allApps.isEmpty else {
            await checkAll()
            return
        }

        guard let last = lastCheck else { return }
        let age = Date().timeIntervalSince(last)
        guard age > 6 * 3600 else { return }   // 6 小时内直接用上次结果，不动后台

        // 先让界面稳定显示上次结果，再在后台静默刷新
        try? await Task.sleep(nanoseconds: 15 * 1_000_000_000)
        guard !phase.isRunning else { return }
        await checkAll()
    }

    func checkAll() async {
        guard !phase.isRunning else { return }
        errorBanner = nil
        // 不清空已有结果：扫描期间界面继续显示上次数据，扫完再整体替换
        phase = .scanning
        activity = "正在扫描已安装的应用…"

        // 扫描要遍历目录、读 Info.plist 和 Mach-O 头，丢到后台线程跑，别占着主线程
        let scanned = await Task.detached(priority: .userInitiated) { AppScanner.scan() }.value
        let apps = scanned.filter { !ignoredBundleIds.contains($0.bundleId) && !Self.isStoreManaged($0) }
        allApps = apps

        if !hasLoadedMAS {
            masIDs = await Self.loadMasIDs()
            hasLoadedMAS = true
        }

        phase = .checking(done: 0, total: apps.count)
        // 清掉上一轮已完成的安装记录，保留正在进行的
        installs = installs.filter { !$0.value.finished }
        var found: [AppUpdate] = []
        let batch = 14
        var index = 0
        let skipStore = skipAppStore

        while index < apps.count {
            let upper = min(index + batch, apps.count)
            let slice = Array(apps[index..<upper])
            await withTaskGroup(of: (String, EvaluateOutcome).self) { group in
                for app in slice {
                    group.addTask { [masIDs] in
                        let outcome = await Self.evaluate(app: app, masIDs: masIDs, skipStore: skipStore)
                        return (app.id, outcome)
                    }
                }
                for await (id, outcome) in group {
                    if let result = outcome.update { found.append(result) }
                    if let date = outcome.releaseDate { self.releaseDates[id] = date }
                }
            }
            index = upper
            phase = .checking(done: index, total: apps.count)
            activity = "正在核对已装应用 \(index)/\(apps.count)"
        }

        updates = found.sorted {
            $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending
        }
        await resolveDevelopers(apps)
        phase = .finished
        activity = ""
        lastCheck = Date()
        saveCache()
        appendLog("检测完成：\(apps.count) 个应用，\(updates.count) 个可更新")

        // 有新版本就发一条系统通知；自动更新开着时反正会自己装好，不再打扰
        if !autoUpdateApps { Notifier.shared.updatesFound(updates) }

        // 包大小靠网络探测，不阻塞列表出现：先出结果，再逐条补上
        let pendingSizes = updates
        Task { await self.resolvePackageSizes(pendingSizes) }

        if autoUpdateApps { await runAutoUpdates() }
    }

    /// 自动更新：把能一键装的（GitHub / Homebrew / 官网直链）逐个装掉，App Store 的只记一笔
    func runAutoUpdates() async {
        guard autoUpdateApps, !autoRunning else { return }
        // 自身更新会重启应用，绝不自动做，等用户自己点「更新」
        let selfId = Bundle.main.bundleIdentifier
        let selfUpdate = updates.first { $0.app.bundleId == selfId }
        let installable = updates.filter { $0.canAutoInstall && $0.app.bundleId != selfId }
        let storeOnly = updates.filter { !$0.canAutoInstall && $0.app.bundleId != selfId }
        if let selfUpdate {
            appendLog("自动更新：应用搭自身有 \(selfUpdate.latestVersion) 可更新，需要时单独点它的「更新」")
        }
        guard !installable.isEmpty else {
            if !storeOnly.isEmpty {
                appendLog("自动更新：\(storeOnly.count) 个更新需手动处理（App Store 或缺少安装包）")
            }
            return
        }
        autoRunning = true
        appendLog("自动更新：开始处理 \(installable.count) 个更新")
        for update in installable {
            if !autoUpdateApps { break }
            await install(update)
        }
        let failed = installable.filter { installs[$0.id]?.failed == true }.count
        appendLog(failed == 0
            ? "自动更新：本轮完成"
            : "自动更新：本轮完成，\(failed) 个失败，详见日志")
        autoRunning = false
        if !storeOnly.isEmpty {
            appendLog("自动更新：另有 \(storeOnly.count) 个需在 App Store 或官网手动更新")
        }
    }

    /// 补全开发者名字（查过的不再重复查，结果随缓存落盘）
    func resolveDevelopers(_ apps: [InstalledApp]) async {
        // 空串是「查过但取不到」的历史结果，允许重新查（例如补上了仓库属主回退）
        let pending = apps.filter {
            let cached = developers[$0.id] ?? ""
            // 空串＝以前没查到；带 @ 的是旧规则留下的邮箱名；占位横线是更早的「取不到」，都重查一遍
            if cached.isEmpty || cached.contains("@") { return true }
            return cached == "-" || cached == "—"
        }
        guard !pending.isEmpty else { return }
        var index = 0
        while index < pending.count {
            let upper = min(index + 6, pending.count)
            let slice = Array(pending[index..<upper])
            await withTaskGroup(of: (String, String?).self) { group in
                for app in slice {
                    group.addTask { (app.id, await AppDeveloper.detect(app)) }
                }
                for await (id, name) in group {
                    developers[id] = name ?? ""
                }
            }
            index = upper
        }
    }

    /// 补全每个更新的安装包字节数（GitHub 附件已带，其余 HEAD 探测；失败就不显示）
    func resolvePackageSizes(_ list: [AppUpdate]) async {
        let pending: [(id: String, url: String)] = list.compactMap { update in
            guard update.displayBytes == nil,
                  let url = update.downloadURL, !url.isEmpty else { return nil }
            return (update.id, url)
        }
        guard !pending.isEmpty else { return }

        // 一次建 id→下标字典，回写时 O(1) 定位，避免逐条 firstIndex 的 O(n²)
        let indexById = Dictionary(uniqueKeysWithValues: updates.enumerated().map { ($0.element.id, $0.offset) })

        var index = 0
        while index < pending.count {
            let upper = min(index + 6, pending.count)
            let slice = Array(pending[index..<upper])
            await withTaskGroup(of: (String, Int64?).self) { group in
                for item in slice {
                    group.addTask { (item.id, await PackageSize.resolve(item.url)) }
                }
                for await (id, bytes) in group {
                    guard let bytes, bytes > 0 else { continue }
                    if let i = indexById[id] {
                        updates[i].packageSize = bytes
                    }
                }
            }
            index = upper
        }
        saveCache()
    }

    private static func loadMasIDs() async -> Set<String> {
        let masPath = "/opt/homebrew/bin/mas"
        guard FileManager.default.fileExists(atPath: masPath) else { return [] }
        let r = await Shell.run(masPath, ["list"])
        guard r.code == 0 else { return [] }
        var ids = Set<String>()
        for line in r.output.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if let first = parts.first, let id = Int(first) {
                ids.insert(String(id))
            }
        }
        return ids
    }

    nonisolated static func storeLookup(app: InstalledApp, skip: Bool) async -> StoreLookup? {
        if skip { return nil }
        return await AppStoreChecker.lookup(bundleId: app.bundleId)
    }

    /// App Store 下载的应用（含 iPad 应用）一律不出现在应用搭里
    nonisolated static func isStoreManaged(_ app: InstalledApp) -> Bool {
        if AppScanner.isIOSWrapper(app.path) { return true }
        return FileManager.default.fileExists(
            atPath: app.path.appendingPathComponent("Contents/_MASReceipt/receipt").path
        )
    }

    nonisolated static func evaluate(app: InstalledApp, masIDs: Set<String>, skipStore: Bool = false) async -> EvaluateOutcome {
        // iOS 应用（Wrapper 结构）只能从 App Store 更新，桌面渠道查到的一定是另一个发行版，直接不参与比对
        if AppScanner.isIOSWrapper(app.path) { return EvaluateOutcome(update: nil, releaseDate: nil) }

        // App Store 装的应用（带 _MASReceipt）只能用商店更新，
        // 同名的 Homebrew / 官网直装版属于另一个发行渠道，版本号不可比，不能拿来提示"有新版本"
        let isMasApp = FileManager.default.fileExists(
            atPath: app.path.appendingPathComponent("Contents/_MASReceipt/receipt").path
        )

        // 没有商店收据但上游有开源仓库的应用，属于 GitHub 发行版：
        // 商店里那份是另一个安装包，装不上也替不了，干脆不走商店渠道
        let foreignStore = !isMasApp && GitHubChecker.repo(for: app) != nil

        async let storeAsync: StoreLookup? = foreignStore ? nil : storeLookup(app: app, skip: skipStore)
        async let sparkleAsync: AppcastEntry? = isMasApp ? nil : sparkleEntry(for: app)
        async let brewAsync: AppUpdate? = isMasApp ? nil : brewCandidate(app: app)
        async let githubAsync: GHRelease? = isMasApp ? nil : githubRelease(for: app)

        let store = await storeAsync
        let sparkle = await sparkleAsync
        let brew = await brewAsync
        let github = await githubAsync

        // 收集各渠道可比条目：远端更新（newer）或同版本（same）都保留，
        // 同版本条目用于取「当前版本的发布时间」供已是最新页展示与排序
        var raw: [(rel: VersionRelation, update: AppUpdate)] = []

        if !foreignStore, let store {
            let rel = compareVersions(local: app.version, remote: store.version)
            if rel != .older && rel != .unknown {
                let isMasInstalled = isMasApp || (!store.trackId.isEmpty && masIDs.contains(store.trackId))
                raw.append((rel, AppUpdate(
                    app: app,
                    latestVersion: store.version,
                    channel: .appStore,
                    storeID: store.trackId,
                    caskToken: nil,
                    downloadURL: nil,
                    pageURL: store.pageURL,
                    // App Store 应用只能由商店自己安装，第三方无法静默替换，按钮统一走「去商店更新」
                    canAutoInstall: false,
                    note: isMasInstalled ? "App Store 应用，可一键打开商店更新列表" : "该应用不是在 App Store 下载的，需手动更新",
                    releaseNotes: store.releaseNotes,
                    packageSize: store.fileSize,
                    releasedAt: store.releaseDate
                )))
            }
        }

        if let brew { raw.append((.newer, brew)) }

        if let sparkle, !sparkle.shortVersion.isEmpty {
            let rel = compareVersions(local: app.version, remote: sparkle.shortVersion)
            if rel != .older && rel != .unknown {
                let hasDownload = sparkle.downloadURL != nil
                let sparkleSize = await sizeOf(sparkle.downloadURL)
                raw.append((rel, AppUpdate(
                    app: app,
                    latestVersion: sparkle.shortVersion,
                    channel: .sparkle,
                    storeID: nil,
                    caskToken: nil,
                    downloadURL: sparkle.downloadURL,
                    pageURL: sparkle.homepage,
                    canAutoInstall: hasDownload,
                    note: hasDownload ? "官网直链，可自动下载安装" : "仅检测到版本，需手动下载",
                    releaseNotes: sparkle.notes,
                    packageSize: sparkleSize,
                    releasedAt: sparkle.pubDate
                )))
            }
        }

        if let github {
            let rel = compareVersions(local: app.version, remote: github.version)
            if rel != .older && rel != .unknown {
                let hasAsset = github.assetURL?.isEmpty == false
                // API 被限流走网页兜底时拿不到附件字节数，这里补一次（?? 右边不能放 await）
                let githubSize: Int64?
                if let known = github.assetSize {
                    githubSize = known
                } else {
                    githubSize = await sizeOf(github.assetURL)
                }
                raw.append((rel, AppUpdate(
                    app: app,
                    latestVersion: github.version,
                    channel: .github,
                    storeID: nil,
                    caskToken: nil,
                    downloadURL: github.assetURL,
                    pageURL: github.pageURL,
                    canAutoInstall: hasAsset,
                    note: hasAsset ? "GitHub Release 直链，可自动下载安装" : "该 Release 没有安装包附件，需到 GitHub 手动下载",
                    releaseNotes: github.notes,
                    sha256: github.assetSHA256,
                    assetSize: githubSize,
                    releasedAt: github.releasedAt
                )))
            }
        }

        // 挑更新候选：仅远端更新的条目
        let chosen = Self.pickUpdate(updatable: raw.filter { $0.rel == .newer }.map(\.update))

        // 当前版本发布时间：优先更新候选自带日期，否则取同版本条目日期（按渠道优先级）
        let releaseDate = chosen?.releasedAt
            ?? raw.filter { $0.rel == .same }
            .sorted { channelPriority($0.update.channel) < channelPriority($1.update.channel) }
            .first?.update.releasedAt

        return EvaluateOutcome(update: chosen, releaseDate: releaseDate)
    }

    /// 从更新候选里按版本高低 / 可一键装 / 渠道优先级挑一条
    private nonisolated static func pickUpdate(updatable: [AppUpdate]) -> AppUpdate? {
        guard !updatable.isEmpty else { return nil }
        var sorted = updatable
        sorted.sort { a, b in
            // 版本高的排前面：b 比 a 新（.newer）说明 a 更旧，a 不能排在前面
            let rel = compareVersions(local: a.latestVersion, remote: b.latestVersion)
            if rel == .newer { return false }
            if rel == .older { return true }
            // 版本相同时，优先能一键装的
            if a.canAutoInstall != b.canAutoInstall { return a.canAutoInstall }
            return channelPriority(a.channel) < channelPriority(b.channel)
        }
        return sorted.first
    }

    nonisolated static func channelPriority(_ c: UpdateChannel) -> Int {
        switch c {
        case .appStore: return 0
        case .github: return 1
        case .homebrew: return 2
        case .sparkle: return 3
        case .manual: return 4
        }
    }

    /// 自研 App 从 GitHub Releases 检测版本
    nonisolated static func githubRelease(for app: InstalledApp) async -> GHRelease? {
        guard let repo = GitHubChecker.repo(for: app) else { return nil }
        return await GitHubChecker.latest(repo: repo)
    }

    /// 顺带取一下安装包大小，取不到返回 nil（不显示）
    nonisolated static func sizeOf(_ urlString: String?) async -> Int64? {
        guard let urlString, !urlString.isEmpty else { return nil }
        return await PackageSize.resolve(urlString)
    }

    nonisolated static func sparkleEntry(for app: InstalledApp) async -> AppcastEntry? {
        guard let feed = app.feedURL, !feed.isEmpty else { return nil }
        return await SparkleChecker.latest(from: feed)
    }

    nonisolated static func brewCandidate(app: InstalledApp) async -> AppUpdate? {
        guard HomebrewChecker.isAvailable else { return nil }

        let base = app.path.deletingPathExtension().lastPathComponent
        let hasAsciiWord = base.contains { $0.isASCII && $0.isLetter }
        if !hasAsciiWord && HomebrewChecker.knownTokens[base] == nil {
            return nil   // 纯中文且无映射，不做无意义的猜测
        }

        for token in HomebrewChecker.guessTokens(for: app).prefix(3) {
            guard let cask = await HomebrewChecker.fetchCask(token: token) else { continue }
            guard HomebrewChecker.matches(cask: cask, app: app) else { continue }

            let remote = primaryCaskVersion(cask.version)
            guard compareVersions(local: app.version, remote: remote) == .newer else { return nil }
            guard isVersionJumpPlausible(local: app.version, remote: remote) else { return nil }

            let canAuto = !cask.isPkg && (cask.downloadURL?.isEmpty == false)
            let caskSize = await sizeOf(cask.downloadURL)
            return AppUpdate(
                app: app,
                latestVersion: remote,
                channel: .homebrew,
                storeID: nil,
                caskToken: cask.token,
                downloadURL: cask.downloadURL,
                pageURL: cask.homepage,
                canAutoInstall: canAuto,
                note: cask.isPkg
                    ? "安装包需要管理员密码，建议打开官网手动安装"
                    : (canAuto ? "官方安装包直链，可自动下载安装" : "未找到可直接下载的安装包"),
                sha256: cask.sha256,
                packageSize: caskSize,
                releasedAt: await HomebrewChecker.releaseDate(for: cask)
            )
        }
        return nil
    }

    // MARK: - 安装

    /// 正在被用户取消的安装任务
    private var cancelledIds: Set<String> = []

    /// 取消一个正在下载/安装的任务：中断 curl、清掉状态回到「更新」按钮
    func cancel(_ update: AppUpdate) {
        guard let state = installs[update.id], !state.finished else { return }
        cancelledIds.insert(update.id)
        Installer.CurlDownloader.cancel(tag: update.app.id)
        installs[update.id]?.phase = "正在取消…"
        appendLog("⏹ \(update.app.name) 正在取消…")
        InstallLog.write("⏹ 用户取消了 \(update.app.name) 的下载")
    }

    func install(_ update: AppUpdate, interactive: Bool = true) async {
        if let state = installs[update.id], !state.finished { return }

        Installer.CurlDownloader.reset(update.app.id)
        installs[update.id] = InstallState(id: update.id, phase: "准备中…", fraction: nil)
        appendLog("▶︎ 开始更新 \(update.app.name)：\(update.app.version) → \(update.latestVersion)")
        InstallLog.trimIfNeeded()
        InstallLog.write("▶︎ 开始更新 \(update.app.name)：\(update.app.version) → \(update.latestVersion)（\(update.channel.rawValue)）")

        do {
            // 自身不能走普通安装流程（那个会先杀掉自己再写盘），交给 SelfUpdate 的延迟替换脚本
            if update.app.bundleId == Bundle.main.bundleIdentifier {
                try await installSelf(update)
                return
            }
            switch update.channel {
            case .appStore:
                try await installFromAppStore(update)
                return
            case .homebrew:
                try await installFromHomebrew(update, allowAdmin: interactive)
            case .sparkle:
                try await installFromSparkle(update, allowAdmin: interactive)
            case .github:
                try await installFromGitHub(update, allowAdmin: interactive)
            case .manual:
                if let page = update.pageURL, let url = URL(string: page) {
                    NSWorkspace.shared.open(url)
                }
                installs[update.id]?.phase = "已打开下载页"
                installs[update.id]?.finished = true
                return
            }
        } catch {
            var wasCancelled = cancelledIds.remove(update.id) != nil
            if let e = error as? InstallError, case .cancelled = e { wasCancelled = true }
            if wasCancelled {
                installs[update.id] = nil
                appendLog("⏹ 已取消 \(update.app.name) 的更新")
                InstallLog.write("⏹ 已取消 \(update.app.name) 的更新，未做任何改动")
                return
            }
            installs[update.id]?.failed = true
            installs[update.id]?.finished = true
            installs[update.id]?.phase = "失败"
            InstallLog.write("✗ \(update.app.name) \(update.app.version) → \(update.latestVersion) [\(update.channel.rawValue)] 失败：\(error.localizedDescription)")
            if update.channel == .appStore, let sid = update.storeID {
                installs[update.id]?.message = "已打开 App Store，请在商店内完成更新"
                appendLog("✗ \(update.app.name) 无法自动更新，已打开 App Store 页面")
                Installer.openAppStorePage(trackId: sid)
            } else {
                installs[update.id]?.message = error.localizedDescription
                appendLog("✗ \(update.app.name) 更新失败：\(error.localizedDescription)")
            }
            return
        }

        // 成功后核对本地版本，必须是真装上了才算成功
        if cancelledIds.remove(update.id) != nil {
            installs[update.id] = nil
            appendLog("⏹ 已取消 \(update.app.name) 的更新")
            InstallLog.write("⏹ 已取消 \(update.app.name) 的更新")
            return
        }
        let newVersion = Installer.readVersion(update.app.path) ?? update.latestVersion
        // 只要本地版本达到目标（相等也算成功），就算装上了；只有仍低于目标才算失败
        let upgraded = compareVersions(local: newVersion, remote: update.latestVersion) != .older
        if !upgraded {
            installs[update.id]?.finished = true
            installs[update.id]?.failed = true
            installs[update.id]?.phase = "未能更新"
            InstallLog.write("✗ \(update.app.name) 安装后版本仍为 \(newVersion)，未达到 \(update.latestVersion)")
            if update.channel == .appStore, let sid = update.storeID {
                installs[update.id]?.message = "请在 App Store 中完成更新（已打开商店页面）"
                appendLog("✗ \(update.app.name) 未能自动更新，已打开 App Store 页面")
                Installer.openAppStorePage(trackId: sid)
            } else {
                installs[update.id]?.message = "安装后版本仍为 \(newVersion)"
                appendLog("✗ \(update.app.name) 安装后版本仍为 \(newVersion)，未达到 \(update.latestVersion)")
            }
            return
        }

        installs[update.id]?.finished = true
        installs[update.id]?.failed = false
        installs[update.id]?.phase = "已更新到 \(newVersion)"
        installs[update.id]?.fraction = 1
        appendLog("✓ \(update.app.name) 已更新到 \(newVersion)")

        updates.removeAll { $0.id == update.id }
        if let idx = allApps.firstIndex(where: { $0.id == update.app.id }) {
            let old = allApps[idx]
            allApps[idx] = InstalledApp(
                id: old.id, name: old.name, bundleId: old.bundleId,
                version: newVersion, build: old.build, path: old.path, feedURL: old.feedURL,
                modifiedDate: Date()
            )
        }
        saveCache()
    }

    /// 更新「应用搭」自身：下包、校验后交给后台脚本等本进程退出再替换，最后自动重开
    private func installSelf(_ update: AppUpdate) async throws {
        guard let url = update.downloadURL, !url.isEmpty else {
            if let page = update.pageURL, let u = URL(string: page) {
                NSWorkspace.shared.open(u)
            }
            installs[update.id]?.phase = "已打开 GitHub 页面"
            throw InstallError.downloadFailed("该 Release 没有 zip 安装包，已打开发布页手动下载")
        }
        let info = SelfReleaseInfo(
            version: update.latestVersion,
            pageURL: update.pageURL ?? "https://github.com/\(SelfUpdate.repo)/releases",
            zipURL: url,
            notes: update.releaseNotes
        )
        try await SelfUpdate.install(info) { [weak self] phase in
            Task { @MainActor in self?.installs[update.id]?.phase = phase }
        }
        installs[update.id]?.fraction = 1
        installs[update.id]?.finished = true
        installs[update.id]?.failed = false
        installs[update.id]?.phase = "正在替换并重新打开…"
        appendLog("✓ 应用搭 \(update.latestVersion) 已下载完成，即将退出以替换自身")
        InstallLog.write("✓ 应用搭 \(update.app.version) → \(update.latestVersion) 已下载，交给替换脚本")
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        NSApp.terminate(nil)
    }

    private func installFromAppStore(_ update: AppUpdate) async throws {
        // App Store 应用的安装由商店自己完成，第三方无法静默替换（mas 在 macOS 27 上已失效，返回 0 却不安装）
        // 这里做最省事的一步：直接打开商店的更新列表，用户点一次「全部更新」即可
        installs[update.id]?.phase = "已打开 App Store 更新页"
        installs[update.id]?.finished = true
        installs[update.id]?.failed = false
        installs[update.id]?.message = "App Store 应用需由商店安装，已打开更新列表，点「全部更新」即可"
        appendLog("→ \(update.app.name)：已打开 App Store 更新列表，点「全部更新」完成")
        Installer.openAppStoreUpdates()
    }

    private func installFromHomebrew(_ update: AppUpdate, allowAdmin: Bool) async throws {
        guard let url = update.downloadURL, !url.isEmpty else {
            throw InstallError.downloadFailed("缺少官方安装包地址")
        }
        installs[update.id]?.phase = "正在下载官方安装包…"
        _ = try await Installer.installArchive(
            app: update.app,
            downloadURL: url,
            expectedVersion: update.latestVersion,
            expectedSHA256: update.sha256,
            allowAdmin: allowAdmin
        ) { phase, fraction in
            Task { @MainActor in
                self.installs[update.id]?.phase = phase
                self.installs[update.id]?.fraction = fraction
            }
        }
    }

    private func installFromSparkle(_ update: AppUpdate, allowAdmin: Bool) async throws {
        guard let url = update.downloadURL else {
            throw InstallError.downloadFailed("缺少下载直链")
        }
        _ = try await Installer.installArchive(
            app: update.app,
            downloadURL: url,
            expectedVersion: update.latestVersion,
            expectedBytes: update.displayBytes,
            allowAdmin: allowAdmin
        ) { phase, fraction in
            Task { @MainActor in
                self.installs[update.id]?.phase = phase
                self.installs[update.id]?.fraction = fraction
            }
        }
    }

    private func installFromGitHub(_ update: AppUpdate, allowAdmin: Bool) async throws {
        guard let url = update.downloadURL, !url.isEmpty else {
            if let page = update.pageURL, let u = URL(string: page) {
                NSWorkspace.shared.open(u)
            }
            installs[update.id]?.phase = "已打开 GitHub 页面"
            throw InstallError.downloadFailed("该 Release 没有 dmg / zip 附件，已打开 GitHub 页面手动下载")
        }
        installs[update.id]?.phase = "正在下载 Release 附件…"
        _ = try await Installer.installArchive(
            app: update.app,
            downloadURL: url,
            expectedVersion: update.latestVersion,
            expectedSHA256: update.sha256,
            expectedBytes: update.displayBytes,
            allowAdmin: allowAdmin
        ) { phase, fraction in
            Task { @MainActor in
                self.installs[update.id]?.phase = phase
                self.installs[update.id]?.fraction = fraction
            }
        }
    }

    // MARK: - 多选更新队列

    var batchActive: Bool { batchTotal > 0 }

    func isSelected(_ update: AppUpdate) -> Bool { selected.contains(update.id) }

    func toggleSelect(_ update: AppUpdate) {
        if selected.contains(update.id) { selected.remove(update.id) } else { selected.insert(update.id) }
    }

    /// 把当前列表里所有能一键装的勾上
    func selectAllInstallable() {
        selected = Set(updates.filter { $0.canAutoInstall }.map(\.id))
    }

    func clearSelection() { selected.removeAll() }

    /// 串行更新勾选的条目，顺序与列表一致；系统目录里的应用需要密码，跳过并提示
    func installSelected() async {
        guard !batchActive else { return }
        let targets = updates.filter { selected.contains($0.id) && $0.canAutoInstall }
        guard !targets.isEmpty else {
            errorBanner = "勾选的应用里没有可一键更新的，需到官网或商店手动更新"
            return
        }
        let auto = targets.filter { !Installer.needsAdmin(for: $0.app) }
        if auto.count < targets.count {
            appendLog("→ \(targets.count - auto.count) 个应用装在系统目录，自动更新需要管理员授权，已跳过，可单独点更新")
        }
        // 应用搭自己的更新会重启本进程，不能混在批量队列里，放最后单独点
        let selfId = Bundle.main.bundleIdentifier
        let batchable = auto.filter { $0.app.bundleId != selfId }
        if batchable.count < auto.count {
            appendLog("→ 应用搭自身的更新会重启应用，请单独点它的「更新」")
        }
        guard !batchable.isEmpty else {
            errorBanner = "勾选的都是应用搭自身或需管理员授权的应用，请单独点更新"
            return
        }
        batchTotal = batchable.count
        batchIndex = 0
        for update in batchable {
            batchIndex += 1
            await install(update, interactive: false)
        }
        selected.subtract(batchable.map(\.id))
        batchTotal = 0
        batchIndex = 0
    }

    func installAll() async {
        let targets = updates.filter { $0.canAutoInstall }
        let auto = targets.filter { !Installer.needsAdmin(for: $0.app) }
        let skipped = targets.count - auto.count
        if skipped > 0 {
            appendLog("→ \(skipped) 个应用装在系统目录，自动更新需要管理员授权，已跳过，可单独点更新")
        }
        let selfId = Bundle.main.bundleIdentifier
        let installable = auto.filter { $0.app.bundleId != selfId }
        if installable.count < auto.count {
            appendLog("→ 应用搭自身的更新会重启应用，已在最后单独处理")
        }
        for update in installable {
            await install(update, interactive: false)
        }
        // 自身放最后：它一退出，前面的队列就跑不完了
        for update in auto where update.app.bundleId == selfId {
            await install(update, interactive: false)
        }
    }

    // MARK: - 日志

    func appendLog(_ line: String) {
        let stamp = Self.timeFormatter.string(from: Date())
        logs.append("[\(stamp)] \(line)")
        if logs.count > 500 { logs.removeFirst(logs.count - 500) }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}
