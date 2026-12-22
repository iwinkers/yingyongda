import SwiftUI
import AppKit

struct RowModel: Identifiable {
    let app: InstalledApp
    let update: AppUpdate?
    var id: String { app.id }
}

enum FilterKind: String, CaseIterable, Identifiable, Hashable {
    case updates
    case auto
    case store
    case brew
    case direct
    case latest

    var id: String { rawValue }

    var title: String {
        switch self {
        case .updates: return "全部可更新"
        case .auto: return "可自动安装"
        case .store: return "App Store"
        case .brew: return "Homebrew"
        case .direct: return "官网直更"
        case .latest: return "已是最新"
        }
    }

    var icon: String {
        switch self {
        case .updates: return "arrow.down.circle.fill"
        case .auto: return "bolt.fill"
        case .store: return "bag.fill"
        case .brew: return "cup.and.saucer.fill"
        case .direct: return "globe"
        case .latest: return "checkmark.seal.fill"
        }
    }
}

struct MainWindow: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var engine: UpdateEngine
    @State private var filter: FilterKind = .updates
    @State private var showLogs = false

    private var current: FilterKind { filter }

    private func count(_ kind: FilterKind) -> Int {
        switch kind {
        case .updates: return engine.updates.count
        case .auto: return engine.autoInstallableCount
        case .store: return engine.updates.filter { $0.channel == .appStore }.count
        case .brew: return engine.updates.filter { $0.channel == .homebrew }.count
        case .direct: return engine.updates.filter { $0.channel == .sparkle }.count
        case .latest: return latestCount
        }
    }

    private var latestCount: Int {
        let updated = Set(engine.updates.map(\.id))
        return engine.allApps.filter { !updated.contains($0.id) }.count
    }

    private var rows: [RowModel] {
        var list: [RowModel]
        if current == .latest {
            let updated = Set(engine.updates.map(\.id))
            list = engine.allApps
                .filter { !updated.contains($0.id) }
                .map { RowModel(app: $0, update: nil) }
        } else {
            var pool = engine.updates
            switch current {
            case .auto: pool = pool.filter(\.canAutoInstall)
            case .store: pool = pool.filter { $0.channel == .appStore }
            case .brew: pool = pool.filter { $0.channel == .homebrew }
            case .direct: pool = pool.filter { $0.channel == .sparkle }
            default: break
            }
            list = pool.map { RowModel(app: $0.app, update: $0) }
        }

        let keyword = engine.searchText.trimmingCharacters(in: .whitespaces)
        if !keyword.isEmpty {
            list = list.filter {
                $0.app.name.localizedCaseInsensitiveContains(keyword)
                    || $0.app.bundleId.localizedCaseInsensitiveContains(keyword)
            }
        }
        return list
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detailView
                .navigationTitle(current.title)
                .navigationSubtitle(subtitle)
        }
        .navigationSplitViewStyle(.balanced)
        .searchable(text: $engine.searchText, placement: .sidebar, prompt: "搜索应用")
        .frame(minWidth: 900, minHeight: 600)
        .background(colorScheme == .dark ? Color(white: 0.16) : Color(white: 0.98))
        .onReceive(NotificationCenter.default.publisher(for: .radarShowLogs)) { _ in
            showLogs = true
        }
        .sheet(isPresented: $showLogs) {
            LogSheet(logs: engine.logs)
        }
    }

    // MARK: - 侧边栏

    private var sidebar: some View {
        List(selection: $filter) {
            Section {
                sideRow(.updates)
                sideRow(.auto)
            }
            Section {
                sideRow(.store)
                sideRow(.brew)
                sideRow(.direct)
            }
            Section {
                sideRow(.latest)
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 200, ideal: 214, max: 260)
        .safeAreaInset(edge: .bottom, spacing: 0) { accountFooter }
    }

    @ViewBuilder
    private func sideRow(_ kind: FilterKind) -> some View {
        let n = count(kind)
        Group {
            if n > 0 {
                Label(kind.title, systemImage: kind.icon)
                    .badge(n)
                    .tag(kind)
            } else {
                Label(kind.title, systemImage: kind.icon)
                    .tag(kind)
            }
        }
        .contextMenu {
            if kind == .store {
                Button(engine.skipAppStore ? "恢复检查 App Store 更新" : "不再检查 App Store 更新") {
                    engine.skipAppStore.toggle()
                }
            }
        }
    }

    private var accountFooter: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 26, height: 26)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 0) {
                Text("应用搭")
                    .font(.system(size: 12, weight: .medium))
                Text("版本 \(appVersion)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
    }

    // MARK: - 详情

    private var detailView: some View {
        content
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if engine.phase.isRunning {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(engine.activity)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    } else {
                        Button {
                            Task { await engine.checkAll() }
                        } label: {
                            Label("重新检查", systemImage: "arrow.clockwise")
                        }
                        .help("重新检查所有应用的更新")

                        Button {
                            Task { await engine.installAll() }
                        } label: {
                            Label("全部更新", systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(engine.autoInstallableCount == 0 || engine.installs.values.contains { !$0.finished })
                        .help("安装所有可自动更新的应用")
                    }
                }
            }
    }

    private var subtitle: String {
        if engine.phase.isRunning { return "正在检查更新…" }
        guard let last = engine.lastCheck else {
            return "已扫描 \(engine.allApps.count) 个应用"
        }
        let time = last.formatted(date: .omitted, time: .shortened)
        return "上次检查 \(time) · \(engine.updates.count) 个可更新"
    }

    @ViewBuilder
    private var content: some View {
        if engine.phase.isRunning && engine.updates.isEmpty && current != .latest {
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                Text(engine.activity.isEmpty ? "正在检查更新…" : engine.activity)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                if case .checking(let done, let total) = engine.phase, total > 0 {
                    ProgressView(value: Double(done) / Double(total))
                        .progressViewStyle(.linear)
                        .frame(width: 220)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
            emptyState
        } else {
            List {
                ForEach(rows) { row in
                    AppRowView(row: row, engine: engine)
                }
            }
            .listStyle(.inset)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: engine.updates.isEmpty ? "checkmark.seal.fill" : "line.3.horizontal.decrease.circle")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(engine.updates.isEmpty ? Color.green : Color.secondary)
            Text(engine.updates.isEmpty ? "全部应用都是最新版本" : "这个筛选下没有应用")
                .font(.system(size: 14, weight: .medium))
            if let last = engine.lastCheck {
                Text("检查于 \(last.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

}

struct AppRowView: View {
    let row: RowModel
    @ObservedObject var engine: UpdateEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 14) {
            Image(nsImage: row.app.icon)
                .resizable()
                .frame(width: 40, height: 40)
                .shadow(color: .black.opacity(0.16), radius: 5, y: 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(row.app.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if let update = row.update {
                        ChannelBadge(channel: update.channel)
                    }
                }
                Text(row.app.bundleId)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let update = row.update {
                HStack(spacing: 7) {
                    Text(row.app.version)
                        .foregroundStyle(.secondary)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.quaternary)
                    Text(update.latestVersion)
                        .foregroundStyle(.primary)
                        .fontWeight(.semibold)
                }
                .font(.system(size: 12, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 196, alignment: .trailing)
            } else {
                Text(row.app.version)
                    .font(.system(size: 12, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(minWidth: 196, alignment: .trailing)
            }

            actionArea
                .frame(width: 158, alignment: .trailing)
        }

            if let notes = row.update?.releaseNotes, !notes.isEmpty {
                notesBlock(notes)
                    .padding(.leading, 54)
                    .padding(.trailing, 6)
                    .padding(.top, 6)
            }
        }
        .padding(.vertical, 6)
        .contextMenu {
            if row.update?.channel == .appStore {
                Button("不再检查 App Store 更新") {
                    engine.skipAppStore = true
                }
                Divider()
            }
            Button("不再检查「\(row.app.name)」") {
                engine.ignore(app: row.app)
            }
        }
    }

    @State private var notesExpanded = false

    private func notesBlock(_ notes: String) -> some View {
        let raw = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = raw.replacingOccurrences(of: "[\\n\\u{2028}]{2,}", with: "\n", options: .regularExpression)
        let needsMore = text.count > 90 || text.contains("\n")
        return VStack(alignment: .trailing, spacing: 2) {
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(notesExpanded ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard needsMore else { return }
                    withAnimation(.easeInOut(duration: 0.15)) { notesExpanded.toggle() }
                }
            if needsMore {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { notesExpanded.toggle() }
                } label: {
                    Text(notesExpanded ? "收起" : "更多")
                        .font(.system(size: 11))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(notesExpanded ? "收起更新日志" : "展开更新日志")
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var actionArea: some View {
        if let update = row.update {
            if let state = engine.installs[update.id] {
                if !state.finished {
                    HStack(spacing: 8) {
                        ProgressView(value: state.fraction ?? 0)
                            .progressViewStyle(.linear)
                            .frame(width: 62)
                        Text(state.phase)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else if state.failed {
                    HStack(spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                        Text(state.message ?? "失败")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(state.message ?? "")
                        Button("重试") {
                            engine.installs[update.id] = nil
                            Task { await engine.install(update) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.green)
                        Text(state.phase)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            } else if update.channel == .appStore, update.storeID != nil {
                Button {
                    Installer.openAppStoreUpdates()
                } label: {
                    Label("去商店更新", systemImage: "arrow.up.forward.app")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help(update.note ?? "打开 App Store 更新列表")
            } else if update.canAutoInstall {
                HStack(spacing: 8) {
                    if let page = update.pageURL, let url = URL(string: page) {
                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            Image(systemName: "safari")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("打开官网")
                    }
                    Button {
                        Task { await engine.install(update) }
                    } label: {
                        Text("更新")
                            .font(.system(size: 11.5, weight: .semibold))
                            .frame(width: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                }
            } else {
                HStack(spacing: 8) {
                    Text("需手动")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .help(update.note ?? "")
                    if let page = update.pageURL, let url = URL(string: page) {
                        Button("下载页") {
                            NSWorkspace.shared.open(url)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .font(.system(size: 11.5))
                    }
                }
            }
        } else {
            HStack(spacing: 5) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                Text("最新")
                    .font(.system(size: 11.5))
            }
            .foregroundStyle(.tertiary)
        }
    }
}

struct LogSheet: View {
    let logs: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("更新日志")
                        .font(.system(size: 19, weight: .bold))
                    Text("\(logs.count) 条记录")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(logs.enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .font(.system(size: 11.5, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
                .onAppear {
                    if !logs.isEmpty { proxy.scrollTo(logs.count - 1, anchor: .bottom) }
                }
            }
        }
        .frame(width: 740, height: 460)
        .background(.regularMaterial)
    }
}
