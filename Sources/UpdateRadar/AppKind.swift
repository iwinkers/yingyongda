import Foundation

/// 识别已装 App 的「软件类型」：通用 / Apple 芯片 / Intel / iOS（Mac 上运行的 iPad 应用）
/// 读的是本地 Mach-O 头，不发网络请求
enum AppKind {
    private static let lock = NSLock()
    private static var cache: [String: String] = [:]

    /// 每轮扫描前清一次，装完新版本后架构可能变了
    static func resetCache() {
        lock.lock(); cache.removeAll(); lock.unlock()
    }

    static func describe(_ bundleURL: URL) -> String? {
        let key = bundleURL.path
        lock.lock()
        if let hit = cache[key] {
            lock.unlock()
            return hit.isEmpty ? nil : hit
        }
        lock.unlock()

        let value = compute(bundleURL) ?? ""
        lock.lock(); cache[key] = value; lock.unlock()
        return value.isEmpty ? nil : value
    }

    private static func compute(_ bundleURL: URL) -> String? {
        guard let plist = AppScanner.plistURL(for: bundleURL),
              let data = try? Data(contentsOf: plist),
              let dict = (try? PropertyListSerialization.propertyList(
                  from: data, options: [], format: nil)) as? [String: Any]
        else { return nil }

        if isIOSApp(dict) { return "iOS" }

        let plistDir = plist.deletingLastPathComponent()
        let exeName = (dict["CFBundleExecutable"] as? String)
            ?? bundleURL.deletingPathExtension().lastPathComponent
        // 普通 Mac App：X.app/Contents/Info.plist → Contents/MacOS/<exe>
        // iPad 应用：X.app/Wrapper/Y.app/Info.plist → Y.app/<exe>
        let exeURL = plistDir.lastPathComponent == "Contents"
            ? plistDir.appendingPathComponent("MacOS").appendingPathComponent(exeName)
            : plistDir.appendingPathComponent(exeName)

        return label(for: archSlices(of: exeURL))
    }

    private static func isIOSApp(_ dict: [String: Any]) -> Bool {
        if let platform = dict["DTPlatformName"] as? String,
           platform.lowercased().hasPrefix("iphone") { return true }
        if let list = dict["CFBundleSupportedPlatforms"] as? [String],
           list.contains(where: { $0.lowercased().hasPrefix("iphone") }) { return true }
        return false
    }

    private static func label(for slices: Set<String>) -> String? {
        guard !slices.isEmpty else { return nil }
        let arm = slices.contains("arm64")
        let intel = slices.contains("x86_64")
        if arm && intel { return "通用" }
        if arm { return "Apple 芯片" }
        if intel { return "Intel" }
        if slices.contains("arm") || slices.contains("i386") { return "32 位" }
        return nil
    }

    /// 读出可执行文件里所有架构的 CPU 类型
    private static func archSlices(of url: URL) -> Set<String> {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? fh.close() }
        guard let head = try? fh.read(upToCount: 8), head.count == 8 else { return [] }
        let arr = [UInt8](head)
        let magic = be32(arr, 0)

        // fat（通用二进制）：FAT_MAGIC / FAT_MAGIC_64，条目固定大端
        if magic == 0xcafe_babe || magic == 0xcafe_babf {
            let wide = magic == 0xcafe_babf
            // nfat_arch 就在头 8 字节里（magic 之后），文件指针已越过它
            let count = Int(be32(arr, 4))
            guard count > 0, count <= 32 else { return [] }
            let entrySize = wide ? 32 : 20
            guard let body = try? fh.read(upToCount: count * entrySize),
                  body.count == count * entrySize else { return [] }
            let table = [UInt8](body)
            var out = Set<String>()
            for i in 0..<count {
                if let name = cpuName(be32(table, i * entrySize)) { out.insert(name) }
            }
            return out
        }

        // 单片 Mach-O：靠魔数判断字节序
        if magic == 0xfeed_face || magic == 0xfeed_facf {
            if let name = cpuName(be32(arr, 4)) { return [name] }
        }
        if magic == 0xcefa_edfe || magic == 0xcffa_edfe {
            if let name = cpuName(le32(arr, 4)) { return [name] }
        }
        return []
    }

    private static func cpuName(_ cpu: UInt32) -> String? {
        switch cpu {
        case 0x0100_000C: return "arm64"
        case 0x0100_0007: return "x86_64"
        case 0x0000_000C: return "arm"
        case 0x0000_0007: return "i386"
        default: return nil
        }
    }

    private static func be32(_ b: [UInt8], _ i: Int) -> UInt32 {
        guard i + 4 <= b.count else { return 0 }
        return UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }

    private static func le32(_ b: [UInt8], _ i: Int) -> UInt32 {
        guard i + 4 <= b.count else { return 0 }
        return UInt32(b[i + 3]) << 24 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 1]) << 8 | UInt32(b[i])
    }
}

/// 包大小的展示文本：`62.4 MB`
/// ByteCountFormatter 创建很贵（Apple 明确说别每次新建），列表每行都要用，所以三档各留一个常驻实例
enum SizeText {
    private static let gb: ByteCountFormatter = make(.useGB)
    private static let mb: ByteCountFormatter = make(.useMB)
    private static let kb: ByteCountFormatter = make(.useKB)

    private static func make(_ unit: ByteCountFormatter.Units) -> ByteCountFormatter {
        let f = ByteCountFormatter()
        f.countStyle = .file          // 跟 Finder 一样按 1000 进制
        f.includesUnit = true
        f.allowedUnits = unit
        return f
    }

    static func of(_ bytes: Int64) -> String {
        if bytes >= 1_000_000_000 { return gb.string(fromByteCount: bytes) }
        if bytes >= 1_000_000 { return mb.string(fromByteCount: bytes) }
        return kb.string(fromByteCount: bytes)
    }
}
/// 列表里的「更新日期」：今年只写月日，跨年才带年份
enum DateText {
    private static let sameYear: DateFormatter = make("M月d日")
    private static let otherYear: DateFormatter = make("yyyy年M月d日")

    private static func make(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = format
        return f
    }

    static func short(_ date: Date) -> String {
        let year = Calendar.current.component(.year, from: date)
        let now = Calendar.current.component(.year, from: Date())
        return (year == now ? sameYear : otherYear).string(from: date)
    }
}
