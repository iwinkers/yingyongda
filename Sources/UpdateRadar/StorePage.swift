import SwiftUI
import AppKit

/// 「切换商店」：选择地区，并把本机 App Store 的商店切到该地区。
/// 只改商店显示，不动 Apple 账户。
struct StorePage: View {
    @ObservedObject var engine: UpdateEngine
    @AppStorage(StoreRegion.key) private var regionCode = "cn"

    /// 切换后的即时反馈文字
    @State private var note: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                regionsCard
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
            Text("App Store 在不同地区上架的应用、价格和版本可能不同。点下面某个地区，应用搭会把本机的 App Store 商店切到那个地区：查版本、查价格，以及打开 App Store 看到的商店都按它来；你的 Apple 账户和购买地区不变。")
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
        .help(isOn ? "打开 App Store 就是\(country.name)商店" : "切到\(country.name)商店")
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
                    Text("打开 App Store")
                        .font(.system(size: 13.5, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .frame(minWidth: 132)
                        .glassCard(radius: 9)
                }
                .buttonStyle(.plain)

                Button {
                    openWebStore(regionCode)
                } label: {
                    Text("看商店网页")
                        .font(.system(size: 13.5, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .frame(minWidth: 104)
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
        // 写本机商店标识并让 App Store 按新地区重开；不触发全量检查
        if StoreRegion.applySystemStorefront(country.code) {
            note = "已切换到\(country.name)商店：打开 App Store 就是\(country.name)商店（账户的购买地区不变）。"
            restartAppStore(openAfter: false)
        } else {
            note = "已记下\(country.name)，但本机商店标识写入失败，App Store 可能仍按账户地区显示。"
        }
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