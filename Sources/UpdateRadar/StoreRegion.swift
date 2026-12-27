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

    /// 系统 App Store 的商店标识（由 Apple 账户所在地区决定，这里只读）
    static var systemStorefrontIdentifier: String? {
        let path = ("~/Library/Preferences/com.apple.itunesstored.plist" as NSString).expandingTildeInPath
        guard let dict = NSDictionary(contentsOfFile: path) as? [String: Any],
              let value = dict["AccountsNotificationPlugin.ActiveStorefrontIdentifier"] as? String,
              !value.isEmpty
        else { return nil }
        return value
    }
}