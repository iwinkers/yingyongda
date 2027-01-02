import Foundation
import SwiftUI

// MARK: - 应用体检

/// 体检发现的一条问题
struct HealthIssue: Identifiable {
    enum Kind: String, CaseIterable {
        case multiCopy
        case intelOnly
        case unsigned
        case huge
        case stale

        var title: String {
            switch self {
            case .multiCopy: return "装了多份"
            case .intelOnly: return "Intel 专用"
            case .unsigned: return "签名异常"
            case .huge: return "体积偏大"
            case .stale: return "久未更新"
            }
        }

        var symbol: String {
            switch self {
            case .multiCopy: return "square.on.square.dashed"
            case .intelOnly: return "cpu"
            case .unsigned: return "exclamationmark.shield"
            case .huge: return "internaldrive"
            case .stale: return "clock.badge.questionmark"
            }
        }

        /// 胶囊配色：红黄橙灰，一眼看出轻重
        var tint: Color {
            switch self {
            case .unsigned: return Color(red: 0.90, green: 0.32, blue: 0.28)
            case .intelOnly: return Color(red: 0.92, green: 0.58, blue: 0.20)
            case .multiCopy: return Color(red: 0.42, green: 0.55, blue: 0.92)
            case .huge: return Color(red: 0.55, green: 0.55, blue: 0.60)
            case .stale: return Color(red: 0.55, green: 0.55, blue: 0.60)
            }
        }

        var advice: String {
            switch self {
            case .multiCopy: return "同一应用装了多份，更新时容易更新到不用那份，建议只留一个"
            case .intelOnly: return "只带 Intel 架构，在 Apple 芯片上要靠 Rosetta 转译，启动更慢也更耗电"
            case .unsigned: return "签名校验没通过，可能被改动过，也可能来自非官方渠道"
            case .huge: return "可以考虑换更轻的替代应用，或清掉包里多余的旧版本"
            case .stale: return "两年以上没有改动，可能已停止维护，注意安全"
            }
        }

        fileprivate var order: Int { Kind.allCases.firstIndex(of: self) ?? 0 }
    }

    let id: String
    let kind: Kind
    let app: InstalledApp
    /// 这一条的具体情况，比如「占了 2.4 GB」「最后改动 2023年5月6日」
    let detail: String
}

/// 跑体检：架构、体积、签名、安装份数、最后改动时间，全部读本地，不联网
@MainActor
final class HealthChecker: ObservableObject {
    @Published var issues: [HealthIssue] = []
    @Published var running = false
    @Published var progress = ""
    @Published var scanned = 0
    @Published var total = 0
    @Published var lastRun: Date?

    /// 体积超过这个数就算偏大
    private static let hugeLimit: Int64 = 2_000_000_000
    /// 超过这么多天没改动就算久未更新
    private static let staleDays = 730

    /// apps 传 nil 时自己扫全机应用（含 App Store 的，体检本来就该看全部）
    func run(apps: [InstalledApp]? = nil) async {
        guard !running else { return }
        let source: [InstalledApp]
        if let apps {
            source = apps
        } else {
            source = await Task.detached { AppScanner.scan() }.value
        }
        let list = source.filter { !$0.bundleId.isEmpty }
        guard !list.isEmpty else {
            issues = []
            lastRun = Date()
            return
        }
        running = true
        total = list.count
        scanned = 0
        progress = "正在体检…"

        var found: [HealthIssue] = []

        // 1. 同一 bundleId 装了多份
        let grouped = Dictionary(grouping: list) { $0.bundleId }
        for (_, copies) in grouped where copies.count > 1 {
            let paths = copies.map { Cleanup.tildePath($0.path.path) }.joined(separator: "、")
            for app in copies {
                found.append(HealthIssue(id: "multi|\(app.id)", kind: .multiCopy, app: app,
                                         detail: "这台机器上有 \(copies.count) 份：\(paths)"))
            }
        }

        // 2. 体积先一次性批量算好：91 个包只起几个 du 进程，不逐个 fork
        let paths = list.map { $0.path.path }
        let sizeMap = await Task.detached(priority: .userInitiated) {
            Self.diskBytesBatch(paths)
        }.value

        // 3. 逐个应用查架构、体积、签名、最后改动时间（子进程较慢，分批并发）
        let batch = 16
        var index = 0
        while index < list.count {
            let upper = min(index + batch, list.count)
            let slice = Array(list[index..<upper])
            let parts = await withTaskGroup(of: [HealthIssue].self) { group in
                for app in slice {
                    group.addTask { Self.inspect(app, bytes: sizeMap[app.path.path] ?? 0) }
                }
                var out: [HealthIssue] = []
                for await part in group { out.append(contentsOf: part) }
                return out
            }
            found.append(contentsOf: parts)
            index = upper
            scanned = index
            progress = "正在体检 \(index)/\(list.count)"
            // 先亮出已经查到的，剩下的边查边补
            issues = sorted(found)
        }

        issues = sorted(found)
        running = false
        progress = ""
        lastRun = Date()
    }

