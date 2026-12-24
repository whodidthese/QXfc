import SwiftUI
import UniformTypeIdentifiers

/// 主視窗：左邊是播放面板（A）與可展開的編輯面板（B），右邊是可展開的側邊面板（C）。
struct MainView: View {
    @Environment(AppState.self) private var app
    @State private var dropTargeted = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                PlayerPanel()
                if app.showEdit {
                    Divider()
                    EditPanel()
                        .frame(height: Layout.editHeight)
                }
            }
            .frame(minWidth: Layout.minLeftWidth)

            if app.showSide {
                Divider()
                SidePanel()
                    .frame(width: Layout.sideWidth)
            }
        }
        .frame(
            minWidth: Layout.minLeftWidth + (app.showSide ? Layout.sideWidth + 1 : 0),
            minHeight: Layout.minContentHeight(edit: app.showEdit, side: app.showSide)
        )
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if let toast = app.toast {
                ToastView(
                    toast: toast,
                    onReveal: { app.revealInFinder($0) },
                    onPlay: { url in
                        app.dismissToast()
                        app.load(url, reorderHistory: false)
                    },
                    onDismiss: { app.dismissToast() }
                )
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: app.toast?.id)
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            app.open(urls: urls)
            return true
        } isTargeted: { targeted in
            dropTargeted = targeted
        }
        .navigationTitle(app.track?.name ?? "QXfc")
        .navigationSubtitle(app.track.map { Format.summary($0.info) } ?? "")
        .modifier(DocumentProxy(url: app.track?.url))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Toggle(isOn: Binding(get: { app.alwaysOnTop }, set: { app.setAlwaysOnTop($0) })) {
                    Label("Keep on Top", systemImage: app.alwaysOnTop ? "pin.fill" : "pin")
                }
                .help("Keep the window above other windows")

                Toggle(isOn: Binding(get: { app.showEdit }, set: { _ in app.toggleEdit() })) {
                    Label("Edit", systemImage: "slider.horizontal.3")
                }
                .help("Edit panel: trim, volume, conversion (⌘1)")

                Toggle(isOn: Binding(get: { app.showSide }, set: { _ in app.toggleSide() })) {
                    Label("History and Workspace", systemImage: "sidebar.right")
                }
                .help("History and Workspace (⌘2, ⌘3)")
            }
        }
        .background(WindowAccessor { window in
            app.attach(window: window)
        })
    }
}

/// 標題列上的檔案圖示。可以拖到 Finder 或其他 App，按住 ⌘ 點標題可看檔案路徑。
private struct DocumentProxy: ViewModifier {
    let url: URL?

    func body(content: Content) -> some View {
        if let url {
            content.navigationDocument(url)
        } else {
            content
        }
    }
}
