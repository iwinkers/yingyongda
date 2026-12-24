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

    static func humanSize(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useMB, .useGB, .useKB]
        return f.string(fromByteCount: bytes)
    }

    // MARK: - 体积

    /// 递归统计目录/文件占用（用磁盘分配大小，和 Finder 显示更接近）
    static func size(of url: URL) -> Int64 {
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

    // MARK: - 孤立文件

    /// 应用已不在本机、但 ~/Library 里还留着的支持文件 / 缓存 / 偏好 / 容器等
    static func orphans() -> [CleanItem] {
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
            guard let en = fm.enumerator(at: root,
                                         includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                         errorHandler: { _, _ in true }) else { continue }
            for case let f as URL in en {
                guard let v = try? f.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                      v.isRegularFile == true else { continue }
                let ext = f.pathExtension.lowercased()
                if ext == "zip" {
                    let lower = f.lastPathComponent.lowercased()
                    guard zipKeywords.contains(where: { lower.contains($0) }) else { continue }
                } else if !installExts.contains(ext) {
                    continue
                }
                guard !seen.contains(f.path) else { continue }
                seen.insert(f.path)
                let size = size(of: f)
                guard size > 1_000_000 else { continue }
                let date = v.contentModificationDate?.formatted(date: .abbreviated, time: .omitted) ?? ""
                out.append(CleanItem(id: f.path,
                                     name: f.lastPathComponent,
                                     path: f.path,
                                     size: size,
                                     detail: "安装包 · \(date)"))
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
            guard let data = try? h.read(upToCount: 1 << 20), !data.isEmpty else { break }
            hasher.update(data: data)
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

    /// 在常用目录里找内容完全相同的文件，按组返回全部位置（含保留的那一份），方便逐份比较
    static func duplicateGroups() -> [DuplicateGroup] {
        let home = fm.homeDirectoryForCurrentUser
        let roots = ["Desktop", "Downloads", "Documents", "Movies", "Music", "Pictures"]
            .map { home.appendingPathComponent($0) }

        var bySize: [Int64: [URL]] = [:]
        for root in roots {
            guard let en = fm.enumerator(at: root,
                                         includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                         errorHandler: { _, _ in true }) else { continue }
            var depth = 0
            for case let f as URL in en {
                depth += 1
                if depth > 40_000 { break }
                guard let v = try? f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      v.isRegularFile == true else { continue }
                let size = Int64(v.fileSize ?? 0)
                guard size >= 1_000_000 else { continue }
                bySize[size, default: []].append(f)
            }
        }

        var out: [DuplicateGroup] = []
        for (size, urls) in bySize where urls.count > 1 {
            var byHash: [String: [URL]] = [:]
            for u in urls {
                let h = sha256(u)
                guard !h.isEmpty else { continue }
                byHash[h, default: []].append(u)
            }
            for (digest, group) in byHash where group.count > 1 {
                let sorted = group.sorted { $0.path < $1.path }
                let keeper = sorted[0]
                let files = sorted.map { u in
                    CleanItem(id: u.path,
                              name: u.lastPathComponent,
                              path: u.path,
                              size: size,
                              detail: "与「\(keeper.lastPathComponent)」相同 · 共 \(group.count) 份")
                }
                out.append(DuplicateGroup(id: digest + "|" + (sorted.first?.path ?? ""),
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

    static func junkCategories() -> [JunkCategory] {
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
        return (count, freed)
    }
}