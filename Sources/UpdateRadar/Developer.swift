import Foundation

/// 取「开发者名字」：优先读代码签名里的人员/团队名，商店应用再回落到 iTunes 的 artistName
enum AppDeveloper {
    /// 商店签名授权链里没有开发者信息，这些前缀跳过
    private static let genericAuthorities = [
        "Apple Mac OS Application Signing",
        "Apple iPhone OS Application Signing",
        "Apple iPhone Certification Authority",
        "Apple iPad Certification Authority",
        "TestFlight Beta Distribution",
        "Apple Worldwide Developer Relations Certification Authority",
        "Apple Code Signing Certification Authority",
        "Apple Root CA",
        "Apple System",
        "Software Signing",
        "macOS Software Signing",
        "Mac OS X"
    ]

    private static let namePrefixes = [
        "Developer ID Application: ",
        "Developer ID Installer: ",
        "Apple Development: ",
        "Mac Developer: ",
        "iPhone Developer: ",
        "Apple Distribution: "
    ]

    static func detect(_ app: InstalledApp) async -> String? {
        let sign = await signing(app.path)
        if let signed = sign.name { return signed }
        if isStoreApp(app.path) {
            if let artist = await AppStoreChecker.lookup(bundleId: app.bundleId)?.artistName,
               !artist.isEmpty {
                return chineseOrder(artist)
            }
            // TestFlight 内测包不在 App Store 上架，接口查不到，但本机 TestFlight 库里有开发者
            if let dev = await testFlightDeveloper(app.bundleId) { return dev }
        }
        if let copyright = copyrightName(app.path, appName: app.name) { return copyright }
        // 自研/开源直更的 App 常常是本地构建、没有签名也没有版权行，
        // 这时用发布仓库的属主当开发者，比显示「—」有用
        if let repo = GitHubChecker.repos[app.bundleId],
           let owner = repo.split(separator: "/").first,
           !owner.isEmpty {
            return String(owner)
        }
        // ad-hoc 签名说明是这台机器上自己构建的产物，没有可读的开发者名
        if sign.adhoc { return "本机构建" }
        if sign.unsigned { return "未签名" }
        return nil
    }

    /// ad-hoc 签名的应用没有开发者授权，退回 Info.plist 的版权行
    private static func copyrightName(_ url: URL, appName: String) -> String? {
        guard let plist = AppScanner.plistURL(for: url),
              let data = try? Data(contentsOf: plist),
              let dict = (try? PropertyListSerialization.propertyList(
                  from: data, options: [], format: nil)) as? [String: Any]
        else { return nil }
        let raw = (dict["NSHumanReadableCopyright"] as? String)
            ?? (dict["NSCopyright"] as? String)
            ?? ""
        var text = raw
        for junk in ["©", "Copyright", "(c)", "（c）", "All rights reserved", "保留所有权利"] {
            text = text.replacingOccurrences(of: junk, with: " ", options: .caseInsensitive)
        }
        // 去掉 4 位年份与多余空白
        text = text.replacingOccurrences(of: "\\b(19|20)\\d{2}(\\s*[-–]\\s*(19|20)?\\d{2})?\\b",
                                         with: " ", options: .regularExpression)
        // 去掉只有标点的碎片（"Tencent. ." 之类）
        let tokens = text.split(whereSeparator: { $0.isWhitespace || $0 == "," })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".。·-—、")) }
            .filter { !$0.isEmpty && $0.contains(where: { $0.isLetter }) }
        text = tokens.joined(separator: " ")
        guard text.count >= 2, text != appName,
              text.contains(where: { $0.isLetter }) else { return nil }
        return text
    }

    /// TestFlight 本地库（app.feinotes.mac → Qinghua Hong）
    private static var testFlightCache: [String: String]?

    private static func testFlightDeveloper(_ bundleId: String) async -> String? {
        if testFlightCache == nil {
            var map: [String: String] = [:]
            let path = NSHomeDirectory()
                + "/Library/Containers/com.apple.TestFlight/Data/Library/Application Support/TestFlight/TestFlight.sqlite"
            if FileManager.default.fileExists(atPath: path) {
                let r = await Shell.run("/usr/bin/sqlite3", ["-readonly", "-separator", "\t", path,
                    "SELECT ZBUNDLEID, ifnull(ZDEVELOPER, '') FROM ZTFAPPMODEL;"])
                for line in r.output.split(separator: "\n") {
                    let cols = line.split(separator: "\t")
                    guard cols.count >= 2, !cols[1].isEmpty else { continue }
                    map[String(cols[0])] = String(cols[1])
                }
            }
            testFlightCache = map
        }
        if !bundleId.isEmpty, let raw = testFlightCache?[bundleId] {
            // 个别记录把 appId 也塞进了这个字段（"Tian Wu|1681333394|1"），只取人名部分
            let dev = String(raw.split(separator: "|").first ?? "")
                .trimmingCharacters(in: .whitespaces)
            guard !dev.isEmpty else { return nil }
            return chineseOrder(dev)
        }
        return nil
    }

    private static func isStoreApp(_ url: URL) -> Bool {
        if AppScanner.isIOSWrapper(url) { return true }
        return FileManager.default.fileExists(
            atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path
        )
    }

    private struct SignInfo {
        var name: String?
        var adhoc = false
        var unsigned = false
    }

    /// codesign -dvv 会打印签名授权链，第一条非系统授权就是开发者
    private static func signing(_ url: URL) async -> SignInfo {
        let r = await Shell.run("/usr/bin/codesign", ["-dvv", url.path])
        var info = SignInfo()
        for line in r.output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("Signature=adhoc") { info.adhoc = true }
            if text.contains("not signed at all") { info.unsigned = true }
            guard info.name == nil, text.hasPrefix("Authority=") else { continue }
            let value = String(text.dropFirst("Authority=".count))
            info.name = clean(value)
        }
        return info
    }

    private static func clean(_ authority: String) -> String? {
        if genericAuthorities.contains(where: { authority.hasPrefix($0) }) { return nil }
        var name = authority
        for prefix in namePrefixes where name.hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count))
        }
        // 去掉尾部的团队号 "(6UDYWU594S)"
        if let range = name.range(of: " \\([A-Z0-9]{6,10}\\)$", options: .regularExpression) {
            name.removeSubrange(range)
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // 自签证书常把邮箱当名字，去掉域名更好读
        if let at = name.firstIndex(of: "@"), at != name.startIndex {
            name = String(name[..<at])
        }
        // 只剩团队号的（Apple Development 常见）不算名字
        guard !name.isEmpty, name.contains(where: { $0.isLetter }) else { return nil }
        return chineseOrder(name)
    }
}
extension AppDeveloper {
    /// 签名证书把中文人名写成「名 姓」，两个词都是中文时换回「姓名」
    static func chineseOrder(_ name: String) -> String {
        let parts = name.split(separator: " ")
        guard parts.count == 2 else { return name }
        let allHan = parts.allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy { scalar in
                (0x4E00...0x9FFF).contains(scalar.value)
                    || (0x3400...0x4DBF).contains(scalar.value)
            }
        }
        guard allHan else { return name }
        return "\(parts[1])\(parts[0])"
    }
}
