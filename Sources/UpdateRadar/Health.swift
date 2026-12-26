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

        // 2. 逐个应用查架构、体积、签名、最后改动时间（子进程较慢，分批并发）
        let batch = 6
        var index = 0
        while index < list.count {
            let upper = min(index + batch, list.count)
            let slice = Array(list[index..<upper])
            let parts = await withTaskGroup(of: [HealthIssue].self) { group in
                for app in slice {
                    group.addTask { Self.inspect(app) }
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
    nonisolated private static func inspect(_ app: InstalledApp) -> [HealthIssue] {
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

        let bytes = diskBytes(url)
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

    /// du -sk 算包占用（KB，按 1024 字节）
    nonisolated private static func diskBytes(_ url: URL) -> Int64 {
        guard let out = run("/usr/bin/du", ["-sk", url.path]) else { return 0 }
        let first = out.split(separator: "\t").first.map(String.init) ?? out
        guard let kb = Int64(first.trimmingCharacters(in: .whitespaces)) else { return 0 }
        return kb * 1024
    }

    /// 签名问题判定：
    /// 1) `codesign -dv` 跑不起来 = 根本没签名；
    /// 2) `codesign -v` 只有致命错误才算，像「resource envelope is obsolete」这类老式资源封套警告放过。
    nonisolated private static func signatureProblem(_ url: URL) -> String? {
        guard let info = process("/usr/bin/codesign", ["-dv", url.path]) else { return nil }
        info.waitUntilExit()
        if info.terminationStatus != 0 { return "没有代码签名" }

        guard let (check, output) = runCapturing("/usr/bin/codesign", ["-v", url.path]) else { return nil }
        check.waitUntilExit()
        let text = output.lowercased()
        if text.contains("not signed at all") { return "没有代码签名" }
        if text.contains("invalid signature")
            || text.contains("sealed resource is missing or invalid")
            || text.contains("cssmerr") {
            return "签名已损坏或被改动过"
        }
        return nil
    }

    /// 打包时被打成 1980 年的时间戳没有参考价值，早于 2001 年就当取不到
    nonisolated private static func modifiedDate(_ url: URL) -> Date? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let date = attrs?[.modificationDate] as? Date else { return nil }
        guard date > Date(timeIntervalSince1970: 978_307_200) else { return nil }  // 2001-01-01
        return date
    }

    // MARK: - 子进程

    nonisolated private static func process(_ tool: String, _ args: [String]) -> Process? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        return p
    }

    nonisolated private static func runCapturing(_ tool: String, _ args: [String]) -> (Process, String)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardError = pipe
        p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return (p, String(data: data, encoding: .utf8) ?? "")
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