    private func sorted(_ list: [HealthIssue]) -> [HealthIssue] {
        list.sorted { lhs, rhs in
            if lhs.kind.order != rhs.kind.order { return lhs.kind.order < rhs.kind.order }
            return lhs.app.name.localizedStandardCompare(rhs.app.name) == .orderedAscending
        }
    }

    /// 单个应用的检查，跑在后台线程
    nonisolated private static func inspect(_ app: InstalledApp, bytes: Int64) -> [HealthIssue] {
        var out: [HealthIssue] = []
        let url = app.path

        switch AppKind.describe(url) {
        case "Intel":
            out.append(HealthIssue(id: "intel|\(app.id)", kind: .intelOnly, app: app,
                                   detail: "只含 x86_64 架构"))
        case "32 位":
            out.append(HealthIssue(id: "intel|\(app.id)", kind: .intelOnly, app: app,
                                   detail: "32 位应用，新版 macOS 已不能运行"))
        default:
            break
        }

        let bytes = bytes
        if bytes > hugeLimit {
            out.append(HealthIssue(id: "huge|\(app.id)", kind: .huge, app: app,
                                   detail: "占了 \(SizeText.of(bytes))"))
        }

        // App Store 的包由系统校验过，不再重复报警
        if !hasReceipt(url), let problem = signatureProblem(url) {
            out.append(HealthIssue(id: "sign|\(app.id)", kind: .unsigned, app: app, detail: problem))
        }

        if let date = modifiedDate(url) {
            let days = Calendar.current.dateComponents([.day], from: date, to: Date()).day ?? 0
            if days >= staleDays {
                let years = String(format: "%.0f", Double(days) / 365)
                out.append(HealthIssue(id: "stale|\(app.id)", kind: .stale, app: app,
                                       detail: "最后改动 \(DateText.short(date))，已 \(years) 年没动过"))
            }
        }

        return out
    }

    // MARK: - 本地读取

    /// App Store 下载的应用带收据
    nonisolated private static func hasReceipt(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path)
            || FileManager.default.fileExists(atPath: url.appendingPathComponent("_MASReceipt/receipt").path)
    }

    /// 后台预热：体积 + 签名结论都先算好并落缓存，用户点「应用体检」时基本只剩读缓存，
/// 避免第一次等那十几秒（体积要遍历几十万个文件、codesign 要验每个签名，都省不掉）
    nonisolated static func warmSizes(_ paths: [String]) {
        _ = diskBytesBatch(paths)
        // 验签每个包都 fork 一次 codesign，并发不能跟文件遍历一样放开，限到 8 路避免瞬时起几十个进程
        let slots = min(8, max(1, paths.count))
        DispatchQueue.concurrentPerform(iterations: slots) { slot in
            for i in stride(from: slot, to: paths.count, by: slots) {
                let url = URL(fileURLWithPath: paths[i])
                if !hasReceipt(url) { _ = signatureProblem(url) }
            }
        }
    }

    /// 体积换来的教训：du 递归要 stat 上百万个文件，Xcode 一个包就 4.5 秒。
