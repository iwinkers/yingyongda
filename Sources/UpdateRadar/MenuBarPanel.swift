import SwiftUI
import AppKit

struct MenuBarPanel: View {
    @ObservedObject var engine: UpdateEngine

    private var previewUpdates: [AppUpdate] {
        Array(engine.updates.prefix(6))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            if engine.phase.isRunning {
                checkingView
            } else if engine.updates.isEmpty {
                emptyView
            } else {
                listView
            }

            Divider()
            footer
        }
        .frame(width: 372)
        .task { await engine.checkIfNeeded() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("应用搭")
                    .font(.system(size: 14, weight: .semibold))
                Text(engine.phase.isRunning
                     ? engine.activity
                     : (engine.updates.isEmpty ? "全部已是最新" : "\(engine.updates.count) 个应用可更新 · \(engine.autoInstallableCount) 个可自动安装"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await engine.checkAll() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(engine.phase.isRunning)
            .help("重新检查")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var checkingView: some View {
        VStack(spacing: 10) {
            if case .checking(let done, let total) = engine.phase {
                ProgressView(value: total > 0 ? Double(done) / Double(total) : 0)
                    .progressViewStyle(.linear)
                Text("正在核对 \(done) / \(total)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                Text(engine.activity)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 26)
        .frame(maxWidth: .infinity)
    }

    private var emptyView: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 26))
                .foregroundStyle(.green)
            Text("所有应用都是最新版本")
                .font(.system(size: 12))
            if let last = engine.lastCheck {
                Text("检查于 \(last.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private var listView: some View {
        VStack(spacing: 0) {
            ForEach(previewUpdates) { update in
                HStack(spacing: 9) {
                    AppIconView(app: update.app, size: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(update.app.name)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        Text("\(update.app.version) → \(update.latestVersion)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    trailing(for: update)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)

                if update.id != previewUpdates.last?.id {
                    Divider().padding(.leading, 51)
                }
            }

            if engine.updates.count > previewUpdates.count {
                Text("还有 \(engine.updates.count - previewUpdates.count) 个…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 7)
            }
        }
    }

    @ViewBuilder
    private func trailing(for update: AppUpdate) -> some View {
        if let state = engine.installs[update.id], !state.finished {
            HStack(spacing: 5) {
                ProgressView().controlSize(.small)
                Text(state.phase)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else if let state = engine.installs[update.id], state.failed {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .help(state.message)
        } else if update.channel == .appStore, update.storeID != nil {
            Button("去商店更新") {
                Installer.openAppStoreUpdates()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        } else if update.canAutoInstall {
            Button("更新") {
                Task { await engine.install(update) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        } else {
            Button("下载页") {
                if let page = update.pageURL, let url = URL(string: page) {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                openMainWindow()
            } label: {
                Label("查看全部", systemImage: "list.bullet.rectangle")
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)

            Spacer()

            if !engine.updates.isEmpty {
                Button {
                    Task { await engine.installAll() }
                } label: {
                    Label("全部更新", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(engine.autoInstallableCount == 0 || engine.installs.values.contains { !$0.finished })
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func openMainWindow() {
        MainWindowController.shared.show(engine: engine)
    }
}
