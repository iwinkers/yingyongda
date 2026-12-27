import SwiftUI
import AppKit

/// 「切换商店」：选择应用搭查询 App Store 时使用的地区，并按该地区搜应用。
/// 只影响应用搭自己的查询（版本 / 价格 / 商店链接），不切换账号、不改系统设置。
struct StorePage: View {
    @ObservedObject var engine: UpdateEngine
    @AppStorage(StoreRegion.key) private var regionCode = "cn"

    /// 切换后的即时反馈文字
    @State private var note: String?

    @State private var query = ""
    @State private var results: [StoreSearchItem] = []
    @State private var searching = false
    @State private var searchMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                regionsCard
                searchCard
                systemCard
            }
            .padding(.horizontal, RowColumns.contentInset)
            .padding(.top, 6)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 地区选择

    private var regionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择地区")
                .font(.system(size: 15, weight: .semibold))
            Text("App Store 在不同地区上架的应用、价格和版本可能不同。点下面某个地区，应用搭会把本机的 App Store 商店切到那个地区：查版本、查价格、下面的搜索，以及打开 App Store 看到的商店都按它来；你的 Apple 账户和购买地区不变。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 236), spacing: 10)], alignment: .leading, spacing: 10) {
                ForEach(StoreRegion.all) { country in
                    regionRow(country)
                }
            }
            .padding(.top, 2)

            if let note {
                Text(note)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: 12)
    }

    private func regionRow(_ country: StoreCountry) -> some View {
        let isOn = country.code == regionCode
        return Button {
            choose(country)
        } label: {
            HStack(spacing: 11) {
                regionChip(country.chip, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(country.name)
                        .font(.system(size: 14, weight: isOn ? .semibold : .regular))
                    Text(country.currencyText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                if isOn {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.tint)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isOn ? AnyShapeStyle(Color.accentColor.opacity(0.12)) : AnyShapeStyle(Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(isOn ? 0 : 0.55), lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(isOn ? "应用搭正在按\(country.name)商店查询" : "切到\(country.name)商店查询")
    }

    // MARK: - 按地区搜索

    private var searchCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("在\(StoreRegion.current.name)商店里找应用")
                .font(.system(size: 15, weight: .semibold))
            Text("搜索走该地区的 App Store 目录，能查到只在那里上架的 App，价格和版本也是那个地区的。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                TextField("搜索应用，例如 微信", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .glassCard(radius: 9)
                    .onSubmit { Task { await search() } }

                Button {
                    Task { await search() }
                } label: {
                    Text(searching ? "搜索中…" : "搜索")
                        .font(.system(size: 13.5, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassCard(radius: 9)
                }
                .buttonStyle(.plain)
                .disabled(searching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(searching ? 0.6 : 1)
            }

            if let searchMessage {
                Text(searchMessage)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }

            if !results.isEmpty {
                VStack(spacing: 6) {
                    ForEach(results) { item in
                        Button {
                            open(item)
                        } label: {
                            searchRow(item)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: 12)
    }

    private func searchRow(_ item: StoreSearchItem) -> some View {
        HStack(spacing: 11) {
            Group {
                if let url = item.artworkURL {
                    AsyncImage(url: url) { image in
                        image.resizable().interpolation(.high)
                    } placeholder: {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary)
                    }
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary)
                }
            }
            .frame(width: 34, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text(item.trackName)
                    .font(.system(size: 13.5, weight: .medium))
                    .lineLimit(1)
                Text(item.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(item.priceText)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .help("在浏览器打开该应用在\(StoreRegion.current.name)商店的页面")
    }

    // MARK: - 系统商店

    private var systemCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("系统 App Store")
                .font(.system(size: 15, weight: .semibold))

            HStack(spacing: 10) {
                Text("这台 Mac 的 App Store 商店")
                    .font(.system(size: 13.5))
                Spacer(minLength: 8)
                if let name = StoreRegion.systemStorefrontName {
                    Text("\(name)（\(StoreRegion.systemStorefrontID ?? "")）")
                        .font(.system(size: 13.5, weight: .medium))
                } else {
                    Text(StoreRegion.systemStorefrontIdentifier ?? "未读到")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }

            Text("上面点哪个地区，应用搭就把本机的商店标识改成那个地区，并重启 App Store —— 之后打开 App Store 看到的就是该地区的商店：首页内容、价格货币、上架范围都按那个地区来。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            Text("这只改商店显示，不动你的 Apple 账户：账户地区和余额都保持原样，左下角仍显示账户自己的地区与货币；买 App、内购和订阅依旧按账户地区结算，跨区购买下载时 App Store 会按账户地区处理。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    openAppStore()
                } label: {
                    Text(storeButtonTitle)
                        .font(.system(size: 13.5, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassCard(radius: 9)
                }
                .buttonStyle(.plain)

                Button {
                    openWebStore(regionCode)
                } label: {
                    Text("看\(StoreRegion.current.name)商店网页")
                        .font(.system(size: 13.5, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassCard(radius: 9)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: 12)
    }

    // MARK: - 交互

    private func choose(_ country: StoreCountry) {
        // 已选中的地区再点一次也要生效：本机商店可能被别处改回去了
        StoreRegion.set(country.code)
        results = []
        searchMessage = nil
        // 写本机商店标识并让 App Store 按新地区重开；不触发全量检查
        if StoreRegion.applySystemStorefront(country.code) {
            note = "已切换到\(country.name)商店：打开 App Store 就是\(country.name)商店（账户的购买地区不变）。"
            restartAppStore(openAfter: false)
        } else {
            note = "已记下\(country.name)，但本机商店标识写入失败，App Store 可能仍按账户地区显示。"
        }
    }

    /// 本机商店与所选地区一致时只是「打开」，不一致时按钮自己写明会先切换
    private var storeButtonTitle: String {
        if StoreRegion.systemStorefrontID == StoreRegion.storefrontID(for: regionCode) {
            return "打开 App Store"
        }
        return "切到\(StoreRegion.current.name)商店并打开"
    }

    private func openAppStore() {
        _ = StoreRegion.applySystemStorefront(regionCode)
        restartAppStore(openAfter: true)
    }

    /// 重启 App Store 与其后台代理，让新的商店标识立即生效
    private func restartAppStore(openAfter: Bool) {
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.AppStore").isEmpty
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.AppStore")
            .forEach { $0.terminate() }
        for agent in ["appstoreagent", "storekitagent"] {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            task.arguments = [agent]
            try? task.run()
            task.waitUntilExit()
        }
        guard openAfter || running else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/App Store.app"))
        }
    }

    private func openWebStore(_ code: String) {
        guard let url = URL(string: "https://apps.apple.com/\(code)/") else { return }
        NSWorkspace.shared.open(url)
    }

    private func open(_ item: StoreSearchItem) {
        guard let url = URL(string: "https://apps.apple.com/\(regionCode)/app/id\(item.trackId)") else { return }
        NSWorkspace.shared.open(url)
    }

    @MainActor
    private func search() async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        searching = true
        searchMessage = nil
        defer { searching = false }

        var comps = URLComponents(string: "https://itunes.apple.com/search")!
        comps.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "country", value: regionCode),
            URLQueryItem(name: "entity", value: "software"),
            URLQueryItem(name: "limit", value: "20"),
        ]
        guard let url = comps.url else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let decoded = try JSONDecoder().decode(StoreSearchResponse.self, from: data)
            results = decoded.results
            if results.isEmpty {
                searchMessage = "\(StoreRegion.current.name)商店里没找到「\(term)」"
            }
        } catch {
            results = []
            searchMessage = "搜索失败：\(error.localizedDescription)"
        }
    }

    private func regionChip(_ text: String, size: CGFloat) -> some View {
        Text(text)
            .font(.system(size: size * 0.34, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                    .fill(.quaternary)
            )
    }
}

// MARK: - 搜索接口

private struct StoreSearchResponse: Decodable {
    let results: [StoreSearchItem]
}

private struct StoreSearchItem: Decodable, Identifiable {
    let trackId: Int64
    let trackName: String
    let sellerName: String?
    let formattedPrice: String?
    let version: String?
    let artworkUrl60: String?

    var id: Int64 { trackId }

    var artworkURL: URL? {
        artworkUrl60.flatMap { URL(string: $0) }
    }

    /// 副标题：开发者 · 版本
    var subtitle: String {
        var parts: [String] = []
        if let sellerName, !sellerName.isEmpty { parts.append(sellerName) }
        if let version, !version.isEmpty { parts.append("v\(version)") }
        return parts.joined(separator: " · ")
    }

    var priceText: String {
        if let formattedPrice, !formattedPrice.isEmpty { return formattedPrice }
        return "免费"
    }
}