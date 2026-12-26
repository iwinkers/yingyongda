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
        if let signed = await signingName(app.path) { return signed }
        if isStoreApp(app.path) {
            if let artist = await AppStoreChecker.lookup(bundleId: app.bundleId)?.artistName,
               !artist.isEmpty {
                return chineseOrder(artist)
            }
        }
        return copyrightName(app.path, appName: app.name)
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

    private static func isStoreApp(_ url: URL) -> Bool {
        if AppScanner.isIOSWrapper(url) { return true }
        return FileManager.default.fileExists(
            atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path
        )
    }

    /// codesign -dvv 会打印签名授权链，第一条非系统授权就是开发者
    private static func signingName(_ url: URL) async -> String? {
        let r = await Shell.run("/usr/bin/codesign", ["-dvv", url.path])
        for line in r.output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("Authority=") else { continue }
            let value = String(text.dropFirst("Authority=".count))
            if let name = clean(value) { return name }
        }
        return nil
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
