import Foundation

/// 商店地区：应用搭查询 App Store 数据（版本、价格、商店链接）时用哪个地区。
///
/// 注意边界：macOS 上 App Store 本身的地区绑定在 Apple 账户上，系统没有
/// 「只切显示地区、不动账号」的开关，所以这里只影响应用搭自己的查询，
/// 既不切换账号，也不写任何系统设置。
struct StoreCountry: Identifiable, Hashable {
    /// ISO 3166-1 alpha-2（小写），iTunes 查询接口的 country 参数
    let code: String
    let name: String
    let currencyCode: String
    let currencySymbol: String

    var id: String { code }
    var chip: String { code.uppercased() }
    var currencyText: String { "\(currencyCode) \(currencySymbol)" }
}

enum StoreRegion {
    static let all: [StoreCountry] = [
        StoreCountry(code: "cn", name: "中国大陆", currencyCode: "CNY", currencySymbol: "¥"),
        StoreCountry(code: "hk", name: "香港", currencyCode: "HKD", currencySymbol: "HK$"),
        StoreCountry(code: "tw", name: "台湾", currencyCode: "TWD", currencySymbol: "NT$"),
        StoreCountry(code: "us", name: "美国", currencyCode: "USD", currencySymbol: "$"),
        StoreCountry(code: "jp", name: "日本", currencyCode: "JPY", currencySymbol: "¥"),
        StoreCountry(code: "kr", name: "韩国", currencyCode: "KRW", currencySymbol: "₩"),
        StoreCountry(code: "sg", name: "新加坡", currencyCode: "SGD", currencySymbol: "S$"),
        StoreCountry(code: "gb", name: "英国", currencyCode: "GBP", currencySymbol: "£"),
        StoreCountry(code: "de", name: "德国", currencyCode: "EUR", currencySymbol: "€"),
        StoreCountry(code: "fr", name: "法国", currencyCode: "EUR", currencySymbol: "€"),
        StoreCountry(code: "ca", name: "加拿大", currencyCode: "CAD", currencySymbol: "C$"),
        StoreCountry(code: "au", name: "澳大利亚", currencyCode: "AUD", currencySymbol: "A$"),
    ]

    static let key = "storeRegion"

    static var currentCode: String {
        let stored = UserDefaults.standard.string(forKey: key) ?? "cn"
        return all.contains { $0.code == stored } ? stored : "cn"
    }

    static var current: StoreCountry {
        all.first { $0.code == currentCode } ?? all[0]
    }

    static func country(code: String) -> StoreCountry? {
        all.first { $0.code == code }
    }

    static func set(_ code: String) {
        guard all.contains(where: { $0.code == code }) else { return }
        UserDefaults.standard.set(code, forKey: key)
    }

    /// 查询顺序：所选地区优先，再用中国大陆 / 美国兜底
    /// （不少 App 只在单一地区上架，兜底能避免整片应用查不到版本）
    static var lookupOrder: [String] {
        var list = [currentCode]
        for fallback in ["cn", "us"] where !list.contains(fallback) {
            list.append(fallback)
        }
        return list
    }

    /// Apple 的 storefront 编号 → 地区中文名。账户商店标识是内部编号（如 143470-18,42），
    /// 翻成地区名用户才看得懂自己到底在哪个商店。
    static let storefrontNames: [String: String] = [
        "143441": "美国", "143442": "法国", "143443": "德国", "143444": "英国",
        "143445": "奥地利", "143446": "比利时", "143447": "芬兰", "143448": "希腊",
        "143449": "爱尔兰", "143450": "意大利", "143451": "卢森堡", "143452": "荷兰",
        "143453": "葡萄牙", "143454": "西班牙", "143455": "加拿大", "143456": "瑞典",
        "143457": "挪威", "143458": "丹麦", "143459": "瑞士", "143460": "澳大利亚",
        "143461": "新西兰", "143462": "日本", "143463": "香港", "143464": "新加坡",
        "143465": "中国大陆", "143466": "韩国", "143467": "印度", "143468": "墨西哥",
        "143469": "俄罗斯", "143470": "台湾", "143471": "越南", "143472": "南非",
        "143473": "马来西亚", "143474": "菲律宾", "143475": "泰国", "143476": "印度尼西亚",
        "143477": "巴基斯坦", "143478": "波兰", "143479": "沙特阿拉伯", "143480": "土耳其",
        "143481": "阿联酋", "143482": "匈牙利", "143483": "智利", "143484": "尼泊尔",
        "143485": "巴拿马", "143486": "斯里兰卡", "143487": "罗马尼亚", "143489": "捷克",
        "143491": "以色列", "143492": "乌克兰", "143493": "科威特", "143494": "克罗地亚",
        "143495": "哥斯达黎加", "143496": "斯洛伐克", "143497": "黎巴嫩", "143498": "卡塔尔",
        "143499": "斯洛文尼亚",
    ]

