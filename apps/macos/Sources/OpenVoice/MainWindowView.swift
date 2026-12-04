import SwiftUI

/// The "settings" window's root view — a single tabbed window instead of
/// three separate dialogs, so vocabulary/history/settings all live in one
/// place the user can navigate without reopening anything.
struct MainWindowView: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        // Window("OpenVoice", id: "settings")'s title doesn't actually show
        // in the title bar here — a TabView as a Window scene's root content
        // takes over that space with its own tab bar on macOS, leaving the
        // title bar blank. So the product name has to live in the content
        // instead, above the TabView so it's visible on every tab.
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                BrandIconView(size: 24)
                Text("OpenVoice")
                    .font(.title2.bold())
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 4)

            TabView {
                VocabularyView()
                    .tabItem { Label(tr("Vocabulary", "词库"), systemImage: "text.book.closed") }

                HistoryView()
                    .tabItem { Label(tr("History", "历史"), systemImage: "clock.arrow.circlepath") }

                ModelsView()
                    .tabItem { Label(tr("Model", "模型"), systemImage: "cpu") }

                SettingsView()
                    .tabItem { Label(tr("Settings", "设置"), systemImage: "gearshape") }
            }
        }
        .frame(minWidth: 480, minHeight: 400)
    }
}
