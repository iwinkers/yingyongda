import Foundation
import AppKit
import CryptoKit

/// 清理板块的一条记录（孤立文件 / 安装包 / 重复文件 / 大文件…）
struct CleanItem: Identifiable, Hashable, Codable {
    let id: String
    let name: String
    let path: String
    let size: Int64
    let detail: String

    var url: URL { URL(fileURLWithPath: path) }
}

enum Cleanup {
    static let fm = FileManager.default

    /// 把 /Users/xxx 缩成 ~，路径更短更好比较
    static func tildePath(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    private static let sizeFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useMB, .useGB, .useKB]
        return f
    }()

    static func humanSize(_ bytes: Int64) -> String {
        sizeFormatter.string(fromByteCount: bytes)
    }

    // MARK: - 体积

    /// 递归统计目录/文件占用（用磁盘分配大小，和 Finder 显示更接近）
    static func size(of url: URL) -> Int64 {
        // 实测：NSFileManager 内部走 FTS 批量取属性，比逐条 readdir+lstat 更快（9.1 s vs 13.9 s），这里保持原实现
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        if let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true {
            return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
        }
        guard let en = fm.enumerator(at: url,
                                     includingPropertiesForKeys: Array(keys),
                                     options: [],
                                     errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in en {
            guard let v = try? f.resourceValues(forKeys: keys), v.isRegularFile == true else { continue }
            total += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? v.fileSize ?? 0)
        }
        return total
    }

    // MARK: - 已安装应用

    static func installedBundleIds() -> Set<String> {
        var ids = Set<String>()
        for app in AppScanner.scan() {
            let id = app.bundleId.lowercased()
            if !id.isEmpty { ids.insert(id) }
        }
        // 再补充 /Applications 里所有 Info.plist 的 CFBundleIdentifier（AppScanner 可能漏掉非标准包）
        for root in ["/Applications", NSHomeDirectory() + "/Applications"] {
            guard let kids = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for k in kids where k.hasSuffix(".app") {
                let plist = "\(root)/\(k)/Contents/Info.plist"
                if let d = NSDictionary(contentsOfFile: plist),
                   let id = d["CFBundleIdentifier"] as? String {
                    ids.insert(id.lowercased())
                }
            }
        }
        return ids
    }

    /// 反向域名风格的前缀，用来把 "default.store"、"pb_debug.bin" 这类非应用目录挡在外面
    private static let bundlePrefixes: Set<String> = [
        "com", "org", "net", "io", "dev", "cn", "me", "app", "co", "gg", "tv", "xyz",
        "ai", "cloud", "studio", "mac", "osx", "run", "so", "fun", "live", "pro", "top",
        "info", "tech", "site", "space", "website", "us", "uk", "de", "jp", "edu", "gov",
        "cc", "sh", "page", "link", "online", "world", "company", "tools", "software"
    ]

    static func looksLikeBundleId(_ name: String) -> Bool {
        let s = name.lowercased()
        guard s.count > 4, !s.contains(" ") else { return false }
        let parts = s.split(separator: ".")
        guard parts.count >= 2 else { return false }
        guard bundlePrefixes.contains(String(parts[0])) else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_")
        for p in parts where p.unicodeScalars.contains(where: { !allowed.contains($0) }) {
            return false
        }
        return true
    }

    // MARK: - 扫描结果缓存（在栏目间来回切时不重复扫盘）

    private static let scanLock = NSLock()
    private static var scanCache: [String: (Date, [CleanItem])] = [:]
    private static var groupCache: (Date, [DuplicateGroup])?
    private static let scanTTL: TimeInterval = 300

    /// 清理完一批文件后要让缓存失效，否则切回来还看得见旧列表
    static func invalidateScanCache() {
        scanLock.lock()
        scanCache.removeAll()
        groupCache = nil
        junkCache = nil
        scanLock.unlock()
    }

    private static func cachedScan(_ key: String, _ work: () -> [CleanItem]) -> [CleanItem] {
        scanLock.lock()
        if let hit = scanCache[key], Date().timeIntervalSince(hit.0) < scanTTL {
            scanLock.unlock()
            return hit.1
        }
        scanLock.unlock()
        let result = work()
        scanLock.lock(); scanCache[key] = (Date(), result); scanLock.unlock()
        return result
    }

    /// 用 POSIX readdir + lstat 遍历目录，替代 FileManager.enumerator。
    /// enumerator 会把每个文件的 URL 与资源值缓存起来，几万个文件就能吃到 800 MB；
    /// 这里只回传路径、大小、修改时间，内存基本恒定。visit 返回 false 可中途停止。
    static func walkFiles(root: String, visit: (String, Int64, Date) -> Bool) {
        let packageExts: Set<String> = ["app", "framework", "bundle", "plugin", "appex",
                                        "xcodeproj", "xcworkspace", "playground", "photoslibrary"]
        var stack: [String] = [root]
        while let current = stack.popLast() {
            guard let dir = opendir(current) else { continue }
            while let entry = readdir(dir) {
                let name = withUnsafePointer(to: entry.pointee.d_name) { raw in
                    raw.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) }
                }
                if name == "." || name == ".." || name.hasPrefix(".") { continue }
                let full = current + "/" + name
                var st = stat()
                if lstat(full, &st) != 0 { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFDIR {
                    // 与原 enumerator 的 skipsPackageDescendants 保持一致：不钻进 .app 这类包里
                    let dirExt = (name as NSString).pathExtension.lowercased()
                    if !packageExts.contains(dirExt) { stack.append(full) }
                } else if mode == S_IFREG {
                    let mtime = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
                    if !visit(full, Int64(st.st_size), mtime) {
                        closedir(dir)
                        return
                    }
                }
            }
            closedir(dir)
        }
    }

    // MARK: - 孤立文件

    /// 递归累加「实际占用」（st_blocks × 512，口径和 du 一致），不去 .app 这类包外。
    /// 比 fork 一个 du 进程轻得多，多个包并行跑时能明显缩短体检首次耗时。
    static func allocatedSize(_ root: String, stopAbove limit: Int64 = Int64.max) -> Int64 {
        var total: Int64 = 0
        var stack: [String] = [root]
        while let current = stack.popLast() {
            guard let dir = opendir(current) else { continue }
            while let entry = readdir(dir) {
                let name = withUnsafePointer(to: entry.pointee.d_name) { raw in
                    raw.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) }
                }
                if name == "." || name == ".." { continue }
                let full = current + "/" + name
                var st = stat()
                if lstat(full, &st) != 0 { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFDIR {
                    stack.append(full)
                } else if mode == S_IFREG {
                    total += Int64(st.st_blocks) * 512
                    if total > limit {
                        closedir(dir)
                        return total
                    }
                }
            }
            closedir(dir)
        }
        return total
    }

    /// 应用已不在本机、但 ~/Library 里还留着的支持文件 / 缓存 / 偏好 / 容器等
    static func orphans() -> [CleanItem] {
        cachedScan("orphans") { orphansScan() }
    }

    private static func orphansScan() -> [CleanItem] {
        let installed = installedBundleIds()
        let lib = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)

        struct Target {
            let name: String
            let label: String
            let suffix: String
        }
        let targets: [Target] = [
            Target(name: "Application Support", label: "应用支持文件", suffix: ""),
            Target(name: "Caches", label: "缓存", suffix: ""),
            Target(name: "Preferences", label: "偏好设置", suffix: ".plist"),
            Target(name: "Saved Application State", label: "窗口状态", suffix: ".savedState"),
            Target(name: "Logs", label: "日志", suffix: ""),
            Target(name: "WebKit", label: "网页数据", suffix: ""),
            Target(name: "HTTPStorages", label: "网络缓存", suffix: ""),
            Target(name: "Application Scripts", label: "应用脚本", suffix: "")
        ]

        var out: [CleanItem] = []
        for t in targets {
            let dir = lib.appendingPathComponent(t.name, isDirectory: true)
            guard let kids = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for k in kids {
                var name = k.lastPathComponent
                if !t.suffix.isEmpty {
                    guard name.hasSuffix(t.suffix) else { continue }
                    name = String(name.dropLast(t.suffix.count))
                }
                let id = name.lowercased()
                guard looksLikeBundleId(id) else { continue }
                guard !id.hasPrefix("com.apple.") else { continue }
                guard id != "com.iwinkers.updateradar" else { continue }
                // 群组容器与带团队前缀的 id 归属难判断，宁可不动
                guard !id.hasPrefix("group.") else { continue }
                guard !id.hasPrefix("org.cups."), !id.hasPrefix("com.qtproject") else { continue }
                guard !installed.contains(id) else { continue }
                // 前缀命中已安装应用的（例如 com.foo.app.helper）也算有主，跳过
                if installed.contains(where: { id.hasPrefix($0 + ".") }) { continue }
                out.append(CleanItem(id: k.path,
                                     name: name,
                                     path: k.path,
                                     size: size(of: k),
                                     detail: t.label))
            }
        }
        return out.sorted { $0.size > $1.size }
    }

    // MARK: - 安装器与备份

    static func installersAndBackups() -> [CleanItem] {
        cachedScan("installers") { installersAndBackupsScan() }
    }

    private static func installersAndBackupsScan() -> [CleanItem] {
        let home = fm.homeDirectoryForCurrentUser
        let roots = [
            home.appendingPathComponent("Downloads"),
            home.appendingPathComponent("Desktop"),
            home.appendingPathComponent("Documents"),
            home.appendingPathComponent("Library/Application Support"),
            URL(fileURLWithPath: "/Users/Shared")
        ]
        let installExts: Set<String> = ["dmg", "pkg", "mpkg", "iso"]
        let zipKeywords = ["installer", "install", "setup", "安装"]

        var out: [CleanItem] = []
        var seen = Set<String>()
        for root in roots {
            guard fm.fileExists(atPath: root.path) else { continue }
            walkFiles(root: root.path) { path, size, mtime in
                let name = (path as NSString).lastPathComponent
                let ext = (path as NSString).pathExtension.lowercased()
                if ext == "zip" {
                    let lower = name.lowercased()
                    guard zipKeywords.contains(where: { lower.contains($0) }) else { return true }
                } else if !installExts.contains(ext) {
                    return true
                }
                guard size > 1_000_000, !seen.contains(path) else { return true }
                seen.insert(path)
                let date = mtime.formatted(date: .abbreviated, time: .omitted)
                out.append(CleanItem(id: path,
                                     name: name,
                                     path: path,
                                     size: size,
                                     detail: "安装包 · \(date)"))
                return true
            }
        }

        // 应用备份：/Applications 下 "xxx 2.app" 这类副本，以及名字带备份字样的应用
        let appDirs = ["/Applications", NSHomeDirectory() + "/Applications"]
        for dir in appDirs {
            guard let kids = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for k in kids where k.hasSuffix(".app") {
                let base = String(k.dropLast(4))
                let isCopy = base.range(of: #" \d+$"#, options: .regularExpression) != nil
                let isBackup = base.contains("备份") || base.lowercased().contains("backup")
                    || base.lowercased().contains("旧版")
                guard isCopy || isBackup else { continue }
                let p = dir + "/" + k
                guard !seen.contains(p) else { continue }
                seen.insert(p)
                out.append(CleanItem(id: p,
                                     name: k,
                                     path: p,
                                     size: size(of: URL(fileURLWithPath: p)),
                                     detail: "应用备份"))
            }
        }
        return out.sorted { $0.size > $1.size }
    }

    // MARK: - 重复项

    private static func sha256(_ url: URL) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        var hasher = SHA256()
        while true {
            let eof = autoreleasepool { () -> Bool in
                guard let data = try? h.read(upToCount: 1 << 20), !data.isEmpty else { return true }
                data.withUnsafeBytes { hasher.update(bufferPointer: $0) }
                return false
            }
            if eof { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 一组内容完全相同的文件，files[0] 是默认保留的那一份
    struct DuplicateGroup: Identifiable, Hashable {
        let id: String
        let size: Int64
        let files: [CleanItem]

        /// 除保留项外，其余都能删，可释放的空间
        var extraSize: Int64 { size * Int64(max(0, files.count - 1)) }
    }

    /// 在常用目录里找内容完全相同的文件，按组返回全部位置（含保留的那一份），方便逐份比较。
        /// 索引里只存路径字符串：之前存 URL，几万个文件时内存涨到 900 MB 以上，换字符串后只有几十 MB。
        static func duplicateGroups() -> [DuplicateGroup] {
            scanLock.lock()
            if let hit = groupCache, Date().timeIntervalSince(hit.0) < scanTTL {
                scanLock.unlock()
                return hit.1
            }
            scanLock.unlock()
            let result = duplicateGroupsScan()
            scanLock.lock(); groupCache = (Date(), result); scanLock.unlock()
            return result
        }

        private static func duplicateGroupsScan() -> [DuplicateGroup] {
            let home = fm.homeDirectoryForCurrentUser
            let roots = ["Desktop", "Downloads", "Documents", "Movies", "Music", "Pictures"]
                .map { home.appendingPathComponent($0) }

            var bySize: [Int64: [String]] = [:]
            for root in roots {
                guard fm.fileExists(atPath: root.path) else { continue }
                var budget = 40_000
                walkFiles(root: root.path) { path, size, _ in
                    budget -= 1
                    guard budget > 0 else { return false }
                    if size >= 1_000_000 { bySize[size, default: []].append(path) }
                    return true
                }
            }

            var out: [DuplicateGroup] = []
            for (size, paths) in bySize where paths.count > 1 {
                var byHash: [String: [String]] = [:]
                for p in paths {
                    let h = sha256(URL(fileURLWithPath: p))
                    guard !h.isEmpty else { continue }
                    byHash[h, default: []].append(p)
                }
                for (digest, group) in byHash where group.count > 1 {
                    let sorted = group.sorted()
                    let keeper = (sorted[0] as NSString).lastPathComponent
                    let files = sorted.map { p in
                        CleanItem(id: p,
                                  name: (p as NSString).lastPathComponent,
                                  path: p,
                                  size: size,
                                  detail: "与「\(keeper)」相同 · 共 \(group.count) 份")
                    }
                    out.append(DuplicateGroup(id: digest + "|" + (sorted.first ?? ""),
                                              size: size,
                                              files: files))
                }
            }
            return out.sorted { $0.extraSize > $1.extraSize }
        }

    /// 只列出「可删的重复份」，保留一份（命令行等场景用）
    static func duplicates() -> [CleanItem] {
        duplicateGroups().flatMap { $0.files.dropFirst() }
    }

    // MARK: - 空间占用

    struct SpaceReport: Codable {
        var total: Int64 = 0
        var free: Int64 = 0
        var dirs: [CleanItem] = []
        var bigFiles: [CleanItem] = []
        var scannedAt: Date = .distantPast

        var used: Int64 { max(0, total - free) }
    }

    // MARK: 空间占用缓存（冷启动先显示上次结果，避免空等）

    static var spaceCacheURL: URL {
        Installer.supportDir.appendingPathComponent("space.json")
    }

    static func loadSpaceCache() -> SpaceReport? {
        guard let d = try? Data(contentsOf: spaceCacheURL) else { return nil }
        return try? JSONDecoder().decode(SpaceReport.self, from: d)
    }

    static func saveSpaceCache(_ r: SpaceReport) {
        guard let d = try? JSONEncoder().encode(r) else { return }
        try? fm.createDirectory(at: Installer.supportDir, withIntermediateDirectories: true)
        try? d.write(to: spaceCacheURL, options: .atomic)
    }

    static func spaceReport() -> SpaceReport {
        var report = SpaceReport()
        let root = URL(fileURLWithPath: "/")
        if let v = try? root.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]) {
            report.total = Int64(v.volumeTotalCapacity ?? 0)
            report.free = v.volumeAvailableCapacityForImportantUsage ?? 0
        }

        let home = fm.homeDirectoryForCurrentUser
        let dirs: [(String, URL)] = [
            ("应用程序", URL(fileURLWithPath: "/Applications")),
            ("桌面", home.appendingPathComponent("Desktop")),
            ("下载", home.appendingPathComponent("Downloads")),
            ("文稿", home.appendingPathComponent("Documents")),
            ("影片", home.appendingPathComponent("Movies")),
            ("音乐", home.appendingPathComponent("Music")),
            ("图片", home.appendingPathComponent("Pictures")),
            ("系统缓存", home.appendingPathComponent("Library/Caches")),
            ("应用容器", home.appendingPathComponent("Library/Containers"))
        ]
        // 各目录体积并行统计（单线程逐个递归约 20 秒，并行后明显更快）
        var sizes = [Int64](repeating: -1, count: dirs.count)
        DispatchQueue.concurrentPerform(iterations: dirs.count) { i in
            let url = dirs[i].1
            guard fm.fileExists(atPath: url.path) else { return }
            sizes[i] = size(of: url)
        }
        for (i, d) in dirs.enumerated() where sizes[i] >= 0 {
            report.dirs.append(CleanItem(id: d.1.path, name: d.0, path: d.1.path, size: sizes[i], detail: "目录"))
        }
        report.dirs.sort { $0.size > $1.size }

        // 大文件（≥500MB），只看常用目录，避免全盘扫描太慢
        var big: [CleanItem] = []
        for name in ["Downloads", "Desktop", "Documents", "Movies"] {
            let root = home.appendingPathComponent(name)
            guard let en = fm.enumerator(at: root,
                                         includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                         errorHandler: { _, _ in true }) else { continue }
            for case let f as URL in en {
                guard let v = try? f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      v.isRegularFile == true else { continue }
                let s = Int64(v.fileSize ?? 0)
                guard s >= 500_000_000 else { continue }
                big.append(CleanItem(id: f.path, name: f.lastPathComponent, path: f.path, size: s, detail: name))
            }
        }
        report.bigFiles = big.sorted { $0.size > $1.size }
        report.scannedAt = Date()
        saveSpaceCache(report)
        return report
    }

    // MARK: - 空间占用（Peel 式分类：磁盘概览 + 分类条目 + 位置/释放方式）

    struct SpaceEntry: Identifiable, Hashable, Codable {
        var id: String
        var name: String
        var group: String
        /// 列表里的副标题，例如「由其自己的 App 或工具管理」
        var note: String
        var size: Int64
        var paths: [String]
        var howTo: String
        var movable: Bool
        var icon: String
        var isFile: Bool = false
        /// 可以在本页直接删除其内容
        var deletable: Bool = false
        /// 实际删除的位置（留空则清空 paths 里的内容）
        var clearPaths: [String] = []
        /// 删除确认里的额外说明
        var deleteNote: String = ""
    }

    struct SpaceOverview: Codable {
        var total: Int64 = 0
        var free: Int64 = 0
        var purgeable: Int64 = 0
        var used: Int64 = 0
        var entries: [SpaceEntry] = []
        var scannedAt: Date = .distantPast
        /// 没有「完全磁盘访问权限」时，「信息」附件、播客下载、沙盒缓存读不到
        var lacksDiskAccess: Bool = false
    }

    static var spaceOverviewCacheURL: URL {
        Installer.supportDir.appendingPathComponent("overview.json")
    }

    static func loadSpaceOverviewCache() -> SpaceOverview? {
        guard let d = try? Data(contentsOf: spaceOverviewCacheURL) else { return nil }
        return try? JSONDecoder().decode(SpaceOverview.self, from: d)
    }

    static func saveSpaceOverviewCache(_ r: SpaceOverview) {
        guard let d = try? JSONEncoder().encode(r) else { return }
        try? fm.createDirectory(at: Installer.supportDir, withIntermediateDirectories: true)
        try? d.write(to: spaceOverviewCacheURL, options: .atomic)
    }

    /// 沙盒 App 缓存：只累计各容器里的 Caches，不含 App 自己的用户数据
    private static func sandboxCachesSize(_ home: URL) -> Int64 {
        let root = home.appendingPathComponent("Library/Containers")
        guard let apps = try? fm.contentsOfDirectory(at: root,
                                                     includingPropertiesForKeys: [.isDirectoryKey]) else { return 0 }
        var total: Int64 = 0
        for app in apps {
            let caches = app.appendingPathComponent("Data/Library/Caches")
            if fm.fileExists(atPath: caches.path) { total += size(of: caches) }
        }
        return total
    }

    /// 磁盘容量：可用量取「重要用量」口径，与磁盘工具一致（含可清除部分）
    static func volumeInfo(for url: URL) -> (total: Int64, free: Int64, purgeable: Int64) {
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey,
                                                        .volumeAvailableCapacityForImportantUsageKey,
                                                        .volumeAvailableCapacityKey]) else {
            return (0, 0, 0)
        }
        let total = Int64(v.volumeTotalCapacity ?? 0)
        let important = v.volumeAvailableCapacityForImportantUsage ?? 0
        let plain = Int64(v.volumeAvailableCapacity ?? 0)
        return (total, important, max(0, important - plain))
    }

    /// 完全磁盘访问权限探测：「信息」附件目录能列出内容即视为已授权
    static func hasFullDiskAccess() -> Bool {
        let probe = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/Attachments")
        guard fm.fileExists(atPath: probe.path) else { return true }
        return (try? fm.contentsOfDirectory(atPath: probe.path)) != nil
    }

    static func spaceOverview() -> SpaceOverview {
        var r = SpaceOverview()
        let home = fm.homeDirectoryForCurrentUser

        let info = volumeInfo(for: URL(fileURLWithPath: "/"))
        r.total = info.total
        r.free = info.free
        r.purgeable = info.purgeable
        r.used = max(0, r.total - r.free)

        func p(_ rel: String) -> String { home.appendingPathComponent(rel).path }

        let seeds: [SpaceEntry] = [
            SpaceEntry(id: "aerials", name: "航拍墙纸", group: "媒体",
                       note: "由其自己的 App 或工具管理", size: 0,
                       paths: [p("Library/Application Support/com.apple.wallpaper/aerials/videos"),
                               "/Library/Application Support/com.apple.idleassetsd/Customer"],
                       howTo: "「系统设置」 > 「墙纸」，换一张普通墙纸后系统会分批清除。",
                       movable: false, icon: "play.rectangle",
                       deletable: true,
                       deleteNote: "删掉后系统会在切换动态墙纸时重新下载，可省 1–2 GB。"),
            SpaceEntry(id: "messages", name: "「信息」附件", group: "媒体",
                       note: "由其自己的 App 或工具管理", size: 0,
                       paths: [p("Library/Messages/Attachments")],
                       howTo: "在「信息」里删除带大附件的会话，附件会随之清除。",
                       movable: false, icon: "ellipsis.bubble",
                       deletable: true,
                       deleteNote: "旧会话里的大附件、图片将无法再打开，对话文字不受影响。"),
            SpaceEntry(id: "podcasts", name: "播客下载", group: "媒体",
                       note: "由其自己的 App 或工具管理", size: 0,
                       paths: [p("Library/Group Containers/243LU875E5.groups.com.apple.podcasts")],
                       howTo: "在「播客」里删除已下载的单集。",
                       movable: false, icon: "dot.radiowaves.left.and.right",
                       deletable: true,
                       clearPaths: [p("Library/Group Containers/243LU875E5.groups.com.apple.podcasts/Documents")],
                       deleteNote: "只删已下载的音频，订阅列表与播放进度保留，需要时可在「播客」重新下载。"),
            SpaceEntry(id: "icloud", name: "iCloud 云盘", group: "云端储存空间",
                       note: "只清理本地下载，云端文件不动", size: 0,
                       paths: [p("Library/Mobile Documents")],
                       howTo: "「系统设置」 > Apple 账户 > iCloud > 点「优化 Mac 储存空间」。",
                       movable: false, icon: "cloud"),
            SpaceEntry(id: "cachesUser", name: "隐藏的 App 缓存", group: "资源库",
                       note: "由系统与各 App 自行管理", size: 0,
                       paths: [p("Library/Caches")],
                       howTo: "删掉后 App 会自己重建，首次打开可能稍慢。",
                       movable: true, icon: "chart.bar",
                       deletable: true,
                       deleteNote: "各 App 的缓存会自动重建，首次打开个别 App 可能稍慢。"),
            SpaceEntry(id: "cachesSandbox", name: "沙盒 App 缓存", group: "资源库",
                       note: "由系统与各 App 自行管理", size: 0,
                       paths: [p("Library/Containers")],
                       howTo: "各 App 沙盒内的缓存，删掉后会自动重建。",
                       movable: true, icon: "chart.bar",
                       deletable: true,
                       deleteNote: "只清各 App 沙盒里的 Caches，App 的数据、登录状态不受影响。"),
            SpaceEntry(id: "cachesSystem", name: "App 缓存", group: "资源库",
                       note: "系统级缓存，需要管理员权限", size: 0,
                       paths: ["/Library/Caches"],
                       howTo: "系统级缓存，删除需要管理员权限，通常不必手动清理。",
                       movable: false, icon: "chart.bar")
        ]

        // 各分类体积并行统计
        var sizes = [Int64](repeating: 0, count: seeds.count)
        let snapshot = seeds
        DispatchQueue.concurrentPerform(iterations: snapshot.count) { i in
            let e = snapshot[i]
            if e.id == "cachesSandbox" {
                sizes[i] = sandboxCachesSize(home)
                return
            }
            var sum: Int64 = 0
            for path in e.paths where fm.fileExists(atPath: path) {
                sum += size(of: URL(fileURLWithPath: path))
            }
            sizes[i] = sum
        }
        for (i, e) in snapshot.enumerated() where sizes[i] > 0 {
            var item = e
            item.size = sizes[i]
            r.entries.append(item)
        }

        // 大文件（≥500 MB，只看常用目录）
        var big: [SpaceEntry] = []
        for folder in ["Downloads", "Desktop", "Documents", "Movies"] {
            let root = home.appendingPathComponent(folder)
            guard let en = fm.enumerator(at: root,
                                         includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                         errorHandler: { _, _ in true }) else { continue }
            for case let f as URL in en {
                guard let v = try? f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      v.isRegularFile == true else { continue }
                let s = Int64(v.fileSize ?? 0)
                guard s >= 500_000_000 else { continue }
                big.append(SpaceEntry(id: f.path, name: f.lastPathComponent, group: "大文件",
                                      note: "\(folder) · 500 MB 以上", size: s,
                                      paths: [f.path],
                                      howTo: "确认不再需要后移到废纸篓，仍可从废纸篓恢复。",
                                      movable: true, icon: "doc", isFile: true,
                                      deletable: true))
            }
        }
        r.entries.append(contentsOf: Array(big.sorted { $0.size > $1.size }.prefix(30)))

        r.lacksDiskAccess = !hasFullDiskAccess()
        r.scannedAt = Date()
        saveSpaceOverviewCache(r)
        return r
    }

    /// 删除某个分类占用的内容，返回实际释放的字节数
    static func clearSpaceEntry(_ e: SpaceEntry) -> (freed: Int64, failed: Int, error: String?) {
        var freed: Int64 = 0
        var failed = 0
        var firstError: String?

        func clearContents(of dir: URL) {
            guard fm.fileExists(atPath: dir.path) else { return }
            guard let kids = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                failed += 1
                if firstError == nil { firstError = "没有权限访问 \(tildePath(dir.path))" }
                return
            }
            for k in kids {
                let bytes = size(of: k)
                do {
                    try fm.removeItem(at: k)
                    freed += bytes
                } catch {
                    failed += 1
                    if firstError == nil { firstError = error.localizedDescription }
                }
            }
        }

        // 单个大文件：进废纸篓，可恢复
        if e.isFile {
            let url = URL(fileURLWithPath: e.paths[0])
            let bytes = size(of: url)
            do {
                try fm.trashItem(at: url, resultingItemURL: nil)
                freed += bytes
            } catch {
                failed += 1
                firstError = error.localizedDescription
            }
            return (freed, failed, firstError)
        }

        // 沙盒缓存：逐个容器的 Caches
        if e.id == "cachesSandbox" {
            let root = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Containers")
            if let apps = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                for app in apps {
                    clearContents(of: app.appendingPathComponent("Data/Library/Caches"))
                }
            }
            return (freed, failed, firstError)
        }

        let targets = e.clearPaths.isEmpty ? e.paths : e.clearPaths
        for path in targets {
            clearContents(of: URL(fileURLWithPath: path))
        }
        return (freed, failed, firstError)
    }

    // MARK: - 系统垃圾（缓存 / 日志 / 废纸篓 / 开发者缓存…）

    struct JunkCategory: Identifiable {
        let id: String
        let name: String
        let note: String
        /// 清空废纸篓是永久删除，其余类别统一进废纸篓
        let permanent: Bool
        let items: [CleanItem]
        var size: Int64 { items.reduce(0) { $0 + $1.size } }
    }

    private static var junkCache: (Date, [JunkCategory])?

    static func junkCategories() -> [JunkCategory] {
        // 这一页每项都要递归算体积（~1.2 s），栏目来回切换时没必要重算；清理完成后会统一失效
        scanLock.lock()
        if let hit = junkCache, Date().timeIntervalSince(hit.0) < scanTTL {
            scanLock.unlock()
            return hit.1
        }
        scanLock.unlock()
        let result = junkCategoriesScan()
        scanLock.lock(); junkCache = (Date(), result); scanLock.unlock()
        return result
    }

    private static func junkCategoriesScan() -> [JunkCategory] {
        let home = fm.homeDirectoryForCurrentUser
        var out: [JunkCategory] = []

        func add(_ id: String, _ name: String, _ note: String, permanent: Bool = false, _ urls: [URL]) {
            let existing = urls.filter { fm.fileExists(atPath: $0.path) }
            guard !existing.isEmpty else { return }
            var sizes = [Int64](repeating: 0, count: existing.count)
            DispatchQueue.concurrentPerform(iterations: existing.count) { i in
                sizes[i] = size(of: existing[i])
            }
            var items: [CleanItem] = []
            for (i, u) in existing.enumerated() where sizes[i] > 0 {
                items.append(CleanItem(id: u.path, name: u.lastPathComponent, path: u.path, size: sizes[i], detail: name))
            }
            guard !items.isEmpty else { return }
            out.append(JunkCategory(id: id, name: name, note: note, permanent: permanent, items: items))
        }

        add("caches", "应用缓存", "~/Library/Caches · 删掉后应用会自己重建，首次打开可能稍慢", [
            home.appendingPathComponent("Library/Caches")
        ])
        add("logs", "日志与崩溃报告", "~/Library/Logs · 排查问题留下的历史日志", [
            home.appendingPathComponent("Library/Logs")
        ])
        add("trash", "废纸篓", "~/.Trash · 清空后不可恢复", permanent: true, [
            home.appendingPathComponent(".Trash")
        ])
        add("xcode", "开发者缓存", "Xcode 派生数据、设备支持文件、模拟器缓存与归档", [
            home.appendingPathComponent("Library/Developer/Xcode/DerivedData"),
            home.appendingPathComponent("Library/Developer/Xcode/iOS DeviceSupport"),
            home.appendingPathComponent("Library/Developer/CoreSimulator/Caches"),
            home.appendingPathComponent("Library/Developer/Xcode/Archives")
        ])
        add("iosbackup", "iOS 设备备份", "~/Library/Application Support/MobileSync/Backup · 手机整机备份，删前确认不需要恢复", [
            home.appendingPathComponent("Library/Application Support/MobileSync/Backup")
        ])
        add("mail", "邮件附件缓存", "邮件 App 已下载附件的本地副本", [
            home.appendingPathComponent("Library/Containers/com.apple.mail/Data/Library/Mail Downloads")
        ])
        return out
    }

    /// 清理系统垃圾：普通项进废纸篓，废纸篓项永久删除
    static func purge(_ categories: [JunkCategory]) -> (count: Int, freed: Int64) {
        var count = 0
        var freed: Int64 = 0
        for c in categories {
            for item in c.items {
                do {
                    if c.permanent {
                        try fm.removeItem(at: item.url)
                    } else {
                        try fm.trashItem(at: item.url, resultingItemURL: nil)
                    }
                    count += 1
                    freed += item.size
                } catch {
                    continue
                }
            }
        }
        return (count, freed)
    }

    // MARK: - 删除（一律进废纸篓，可恢复）

    static func trash(_ items: [CleanItem]) -> (count: Int, freed: Int64) {
        var count = 0
        var freed: Int64 = 0
        for item in items {
            do {
                try fm.trashItem(at: item.url, resultingItemURL: nil)
                count += 1
                freed += item.size
            } catch {
                continue
            }
        }
        if count > 0 { invalidateScanCache() }
        return (count, freed)
    }
}