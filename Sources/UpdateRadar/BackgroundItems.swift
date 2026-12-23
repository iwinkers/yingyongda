import Foundation
import AppKit

/// 「系统设置 › 通用 › 登录项与扩展」里的一条记录
struct BackgroundItem: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleId: String
    let developer: String
    let kind: String
    /// 能解析出来的绝对路径（相对路径解析不出来时为 nil）
    let path: String?
    /// 路径不存在 → 已经没有任何东西在支撑它了（系统设置里删不掉的那种）
    let isOrphan: Bool
    let storeFile: String
    let recordIndex: Int
    let type: Int
}

enum BackgroundItemsDB {
    static let directory = "/private/var/db/com.apple.backgroundtaskmanagement"

    // MARK: - 读取

    /// GUI 进程默认没有「完全磁盘访问权限」，直接读会被系统拒绝；
    /// 这时用一次管理员授权把数据库复制到临时目录，再解析副本
    static let readableCopyDirectory = "/tmp/yingyongda-btm-copy"

    static func load() -> [BackgroundItem] {
        let direct = load(in: directory)
        if !direct.isEmpty { return direct }
        return load(in: readableCopyDirectory)
    }

    /// 提权把数据库复制到可读目录（返回是否成功）
    static func prepareReadableCopy() async -> Bool {
        let script = [
            "mkdir -p \(quote(readableCopyDirectory))",
            "rm -f \(quote(readableCopyDirectory))/*.btm",
            "cp -p \(quote(directory))/*.btm \(quote(readableCopyDirectory))/",
            "chmod 755 \(quote(readableCopyDirectory))",
            "chmod 644 \(quote(readableCopyDirectory))/*.btm"
        ].joined(separator: "; ")
        let outcome = await elevate(script)
        return outcome.code == 0
    }

