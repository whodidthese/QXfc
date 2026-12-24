import SwiftUI

/// 設定視窗（⌘,）。
struct SettingsView: View {
    @Environment(AppState.self) private var app
    @State private var language = LanguageSetting.current

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Language", selection: Binding(get: { language }, set: { choose($0) })) {
                Text("Follow System").tag(AppLanguage?.none)
                Divider()
                ForEach(AppLanguage.allCases) { language in
                    Text(verbatim: language.nativeName).tag(AppLanguage?.some(language))
                }
            }
            .fixedSize()

            if language != LanguageSetting.atLaunch {
                HStack(spacing: 12) {
                    Text("The change takes effect after you restart QXfc.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    Button("Restart Now") { AppRestart.restart() }
                        .disabled(app.isExporting)
                        .fixedSize()
                }
            }
        }
        .padding(20)
        .frame(minWidth: 380, alignment: .leading)
        .fixedSize()
        // 語言也可能在「系統設定」裡被改過，每次打開視窗都重新讀。
        .onAppear { language = LanguageSetting.current }
    }

    private func choose(_ newValue: AppLanguage?) {
        LanguageSetting.current = newValue
        language = newValue
    }
}
