import SwiftUI

/// The OpenVoice window's root view: the product name above the settings.
struct MainWindowView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                BrandIconView(size: 24)
                Text("OpenVoice")
                    .font(.title2.bold())
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 12)

            SettingsView()
        }
        .frame(minWidth: 480, minHeight: 400)
    }
}