    static func load(in path: String) -> [BackgroundItem] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: path) else { return [] }

        var result: [BackgroundItem] = []
        for fileName in names.sorted() {
            guard fileName.hasPrefix("BackgroundItems-v"), fileName.hasSuffix(".btm") else { continue }
            let full = (path as NSString).appendingPathComponent(fileName)
            guard let data = fm.contents(atPath: full),
                  let reader = try? BTMReader(data: data),
                  let root = try? reader.top()
            else { continue }
            result.append(contentsOf: items(in: root, fileName: fileName))
        }
        return result
    }

    private static func items(in root: BTMValue, fileName: String) -> [BackgroundItem] {
        guard let objectsValue = dictValue(root, "$objects"),
              case .array(let objects) = objectsValue,
              let topValue = dictValue(root, "$top"),
              case .dict(let topPairs) = topValue
        else { return [] }

        var result: [BackgroundItem] = []

        for (storeKey, storeValue) in topPairs {
            guard case .uid(let storeIndex) = storeValue,
                  Int(storeIndex) < objects.count
            else { continue }
            let store = objects[Int(storeIndex)]
            guard let recordsValue = dictValue(store, "records"),
                  case .uid(let recordsIndex) = recordsValue,
                  Int(recordsIndex) < objects.count
            else { continue }
            let records = objects[Int(recordsIndex)]
            guard let listValue = dictValue(records, "NS.objects"),
                  case .array(let list) = listValue
            else { continue }

            for (index, element) in list.enumerated() {
                let record = deref(element, objects)
                guard case .dict = record else { continue }
                guard let item = makeItem(
                    record,
                    objects: objects,
                    storeKey: storeKey,
                    fileName: fileName,
                    index: index
                ) else { continue }
                result.append(item)
            }
        }
        return result
    }

    private static func makeItem(_ value: BTMValue, objects: [BTMValue], storeKey: String, fileName: String, index: Int) -> BackgroundItem? {
        let rawName = stringValue(value, "name", objects) ?? ""
        let rawBundle = stringValue(value, "bundleIdentifier", objects) ?? ""
        let developer = stringValue(value, "developerName", objects) ?? ""
        let type = Int(intValue(value, "type", objects) ?? 0)
        let executable = stringValue(value, "executablePath", objects)

        let urlPath = resolveURL(value, objects)
        let absolute = urlPath ?? (executable.flatMap { $0.hasPrefix("/") ? $0 : nil })
        let exists = absolute.map { FileManager.default.fileExists(atPath: $0) } ?? true

        let fallback = index
        return BackgroundItem(
            id: "\(fileName)#\(storeKey)#\(fallback)",
            name: prettyName(rawName, bundle: rawBundle),
            bundleId: rawBundle,
            developer: developer,
            kind: kindLabel(type),
            path: absolute,
            isOrphan: !exists,
            storeFile: fileName,
            recordIndex: index,
            type: type
        )
    }

    private static func prettyName(_ raw: String, bundle: String) -> String {
        if !raw.isEmpty, raw != "$null" { return raw }
        if !bundle.isEmpty, bundle != "$null" { return bundle }
        return "未命名后台项"
    }

    private static func kindLabel(_ type: Int) -> String {
        switch type {
        case 2: return "登录项"
        case 4: return "登录项助手"
        case 8: return "后台服务"
        case 16: return "系统级后台服务"
        case 32: return "应用记录"
        case 64: return "Spotlight 插件"
        case 128: return "程序坞插件"
        case 2048: return "扩展"
        case 4096: return "后台刷新"
        case 8192: return "后台任务"
        case 65544: return "用户级后台服务"
        default: return "后台项"
        }
    }

    private static func resolveURL(_ value: BTMValue, _ objects: [BTMValue]) -> String? {
        guard let urlValue = dictValue(value, "url", objects), case .dict = urlValue else { return nil }
        guard let relative = stringValue(urlValue, "NS.relative", objects) else { return nil }
        if relative.hasPrefix("file://") {
            if let url = URL(string: relative), url.isFileURL {
                return url.path
            }
        }
        return nil
    }

    // MARK: - 工具

    /// NSKeyedArchiver 里对象之间用 UID 引用，取字段时顺一层
    private static func deref(_ value: BTMValue, _ objects: [BTMValue], depth: Int = 0) -> BTMValue {
        guard depth < 8 else { return value }
        if case .uid(let index) = value, Int(index) < objects.count {
            return deref(objects[Int(index)], objects, depth: depth + 1)
        }
        return value
    }

    private static func dictValue(_ value: BTMValue, _ key: String) -> BTMValue? {
        guard case .dict(let pairs) = value else { return nil }
        return pairs.first(where: { $0.0 == key })?.1
    }

    private static func dictValue(_ value: BTMValue, _ key: String, _ objects: [BTMValue]) -> BTMValue? {
        let resolved = deref(value, objects)
        guard case .dict(let pairs) = resolved else { return nil }
        guard let raw = pairs.first(where: { $0.0 == key })?.1 else { return nil }
        return deref(raw, objects)
    }

    private static func stringValue(_ value: BTMValue, _ key: String) -> String? {
        guard let v = dictValue(value, key) else { return nil }
        if case .string(let text) = v, text != "$null" { return text }
        return nil
    }

    private static func stringValue(_ value: BTMValue, _ key: String, _ objects: [BTMValue]) -> String? {
        guard let v = dictValue(value, key, objects) else { return nil }
        if case .string(let text) = v, text != "$null" { return text }
        return nil
    }

    private static func intValue(_ value: BTMValue, _ key: String) -> Int64? {
        guard let v = dictValue(value, key) else { return nil }
        if case .int(let number) = v { return number }
        return nil
    }

    private static func intValue(_ value: BTMValue, _ key: String, _ objects: [BTMValue]) -> Int64? {
        guard let v = dictValue(value, key, objects) else { return nil }
        if case .int(let number) = v { return number }
        return nil
    }

    private static func dictSetting(_ value: BTMValue, _ key: String, _ newValue: BTMValue) -> BTMValue {
        guard case .dict(var pairs) = value else { return value }
        if let index = pairs.firstIndex(where: { $0.0 == key }) {
            pairs[index] = (key, newValue)
        } else {
            pairs.append((key, newValue))
        }
        return .dict(pairs)
    }

    // MARK: - 删除

    struct RemovalResult {
        var removed: Int = 0
        var failed: [String] = []
        var succeeded: Bool { failed.isEmpty }
    }

    /// macOS 26 起，BTM 数据库整体被系统完整性保护接管：即使 root 也无法写入
    /// （实测 mkdir/cp/touch 全部 Operation not permitted），所以逐条删除在系统层面被封死。
    /// 唯一官方手段是 sfltool resetbtm——清空全部后台项登记，重启后各 App 按需重新登记。
    static func resetAll() async -> (ok: Bool, message: String) {
        let outcome = await elevate("/usr/bin/sfltool resetbtm")
        if outcome.code == 0 {
            return (true, outcome.output)
        }
        return (false, outcome.output.isEmpty ? "重置失败" : outcome.output)
    }

    /// 从 BTM 数据库里摘掉指定条目（只删数组引用，$objects 顺序不动，所以索引不会失效）
    static func remove(_ targets: [BackgroundItem]) async -> RemovalResult {
        var result = RemovalResult()
        guard !targets.isEmpty else { return result }

        let grouped = Dictionary(grouping: targets, by: \.storeFile)
        var prepared: [(original: String, replacement: String, count: Int)] = []
        let workDir = NSTemporaryDirectory() + "yingyongda-btm"

        for (fileName, group) in grouped {
            let original = (directory as NSString).appendingPathComponent(fileName)
            guard let data = FileManager.default.contents(atPath: original),
                  let reader = try? BTMReader(data: data),
                  var root = try? reader.top()
            else {
                result.failed.append("\(fileName)：读取失败")
                continue
            }

            // 注意：before 必须在删除前统计（root 删完就被替换了）
            guard let before = countRecords(root) else {
                result.failed.append("\(fileName)：条目数统计失败，未改动")
                continue
            }

            let index = group.first?.recordIndex ?? 0
            guard let updated = removing(root: root, at: index) else {
                result.failed.append("\(fileName)：结构不认识，未改动")
                continue
            }
            root = updated

            var writer = BTMWriter()
            let topIndex = writer.build(from: root)
            let output = writer.serialize(top: topIndex)

            // 自检：写出来的东西必须能被重新解析，且条目数正好少一条
            guard let check = try? BTMReader(data: output).top(),
                  let after = countRecords(check),
                  after == before - 1
            else {
                result.failed.append("\(fileName)：自检未通过，未改动")
                continue
            }

            try? FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true)
            let replacement = (workDir as NSString).appendingPathComponent(fileName)
            do {
                try output.write(to: URL(fileURLWithPath: replacement))
            } catch {
                result.failed.append("\(fileName)：临时文件写入失败")
                continue
            }
            prepared.append((original, replacement, 1))
        }

        guard !prepared.isEmpty else { return result }

        var script: [String] = []
        let stamp = Self.stampFormatter.string(from: Date())
        let backupRoot = "/Library/Application Support/应用搭/BTM 备份/\(stamp)"
        // 真正持有并回写数据库的是后台守护进程：先 bootout 停掉它的 job（不自动重启），
        // 再覆盖文件，最后 bootstrap 拉起来从磁盘读。用 launchctl 按 label 操作，
        // 绝不能用 pkill -f（会误杀命令行里含同样文本的进程）
        script.append("launchctl bootout system/com.apple.backgroundtaskmanagementd >/dev/null 2>&1 || true; sleep 1")
        script.append("mkdir -p \(quote(backupRoot))")
        for entry in prepared {
            script.append("cp -p \(quote(entry.original)) \(quote(backupRoot))/")
            script.append("cp \(quote(entry.replacement)) \(quote(entry.original + ".new"))")
            script.append("chown root:wheel \(quote(entry.original + ".new"))")
            script.append("chmod 644 \(quote(entry.original + ".new"))")
            script.append("mv -f \(quote(entry.original + ".new")) \(quote(entry.original))")
        }
        // 重新拉起守护进程，它会从磁盘读改好的数据库
        script.append("launchctl bootstrap system /System/Library/LaunchDaemons/com.apple.backgroundtaskmanagementd.plist >/dev/null 2>&1 || true; sleep 2")

        let command = script.joined(separator: "; ")
        let outcome = await elevate(command)
        if outcome.code == 0 {
            try? await Task.sleep(nanoseconds: 800_000_000)
            let remaining = Set(BackgroundItemsDB.load().map { "\($0.storeFile)#\($0.name)#\($0.bundleId)" })
            let stillThere = targets.filter {
                remaining.contains("\($0.storeFile)#\($0.name)#\($0.bundleId)")
            }
            result.removed = targets.count - stillThere.count
            if !stillThere.isEmpty {
                result.failed.append("系统把 \(stillThere.count) 条记录写回来了，重启后再移除一次")
            }
        } else {
            result.failed.append(outcome.output.isEmpty ? "管理员授权被取消" : outcome.output)
        }
        return result
    }

    private static func removing(root: BTMValue, at recordIndex: Int) -> BTMValue? {
        guard let objectsValue = dictValue(root, "$objects"),
              case .array(var objects) = objectsValue
        else { return nil }

        var changed = false
        if let topValue = dictValue(root, "$top"), case .dict(let topPairs) = topValue {
            for (_, storeValue) in topPairs {
                guard case .uid(let storeIndex) = storeValue, Int(storeIndex) < objects.count else { continue }
                let store = objects[Int(storeIndex)]
                guard let recordsValue = dictValue(store, "records"),
                      case .uid(let recordsIndex) = recordsValue,
                      Int(recordsIndex) < objects.count
                else { continue }
                let records = objects[Int(recordsIndex)]
                guard let listValue = dictValue(records, "NS.objects"),
                      case .array(let list) = listValue,
                      recordIndex < list.count
                else { continue }

                var newList = list
                newList.remove(at: recordIndex)
                objects[Int(recordsIndex)] = dictSetting(records, "NS.objects", .array(newList))
                changed = true
            }
        }
        guard changed else { return nil }
        return dictSetting(root, "$objects", .array(objects))
    }

    private static func countRecords(_ root: BTMValue) -> Int? {
        guard let objectsValue = dictValue(root, "$objects"),
              case .array(let objects) = objectsValue,
              let topValue = dictValue(root, "$top"),
              case .dict(let topPairs) = topValue
        else { return nil }

        var total = 0
        for (_, storeValue) in topPairs {
            guard case .uid(let storeIndex) = storeValue, Int(storeIndex) < objects.count else { continue }
            let store = objects[Int(storeIndex)]
            guard let recordsValue = dictValue(store, "records"),
                  case .uid(let recordsIndex) = recordsValue,
                  Int(recordsIndex) < objects.count
            else { continue }
            let records = objects[Int(recordsIndex)]
            if let listValue = dictValue(records, "NS.objects"), case .array(let list) = listValue {
                total += list.count
            }
        }
        return total
    }

    // MARK: - 提权

    private static func quote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func elevate(_ command: String) async -> (code: Int32, output: String) {
        // osascript 的系统授权窗口需要应用处于前台，否则会被直接当成"用户取消"
        await MainActor.run { NSApp.activate(ignoringOtherApps: true) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        return await Shell.run("/usr/bin/osascript", ["-e", script])
    }

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter
    }()
}