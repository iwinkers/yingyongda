import SwiftUI
import AppKit

/// 设置面板（⌘,）：自动更新、App Store 检测、忽略列表、版本与更新检查
struct SettingsView: View {
    @ObservedObject var engine: UpdateEngine
    @AppStorage("autoUpdateSelf") private var autoUpdateSelf = false
    @State private var checking = false
    @State private var checkResult: String?

    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $autoUpdateSelf) {
                    Text("自动更新应用搭")
                    Text("每 6 小时静默检查 GitHub Releases，发现新版自动替换并重启")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle(isOn: Binding(
                    get: { !engine.skipAppStore },
                    set: { engine.skipAppStore = !$0 }
                )) {
                    Text("检测 App Store 更新")
                    Text("关闭后跳过通过 App Store 分发的应用")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("更新行为")
            }

            Section {
                if engine.ignoredAppNames.isEmpty {
                    Text("暂无被忽略的应用")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(engine.ignoredAppNames, id: \.id) { item in
                        HStack {
                            Text(item.name)
                            Spacer()
                            Button("恢复检查") {
                                engine.unignore(bundleId: item.id)
                            }
                            .buttonStyle(.link)
                        }
                    }
                }
            } header: {
                Text("已忽略的应用")
            }

            Section {
                LabeledContent("当前版本") {
                    Text(appVersion)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                LabeledContent("更新来源") {
                    if let url = URL(string: "https://github.com/\(SelfUpdate.repo)") {
                        Link(SelfUpdate.repo, destination: url)
                            .font(.caption)
                    }
                }
                HStack {
                    Button(checking ? "正在检查…" : "检查应用搭更新") {
                        Task { await runSelfCheck() }
                    }
                    .disabled(checking)
                    if let result = checkResult {
                        Text(result)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            } header: {
                Text("关于")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func runSelfCheck() async {
        checking = true
        let result = await SelfUpdate.check()
        checking = false
        checkResult = result.message
    }
}
