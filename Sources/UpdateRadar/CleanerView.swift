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

// MARK: - 空间占用

struct SpacePage: View {
    @State private var report: Cleanup.SpaceReport?
    @State private var scanning = false
    @State private var selectedFiles = Set<String>()
    @State private var confirmTrash = false
    @State private var message: String?
    @State private var showMessage = false

    private var chosen: [CleanItem] {
        (report?.bigFiles ?? []).filter { selectedFiles.contains($0.id) }
    }
    private var chosenSize: Int64 { chosen.reduce(0) { $0 + $1.size } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                if let r = report {
                    ProgressView()
                        .controlSize(.small)
                        .opacity(scanning ? 1 : 0)
                    Text("已用 \(Cleanup.humanSize(r.used)) · 可用 \(Cleanup.humanSize(r.free))\(scanning ? " · 更新中…" : "")")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                } else if scanning {
                    ProgressView().controlSize(.small)
                    Text("正在统计磁盘占用…")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(scanning ? "统计中…" : "重新统计") { scan() }
                    .controlSize(.large)
                    .disabled(scanning)
                Button(selectedFiles.isEmpty ? "删除大文件" : "删除大文件（\(selectedFiles.count) · \(Cleanup.humanSize(chosenSize))）") {
                    confirmTrash = true
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .disabled(selectedFiles.isEmpty || scanning)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Divider()

            if let r = report, !scanning || !r.dirs.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        diskCard(r)
                        dirsSection(r)
                        bigFilesSection(r)
                    }
                    .padding(20)
                }
            } else {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text("正在统计目录体积，稍等…")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            if report == nil {
                report = Cleanup.loadSpaceCache()   // 先显示上次结果，避免空等
            }
            if !scanning { scan() }
        }
        .alert("删除大文件？", isPresented: $confirmTrash) {
            Button("取消", role: .cancel) {}
            Button("移到废纸篓", role: .destructive) { trash() }
        } message: {
            Text("将把 \(chosen.count) 个文件（约 \(Cleanup.humanSize(chosenSize))）移到废纸篓。")
        }
        .alert("已清理", isPresented: $showMessage) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private func diskCard(_ r: Cleanup.SpaceReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("磁盘")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Text("\(Cleanup.humanSize(r.used)) / \(Cleanup.humanSize(r.total))")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            ProgressView(value: r.total > 0 ? Double(r.used) / Double(r.total) : 0)
                .progressViewStyle(.linear)
        }
        .padding(16)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }

    private func dirsSection(_ r: Cleanup.SpaceReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("目录占用")
                .font(.system(size: 16, weight: .semibold))
            let maxSize = max(r.dirs.map(\.size).max() ?? 1, 1)
            ForEach(r.dirs) { d in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(d.name).font(.system(size: 14))
                        Spacer()
                        Text(Cleanup.humanSize(d.size))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    ProgressView(value: Double(d.size) / Double(maxSize))
                        .progressViewStyle(.linear)
                        .tint(.accentColor)
                }
            }
        }
    }

    @ViewBuilder
    private func bigFilesSection(_ r: Cleanup.SpaceReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("大文件（500 MB 以上）")
                .font(.system(size: 16, weight: .semibold))
            if r.bigFiles.isEmpty {
                Text("常用目录里没有超大文件")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(r.bigFiles) { f in
                    HStack(spacing: 12) {
                        Button {
                            if selectedFiles.contains(f.id) { selectedFiles.remove(f.id) }
                            else { selectedFiles.insert(f.id) }
                        } label: {
                            Image(systemName: selectedFiles.contains(f.id) ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 17))
                                .foregroundStyle(selectedFiles.contains(f.id) ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.name).font(.system(size: 14)).lineLimit(1)
                            Text(f.path)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 12)
                        Text(Cleanup.humanSize(f.size))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func scan() {
        guard !scanning else { return }
        scanning = true
        selectedFiles.removeAll()
        Task.detached(priority: .userInitiated) {
            let r = Cleanup.spaceReport()
            await MainActor.run {
                report = r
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
                report?.bigFiles.removeAll { ids.contains($0.id) }
                selectedFiles.removeAll()
                scanning = false
                message = "已删除 \(outcome.count) 个文件，释放 \(Cleanup.humanSize(outcome.freed))。"
                showMessage = true
            }
        }
    }
}