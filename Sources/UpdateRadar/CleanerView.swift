import SwiftUI
import AppKit

// MARK: - 通用清理列表页（孤立文件 / 安装器与备份 / 重复项）

struct CleanListPage: View {
    let hint: String
    let loader: () -> [CleanItem]

    @State private var items: [CleanItem] = []
    @State private var selected = Set<String>()
    @State private var scanning = false
    @State private var confirmTrash = false
    @State private var message: String?
    @State private var showMessage = false

    private var chosen: [CleanItem] { items.filter { selected.contains($0.id) } }
    private var chosenSize: Int64 { chosen.reduce(0) { $0 + $1.size } }
    private var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                if scanning {
                    ProgressView().controlSize(.small)
                    Text("正在扫描…")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                } else if items.isEmpty {
                    Text(hint)
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                } else {
                    Text("共 \(items.count) 项 · \(Cleanup.humanSize(totalSize))")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(scanning ? "扫描中…" : "重新扫描") { scan() }
                    .controlSize(.large)
                    .disabled(scanning)
                Button(selected.isEmpty ? "移到废纸篓" : "移到废纸篓（\(selected.count) 项 · \(Cleanup.humanSize(chosenSize))）") {
                    confirmTrash = true
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .disabled(selected.isEmpty || scanning)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Divider()

            if scanning && items.isEmpty {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text(hint).font(.system(size: 13.5)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.seal")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("很干净，没有可清理的项目")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(items) { item in
                        CleanRow(item: item, isOn: selected.contains(item.id)) {
                            toggle(item)
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
        }
        .onAppear {
            if items.isEmpty && !scanning { scan() }
        }
        .alert("移到废纸篓？", isPresented: $confirmTrash) {
            Button("取消", role: .cancel) {}
            Button("移到废纸篓", role: .destructive) { trash() }
        } message: {
            Text("将把 \(chosen.count) 项（约 \(Cleanup.humanSize(chosenSize))）移到废纸篓，之后可在废纸篓里恢复。")
        }
        .alert("已清理", isPresented: $showMessage) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private func toggle(_ item: CleanItem) {
        if selected.contains(item.id) {
            selected.remove(item.id)
        } else {
            selected.insert(item.id)
        }
    }

    private func scan() {
        guard !scanning else { return }
        scanning = true
        selected.removeAll()
        let work = loader
        Task.detached(priority: .userInitiated) {
            let result = work()
            await MainActor.run {
                items = result
                selected.removeAll()
                scanning = false
            }
        }
    }

    private func trash() {
        let targets = chosen
        guard !targets.isEmpty else { return }
        scanning = true
        Task.detached(priority: .userInitiated) {
            let outcome = Cleanup.trash(targets)
            await MainActor.run {
                let ids = Set(targets.map(\.id))
                items.removeAll { ids.contains($0.id) }
                selected.removeAll()
                scanning = false
                message = "已移到废纸篓 \(outcome.count) 项，释放 \(Cleanup.humanSize(outcome.freed))。"
                showMessage = true
            }
        }
    }
}

private struct CleanRow: View {
    let item: CleanItem
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: toggle) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17))
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.system(size: 14.5, weight: .medium))
                    .lineLimit(1)
                Text(item.path)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Text(item.detail)
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            Text(Cleanup.humanSize(item.size))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 78, alignment: .trailing)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
    }
}

// MARK: - 重复项（按组列出每份文件的位置，比较后再决定删哪一份）

struct DuplicatePage: View {
    @State private var groups: [Cleanup.DuplicateGroup] = []
    @State private var selected = Set<String>()
    @State private var scanning = false
    @State private var confirmTrash = false
    @State private var message: String?
    @State private var showMessage = false

