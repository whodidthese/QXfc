import SwiftUI

/// 面板 C：歷史紀錄與工作空間，以分頁切換。
struct SidePanel: View {
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            Picker("Side Panel", selection: Binding(get: { app.sideTab }, set: { app.setSideTab($0) })) {
                Text("History").tag(SideTab.history)
                Text("Workspace").tag(SideTab.workspace)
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
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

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
            EmptyListMessage(systemImage: "clock", title: "No history yet",
                             detail: "Files you play are listed here.\nClick one to hear it again.")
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
                    Text("\(entries.count) files · ↑↓ to switch")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button("Clear") { app.history.clear() }
                        .buttonStyle(.link)
                        .font(.caption)
                        .help("Clear the history. The files themselves aren’t deleted.")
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
            Button("Show in Finder") { app.revealInFinder(entry.url) }
                .disabled(missing)
            Button("Copy to Workspace") { app.copyToWorkspace(entry.url) }
                .disabled(missing)
            Divider()
            Button("Remove from History") { app.history.remove(entry) }
        }
    }

    private func subtitle(_ entry: HistoryEntry, missing: Bool) -> String {
        if missing { return String(localized: "File missing (moved or deleted?)") }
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
        // 用介面實際顯示的語言，不用系統地區，兩者可能不同。
        formatter.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        return formatter
    }()

    var body: some View {
        @Bindable var workspace = app.workspace
        if app.workspace.url == nil {
            VStack(spacing: 12) {
                EmptyListMessage(
                    systemImage: "folder.badge.plus", title: "No workspace yet",
                    detail: "Choose a folder to collect files to compare and your exports.\nOriginal files are never changed.")
                    .frame(maxHeight: 170)
                Button("Choose Folder…") { app.workspace.choose() }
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
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            app.copyCurrentToWorkspace()
                        } label: {
                            Label("Add Current File", systemImage: "plus")
                        }
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(app.track == nil || app.track.map { app.workspace.contains($0.url) } == true)
                        .help("Copy the current file to the workspace (⌘D)")
                    }
                    Toggle("Copy files to the workspace when loaded", isOn: $workspace.autoCopy)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .help("When on, files you load are copied here first, and you play and edit the copy.")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)

                Divider()

                if app.workspace.files.isEmpty {
                    EmptyListMessage(systemImage: "tray", title: "No audio files in this folder yet",
                                     detail: "Click “Add Current File”,\nor export your results here.")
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
                        Text("\(app.workspace.files.count) files · ↑↓ to switch")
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
            Button("Open in Finder") { app.workspace.revealInFinder() }
            Button("Choose Another Folder…") { app.workspace.choose() }
            if app.workspace.recents.count > 1 {
                Divider()
                Section("Recent Workspaces") {
                    ForEach(app.workspace.recents, id: \.path) { recent in
                        Button(recent.lastPathComponent) { app.workspace.setCurrent(recent) }
                            .disabled(recent.path == app.workspace.url?.path || !recent.isDirectoryOnDisk)
                    }
                }
            }
            Divider()
            Button("Close Workspace") { app.workspace.setCurrent(nil) }
        } label: {
            Label(app.workspace.name ?? "", systemImage: "folder.fill")
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .menuStyle(.borderlessButton)
        .help(app.workspace.url?.path ?? "")
    }

    private var recentsMenu: some View {
        Menu("Recent Workspaces") {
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
            Button("Show in Finder") { app.revealInFinder(file.url) }
            Divider()
            Button("Move to Trash", role: .destructive) { app.trash(file) }
        }
    }
}
