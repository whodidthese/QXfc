import SwiftUI

/// 面板 C：歷史紀錄與工作空間，以分頁切換。
struct SidePanel: View {
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            Picker("側邊面板", selection: Binding(get: { app.sideTab }, set: { app.setSideTab($0) })) {
                Text("歷史").tag(SideTab.history)
                Text("工作空間").tag(SideTab.workspace)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            switch app.sideTab {
            case .history: HistoryList()
            case .workspace: WorkspaceList()
            }
        }
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.03))
    }
}

/// 清單裡的一列檔案。
private struct FileRow: View {
    let title: String
    let subtitle: String
    var trailing: String?
    let isCurrent: Bool
    let isPlaying: Bool
    var isMissing = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.callout)
                        .fontWeight(isCurrent ? .semibold : .regular)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if let trailing {
                    Text(trailing)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isCurrent ? Color.accentColor.opacity(0.14) : Color.primary.opacity(hovering ? 0.06 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isMissing ? 0.45 : 1)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private var icon: String {
        if isMissing { return "questionmark.circle" }
        if isCurrent { return isPlaying ? "speaker.wave.2.fill" : "speaker.fill" }
        return "waveform"
    }
}

private struct EmptyListMessage: View {
    let systemImage: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 歷史

private struct HistoryList: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let entries = app.history.entries
        if entries.isEmpty {
            EmptyListMessage(systemImage: "clock", title: "還沒有歷史紀錄",
                             detail: "播放過的檔案會列在這裡，\n點一下就能再聽一次。")
        } else {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(entries) { entry in
                            row(entry)
                        }
                    }
                    .padding(8)
                }
                Divider()
                HStack {
                    Text("\(entries.count) 個檔案 · ↑↓ 切換")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button("清除") { app.history.clear() }
                        .buttonStyle(.link)
                        .font(.caption)
                        .help("清除歷史紀錄。檔案本身不會被刪除。")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
            }
        }
    }

    private func row(_ entry: HistoryEntry) -> some View {
        let missing = app.history.isMissing(entry)
        return FileRow(
            title: entry.name,
            subtitle: subtitle(entry, missing: missing),
            trailing: entry.duration.map { Format.time($0, fraction: $0 < 60) },
            isCurrent: app.isCurrent(entry.url),
            isPlaying: app.isPlaying,
            isMissing: missing
        ) {
            if app.isCurrent(entry.url) {
                app.restart()
            } else {
                app.load(entry.url, reorderHistory: false)
            }
        }
        .onDrag { NSItemProvider(object: entry.url as NSURL) }
        .contextMenu {
            Button("在 Finder 顯示") { app.revealInFinder(entry.url) }
                .disabled(missing)
            Button("複製到工作空間") { app.copyToWorkspace(entry.url) }
                .disabled(missing)
            Divider()
            Button("從歷史移除") { app.history.remove(entry) }
        }
    }

    private func subtitle(_ entry: HistoryEntry, missing: Bool) -> String {
        if missing { return "找不到檔案（可能已搬走或刪除）" }
        var parts = [entry.folderName]
        if let lufs = entry.lufs { parts.append(Format.decibels(lufs) + " LUFS") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 工作空間

private struct WorkspaceList: View {
    @Environment(AppState.self) private var app

    private static let dateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        formatter.locale = Locale(identifier: "zh-Hant")
        return formatter
    }()

    var body: some View {
        @Bindable var workspace = app.workspace
        if app.workspace.url == nil {
            VStack(spacing: 12) {
                EmptyListMessage(
                    systemImage: "folder.badge.plus", title: "還沒有工作空間",
                    detail: "選一個資料夾來收集要比較的檔案與匯出的成果，\n原始檔不會被更動。")
                    .frame(maxHeight: 170)
                Button("選擇資料夾…") { app.workspace.choose() }
                if !app.workspace.recents.isEmpty {
                    recentsMenu
                        .fixedSize()
                }
                Spacer()
            }
            .padding(.top, 20)
        } else {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        folderMenu
                        Spacer(minLength: 4)
                        Button {
                            app.copyCurrentToWorkspace()
                        } label: {
                            Label("加入目前檔案", systemImage: "plus")
                        }
                        .controlSize(.small)
                        .disabled(app.track == nil || app.track.map { app.workspace.contains($0.url) } == true)
                        .help("把目前播放的檔案複製到工作空間（⌘D）")
                    }
                    Toggle("載入時自動複製到工作空間", isOn: $workspace.autoCopy)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .help("開啟後，之後載入的檔案都會先複製一份進來，播放與編輯的都是副本。")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)

                Divider()

                if app.workspace.files.isEmpty {
                    EmptyListMessage(systemImage: "tray", title: "資料夾裡還沒有音訊檔",
                                     detail: "按「加入目前檔案」，\n或把匯出的成果存到這裡。")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(app.workspace.files) { file in
                                row(file)
                            }
                        }
                        .padding(8)
                    }
                    Divider()
                    HStack {
                        Text("\(app.workspace.files.count) 個檔案 · ↑↓ 切換")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                }
            }
        }
    }

    private var folderMenu: some View {
        Menu {
            Button("在 Finder 打開") { app.workspace.revealInFinder() }
            Button("選擇其他資料夾…") { app.workspace.choose() }
            if app.workspace.recents.count > 1 {
                Divider()
                Section("最近的工作空間") {
                    ForEach(app.workspace.recents, id: \.path) { recent in
                        Button(recent.lastPathComponent) { app.workspace.setCurrent(recent) }
                            .disabled(recent.path == app.workspace.url?.path || !recent.isDirectoryOnDisk)
                    }
                }
            }
            Divider()
            Button("關閉工作空間") { app.workspace.setCurrent(nil) }
        } label: {
            Label(app.workspace.name ?? "", systemImage: "folder.fill")
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .frame(maxWidth: 150, alignment: .leading)
        .help(app.workspace.url?.path ?? "")
    }

    private var recentsMenu: some View {
        Menu("最近的工作空間") {
            ForEach(app.workspace.recents, id: \.path) { recent in
                Button(recent.lastPathComponent) { app.workspace.setCurrent(recent) }
                    .disabled(!recent.isDirectoryOnDisk)
            }
        }
        .menuStyle(.borderlessButton)
    }

    private func row(_ file: WorkspaceFile) -> some View {
        FileRow(
            title: file.name,
            subtitle: Format.fileSize(file.size) + " · " + Self.dateFormatter.localizedString(for: file.modified, relativeTo: Date()),
            isCurrent: app.isCurrent(file.url),
            isPlaying: app.isPlaying
        ) {
            if app.isCurrent(file.url) {
                app.restart()
            } else {
                app.load(file.url, reorderHistory: false)
            }
        }
        .onDrag { NSItemProvider(object: file.url as NSURL) }
        .contextMenu {
            Button("在 Finder 顯示") { app.revealInFinder(file.url) }
            Divider()
            Button("移到垃圾桶", role: .destructive) { app.trash(file) }
        }
    }
}