    /// 账户商店编号（取前 6 位，丢掉后面「-18,42」这类平台后缀）
    static var systemStorefrontID: String? {
        guard let raw = systemStorefrontIdentifier else { return nil }
        let head = raw.split(separator: "-").first.map(String.init) ?? raw
        return head.isEmpty ? nil : head
    }

    /// 账户所在地区名，映射不到就返回 nil
    static var systemStorefrontName: String? {
        guard let id = systemStorefrontID else { return nil }
        return storefrontNames[id]
    }

    /// 系统 App Store 的商店标识（由 Apple 账户所在地区决定，这里只读）
    /// 各地区在系统商店标识里的前缀（Apple 的 AppleStoreCountry 常量）
    static let storefrontIDs: [String: String] = [
        "cn": "143465", "hk": "143463", "tw": "143470", "us": "143441",
        "jp": "143462", "kr": "143466", "sg": "143464", "gb": "143444",
        "de": "143443", "fr": "143442", "ca": "143455", "au": "143460",
    ]

    static func storefrontID(for code: String) -> String? { storefrontIDs[code] }

    /// 本机标识的后半截（语言/店面细分，例如 18,42），换地区时原样保留。
    /// 优先用 App Store 账户缓存里的后缀（App Store 真正发请求时用的那个），
    /// 例如「143470-18,13」的「18,13」；拿不到才退回 itunesstored 里的后缀。
    static var systemStorefrontSuffix: String? {
        if let probe = appStoreAccountStorefront,
           let dash = probe.firstIndex(of: "-") {
            let s = String(probe[probe.index(after: dash)...])
            if !s.isEmpty { return s }
        }
        guard let raw = systemStorefrontIdentifier,
              let dash = raw.firstIndex(of: "-") else { return nil }
        let s = String(raw[raw.index(after: dash)...])
        return s.isEmpty ? nil : s
    }

    /// App Store 自己缓存的账户商店标识（含平台后缀），来自 appstorecomponentsd
    static var appStoreAccountStorefront: String? {
        let path = ("~/Library/Preferences/com.apple.appstorecomponentsd.plist" as NSString).expandingTildeInPath
        guard let dict = NSDictionary(contentsOfFile: path),
              let blob = dict["RebootstrapTrigger_lastAccountState"] as? Data,
              let state = try? PropertyListSerialization.propertyList(from: blob, format: nil) as? [String: Any],
              let value = state["storefrontID"] as? String,
              !value.isEmpty
        else { return nil }
        return value
    }

    /// 清掉 App Store 缓存的账户状态，让它在下次启动时按当前标识重新探测商店
    static func resetAppStoreProbeCache() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        task.arguments = ["delete", "com.apple.appstorecomponentsd", "RebootstrapTrigger_lastAccountState"]
        try? task.run()
        task.waitUntilExit()
    }

    /// App Store 现在实际在用的商店地区名（按它缓存的账户商店标识判断）
    static var appStoreLiveName: String? {
        guard let probe = appStoreAccountStorefront,
              let head = probe.split(separator: "-").first.map(String.init),
              let name = storefrontNames[head]
        else { return nil }
        return "\(name)（\(head)）"
    }

    /// 把本机商店标识的地区换成该地区。只动商店显示，不碰账户。
    @discardableResult
    static func applySystemStorefront(_ code: String) -> Bool {
        guard let id = storefrontID(for: code) else { return false }
        let value = systemStorefrontSuffix.map { "\(id)-\($0)" } ?? id
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        task.arguments = ["write", "com.apple.itunesstored",
                          "AccountsNotificationPlugin.ActiveStorefrontIdentifier", "-string", value]
        do {
            try task.run()
            task.waitUntilExit()
        } catch { return false }
        guard task.terminationStatus == 0 else { return false }
        return systemStorefrontID == id
    }

    static var systemStorefrontIdentifier: String? {
        // 走 cfprefsd 读，刚写完就能读到最新值（直接读文件会被落盘延迟坑到）
        let value = CFPreferencesCopyAppValue(
            "AccountsNotificationPlugin.ActiveStorefrontIdentifier" as CFString,
            "com.apple.itunesstored" as CFString
        ) as? String
        if let value, !value.isEmpty { return value }
        let path = ("~/Library/Preferences/com.apple.itunesstored.plist" as NSString).expandingTildeInPath
        guard let dict = NSDictionary(contentsOfFile: path) as? [String: Any],
              let fallback = dict["AccountsNotificationPlugin.ActiveStorefrontIdentifier"] as? String,
              !fallback.isEmpty
        else { return nil }
        return fallback
    }
}