/// 所以按「包目录 mtime 没变就沿用上次结果」做持久缓存，变了才分组并发重算。
    nonisolated private static func diskBytesBatch(_ paths: [String]) -> [String: Int64] {
        guard !paths.isEmpty else { return [:] }
        let cached = loadSizeCache()
        var out: [String: Int64] = [:]
        var todo: [String] = []
        for path in paths {
            let stamp = mtimeStamp(path)
            if let hit = cached[path], hit.mtime == stamp {
                out[path] = hit.bytes
            } else {
                todo.append(path)
            }
        }

        if !todo.isEmpty {
            // 不再 fork du：自己按 st_blocks 递归累加，并行跑（du 一个进程要 10 秒多）
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: todo.count) { i in
                let path = todo[i]
                let bytes = Cleanup.allocatedSize(path)
                lock.lock()
                out[path] = bytes
                lock.unlock()
            }
        }

        // 把这一轮的结果连同 mtime 写回缓存，下一轮直接命中；
        // 只记算出来的正数，读不到体积（权限等）就不写，免得把 0 长期缓存住漏报「体积偏大」
        var fresh: [String: SizeEntry] = [:]
        for (path, bytes) in out where bytes > 0 {
            fresh[path] = SizeEntry(mtime: mtimeStamp(path), bytes: bytes)
        }
        saveSizeCache(fresh)
        return out
    }

    struct SizeEntry: Codable {
        var mtime: Double
        var bytes: Int64
    }

    /// 包目录的修改时间：应用一被替换就会变，用它当缓存版本号
    nonisolated private static func mtimeStamp(_ path: String) -> Double {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let date = attrs?[.modificationDate] as? Date
        return date?.timeIntervalSince1970 ?? 0
    }

    nonisolated private static var sizeCacheURL: URL? {
        let dir = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Caches/com.iwinkers.updateradar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("health-sizes.json")
    }

    nonisolated private static func loadSizeCache() -> [String: SizeEntry] {
        guard let url = sizeCacheURL,
              let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode([String: SizeEntry].self, from: data)
        else { return [:] }
        return map
    }

    nonisolated private static func saveSizeCache(_ map: [String: SizeEntry]) {
        guard let url = sizeCacheURL, let data = try? JSONEncoder().encode(map) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - 签名结论缓存

    struct SignEntry: Codable {
        var mtime: Double
        /// nil 表示验过、没问题
        var problem: String?
    }

    nonisolated private static let signLock = NSLock()

    nonisolated private static var signCacheURL: URL? {
        sizeCacheURL?.deletingLastPathComponent().appendingPathComponent("health-signs.json")
    }

    nonisolated private static func loadSignCache() -> [String: SignEntry] {
        guard let url = signCacheURL,
              let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode([String: SignEntry].self, from: data)
        else { return [:] }
        return map
    }

    nonisolated private static func saveSignCache(_ map: [String: SignEntry]) {
        guard let url = signCacheURL, let data = try? JSONEncoder().encode(map) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// 签名问题判定：跑一次 `codesign -v`，从输出判断是「没有签名」还是「签名坏了」；
    /// 像「resource envelope is obsolete」这类老式资源封套警告放过。
    /// 全量校验要遍历整个包，Xcode 这种巨包一次要 12 秒，给 3 秒上限，超时按「没发现问题」处理。
    /// 结论按「包目录 mtime 没变就沿用」持久缓存：签名不会无故变化，没必要每次体检都重验。
    nonisolated private static func signatureProblem(_ url: URL) -> String? {
        let key = url.path
        let stamp = mtimeStamp(key)
        signLock.lock()
        let hit = loadSignCache()[key]
        signLock.unlock()
        if let hit, hit.mtime == stamp { return hit.problem }

        // 超时（巨包）说明没验完，这种情况不写缓存，下次再来
        guard let output = runCapturingTimed("/usr/bin/codesign", ["-v", key], timeout: 3) else { return nil }
        let text = output.lowercased()
        var problem: String?
        if text.contains("not signed at all") {
            problem = "没有代码签名"
        } else if text.contains("invalid signature")
            || text.contains("sealed resource is missing or invalid")
            || text.contains("cssmerr") {
            problem = "签名已损坏或被改动过"
        }

        signLock.lock()
        var map = loadSignCache()
        map[key] = SignEntry(mtime: stamp, problem: problem)
        saveSignCache(map)
        signLock.unlock()
        return problem
    }

    /// 打包时被打成 1980 年的时间戳没有参考价值，早于 2001 年就当取不到
    nonisolated private static func modifiedDate(_ url: URL) -> Date? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let date = attrs?[.modificationDate] as? Date else { return nil }
        guard date > Date(timeIntervalSince1970: 978_307_200) else { return nil }  // 2001-01-01
        return date
    }

    // MARK: - 子进程

    /// 跑子进程收 stderr，超过 timeout 秒就掐掉并返回 nil（避免一个巨包拖住整轮体检）
    nonisolated private static func runCapturingTimed(_ tool: String, _ args: [String], timeout: Double) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardError = pipe
        p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }

        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning {
            if Date() >= deadline {
                p.terminate()
                p.waitUntilExit()
                return nil
            }
            usleep(20_000)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }

    nonisolated private static func run(_ tool: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}