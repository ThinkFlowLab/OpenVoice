import AppKit
import SwiftUI

/// The product mark, docs/assets/openvoice-mark.svg, which build-app.sh
/// copies into the app's Resources. Without it (a bare `swift run`) views
/// show an SF Symbol instead.
@MainActor
enum BrandIcon {
    static let image: NSImage? = Bundle.main.url(forResource: "openvoice-mark", withExtension: "svg")
        .flatMap(NSImage.init(contentsOf:))
}

struct BrandIconView: View {
    var size: CGFloat = 18

    var body: some View {
        Group {
            if let image = BrandIcon.image {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: "waveform").resizable()
            }
        }
        .scaledToFit()
        .frame(width: size, height: size)
    }
}