    private var chosen: [CleanItem] {
        groups.flatMap(\.files).filter { selected.contains($0.id) }
    }
    private var chosenSize: Int64 { chosen.reduce(0) { $0 + $1.size } }
    private var releasable: Int64 { groups.reduce(0) { $0 + $1.extraSize } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                if scanning {
                    ProgressView().controlSize(.small)
                    Text("正在比对文件内容…")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                } else if groups.isEmpty {
                    Text("正在查找内容完全相同的文件…")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                } else {
                    Text("共 \(groups.count) 组 · 可释放 \(Cleanup.humanSize(releasable))")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(scanning ? "扫描中…" : "重新扫描") { scan() }
                    .controlSize(.large)
                    .disabled(scanning)
                Button(selected.isEmpty ? "移到废纸篓" : "移到废纸篓（\(selected.count) 项 · \(Cleanup.humanSize(chosenSize))）") {
                    confirmTrash = true
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .disabled(selected.isEmpty || scanning)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Divider()

            if scanning && groups.isEmpty {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text("正在比对桌面、下载、文稿里的文件内容…")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if groups.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.seal")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("没有内容重复的文件")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(groups) { group in
                            groupCard(group)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                }
            }
        }
        .onAppear {
            if groups.isEmpty && !scanning { scan() }
        }
        .alert("移到废纸篓？", isPresented: $confirmTrash) {
            Button("取消", role: .cancel) {}
            Button("移到废纸篓", role: .destructive) { trash() }
        } message: {
            Text("将把 \(chosen.count) 项（约 \(Cleanup.humanSize(chosenSize))）移到废纸篓，之后可在废纸篓里恢复。")
        }
        .alert("已清理", isPresented: $showMessage) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private func groupCard(_ group: Cleanup.DuplicateGroup) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(group.files.enumerated()), id: \.element.id) { index, file in
                    fileRow(file, isKeeper: index == 0)
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack(spacing: 8) {
                Text(group.files.first?.name ?? "")
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(Cleanup.humanSize(group.size))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Text("共 \(group.files.count) 份")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func fileRow(_ file: CleanItem, isKeeper: Bool) -> some View {
        let isOn = selected.contains(file.id)
        return HStack(spacing: 10) {
            Button {
                toggle(file)
            } label: {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(isOn ? "取消选择" : "选中后随其他项一起移到废纸篓")

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(file.name)
                        .font(.system(size: 13.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if isKeeper {
                        Text("默认保留这份")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                Text(Cleanup.tildePath(file.path))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 12)
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([file.url])
            }
            .controlSize(.small)
        }
        .padding(.vertical, 3)
    }

    private func toggle(_ item: CleanItem) {
        if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
    }

    private func scan() {
        guard !scanning else { return }
        scanning = true
        selected.removeAll()
        Task.detached(priority: .userInitiated) {
            let result = Cleanup.duplicateGroups()
            await MainActor.run {
                groups = result
                selected.removeAll()
                scanning = false
            }
        }
    }

    private func trash() {
        let targets = chosen
        guard !targets.isEmpty else { return }
        scanning = true
        Task.detached(priority: .userInitiated) {
            let outcome = Cleanup.trash(targets)
            await MainActor.run {
                let ids = Set(targets.map(\.id))
                groups = groups.compactMap { group in
                    let left = group.files.filter { !ids.contains($0.id) }
                    guard left.count > 1 else { return nil }
                    return Cleanup.DuplicateGroup(id: group.id, size: group.size, files: left)
                }
                selected.removeAll()
                scanning = false
                message = "已移到废纸篓 \(outcome.count) 项，释放 \(Cleanup.humanSize(outcome.freed))。"
                showMessage = true
            }
        }
    }
}

// MARK: - 空间占用（磁盘概览 + 分类列表 + 详情，参考 Peel 的三栏结构）

struct SpacePage: View {
    @State private var report: Cleanup.SpaceOverview?
    @State private var scanning = false
    @State private var selectedID: String?
    @State private var query = ""
    @State private var message: String?
    @State private var showMessage = false
    @State private var pendingDelete: Cleanup.SpaceEntry?
    @State private var showConfirm = false
    @State private var deleting = false

    private var filtered: [Cleanup.SpaceEntry] {
        guard let r = report else { return [] }
        let kw = query.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty else { return r.entries }
        return r.entries.filter {
            $0.name.localizedCaseInsensitiveContains(kw) || $0.group.localizedCaseInsensitiveContains(kw)
        }
    }

    private var groupNames: [String] {
        var out: [String] = []
        for e in filtered where !out.contains(e.group) { out.append(e.group) }
        return out
    }

    private var selected: Cleanup.SpaceEntry? {
        guard let id = selectedID else { return nil }
        return report?.entries.first { $0.id == id }
    }

    var body: some View {
        HStack(spacing: 0) {
            listPane
                .frame(width: 380)
            Divider()
            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear {
            if report == nil { report = Cleanup.loadSpaceOverviewCache() }
            if !scanning { scan() }
        }
        .alert("已复制", isPresented: $showMessage) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
        .confirmationDialog(confirmTitle, isPresented: $showConfirm, titleVisibility: .visible) {
            Button(pendingDelete?.isFile == true ? "移到废纸篓" : "删除", role: .destructive) {
                performDelete()
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(confirmMessage)
        }
    }

    private var confirmTitle: String {
        guard let e = pendingDelete else { return "" }
        return e.isFile ? "把「\(e.name)」移到废纸篓？" : "删除「\(e.name)」？"
    }

    private var confirmMessage: String {
        guard let e = pendingDelete else { return "" }
        var lines = ["将释放 \(Cleanup.humanSize(e.size))。"]
        if !e.deleteNote.isEmpty { lines.append(e.deleteNote) }
        if e.isFile { lines.append("文件会移到废纸篓，可以恢复。") }
        return lines.joined(separator: "\n")
    }

    // MARK: 左栏

    private var listPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            diskHeader
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 12)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("搜索空间占用", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 9))
            .padding(.horizontal, 18)
            .padding(.bottom, 8)

            if report?.lacksDiskAccess == true {
                permissionHint
                    .padding(.horizontal, 18)
                    .padding(.bottom, 10)
            }

            Divider()

            if filtered.isEmpty {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                        .opacity(scanning ? 1 : 0)
                    Text(scanning ? "正在统计分类占用…" : "还没有可统计的项目")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selectedID) {
                    ForEach(groupNames, id: \.self) { group in
                        Section {
                            ForEach(filtered.filter { $0.group == group }) { e in
                                row(e).tag(e.id)
                            }
                        } header: {
                            Text(group)
                                .font(.system(size: 11.5))
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private var permissionHint: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.shield")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text("「信息」附件、播客下载、沙盒缓存需要「完全磁盘访问权限」才能统计。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("打开系统设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    private var diskHeader: some View {
        let total = report?.total ?? 0
        let free = report?.free ?? 0
        let used = report?.used ?? 0
        let purgeable = report?.purgeable ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(report == nil ? "—" : Cleanup.humanSize(free))
                    .font(.system(size: 21, weight: .semibold))
                    .monospacedDigit()
                Text("可用")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text("共 \(Cleanup.humanSize(total))")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button {
                    scan()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .disabled(scanning)
                .help("重新统计")
            }
            ProgressView(value: total > 0 ? Double(used) / Double(total) : 0)
                .progressViewStyle(.linear)
                .controlSize(.small)
            HStack(spacing: 6) {
                Text("已使用 \(Cleanup.humanSize(used))")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                if scanning {
                    ProgressView().controlSize(.mini)
                }
                Spacer(minLength: 0)
            }
            if purgeable > 0 {
                Text("可用空间中包含 \(Cleanup.humanSize(purgeable))，macOS 会在需要空间时清除这部分内容。")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ e: Cleanup.SpaceEntry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: e.icon)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(e.name)
                    .font(.system(size: 13.5))
                    .lineLimit(1)
                if !e.note.isEmpty {
                    Text(e.note)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(Cleanup.humanSize(e.size))
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 4)
    }

    // MARK: 右栏

    @ViewBuilder
    private var detailPane: some View {
        if let e = selected {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    detailHeader(e)
                    section("如何释放空间") {
                        Text(e.howTo)
                            .font(.system(size: 13.5))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    section("位置") {
                        VStack(alignment: .leading, spacing: 9) {
                            ForEach(e.paths, id: \.self) { path in
                                pathRow(path)
                            }
                        }
                    }
                    if e.deletable {
                        HStack(spacing: 10) {
                            Button(pendingButtonTitle(e)) {
                                pendingDelete = e
                                showConfirm = true
                            }
                            .controlSize(.large)
                            .disabled(deleting)
                            if deleting {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            VStack(spacing: 8) {
                Text("选择左侧项目")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                Text("可以看到占用位置与释放方式")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func detailHeader(_ e: Cleanup.SpaceEntry) -> some View {
        HStack(alignment: .top, spacing: 16) {
            ZStack {
                Circle()
                    .fill(.quaternary.opacity(0.5))
                    .frame(width: 62, height: 62)
                Image(systemName: e.icon)
                    .font(.system(size: 25))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 9) {
                Text(e.name)
                    .font(.system(size: 21, weight: .semibold))
                HStack(spacing: 6) {
                    pill(e.group)
                    pill(e.deletable ? "可清理" : "仅列出")
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 3) {
                Text(Cleanup.humanSize(e.size))
                    .font(.system(size: 20, weight: .semibold))
                    .monospacedDigit()
                Text("在这台 Mac 上")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func pill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(.quaternary.opacity(0.45), in: Capsule())
    }

    private func section<Content: View>(_ title: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func pathRow(_ path: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "folder")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            Text(Cleanup.tildePath(path))
                .font(.system(size: 12.5))
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
                message = "已复制 \(Cleanup.tildePath(path))"
                showMessage = true
            } label: {
                Image(systemName: "square.on.square")
                    .font(.system(size: 12))
            }
            .buttonStyle(.borderless)
            .help("复制路径")
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } label: {
                Image(systemName: "arrow.right.circle")
                    .font(.system(size: 12))
            }
            .buttonStyle(.borderless)
            .help("在访达中显示")
        }
    }

    // MARK: 动作

    private func scan() {
        guard !scanning else { return }
        scanning = true
        Task.detached(priority: .userInitiated) {
            let r = Cleanup.spaceOverview()
            await MainActor.run {
                report = r
                scanning = false
                if selectedID == nil || !r.entries.contains(where: { $0.id == selectedID }) {
                    selectedID = r.entries.first?.id
                }
            }
        }
    }

    private func pendingButtonTitle(_ e: Cleanup.SpaceEntry) -> String {
        e.isFile ? "移到废纸篓…" : "删除「\(e.name)」…"
    }

    private func performDelete() {
        guard let e = pendingDelete else { return }
        pendingDelete = nil
        deleting = true
        scanning = true
        Task.detached(priority: .userInitiated) {
            let outcome = Cleanup.clearSpaceEntry(e)
            let fresh = Cleanup.spaceOverview()
            await MainActor.run {
                report = fresh
                deleting = false
                scanning = false
                if selectedID == e.id || !fresh.entries.contains(where: { $0.id == selectedID }) {
                    selectedID = fresh.entries.first?.id
                }
                var text: String
                if outcome.freed > 0 {
                    text = "已释放 \(Cleanup.humanSize(outcome.freed))。"
                    if outcome.failed > 0 {
                        text += "有 \(outcome.failed) 项未能删除" + (outcome.error.map { "：\($0)" } ?? "。")
                    }
                } else {
                    text = outcome.error.map { "没有删除任何内容：\($0)" } ?? "没有可删除的内容。"
                }
                message = text
                showMessage = true
            }
        }
    }
}
