import AppKit
import SwiftUI

/// The product mark (Resources/openvoice-mark.svg), loaded once and reused
/// everywhere it's shown: the Settings window's header, and the three
/// modes' floating surfaces (the Transcribe/Translate overlay HUD, the
/// Agent chat window). The menu bar status item uses a status-dependent SF
/// Symbol instead (DictationController.statusSymbolName) — not this. NSImage
/// renders SVG natively from a file URL (macOS 11+) — no asset catalog or
/// third-party SVG library needed for a Swift-Package-only app like this one.
enum BrandIcon {
    static let image: NSImage? = {
        // The packaged .app has this at Contents/Resources (standard
        // location — see build-app.sh) — checked first since that's what
        // actually running via `open Something.app` is. Falls back to
        // SwiftPM's own generated resource bundle for plain `swift build`/
        // `swift run`, where there's no Contents/Resources at all.
        let packaged = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/openvoice-mark.svg")
        if let image = NSImage(contentsOf: packaged) { return image }
        guard let url = Bundle.module.url(forResource: "openvoice-mark", withExtension: "svg") else { return nil }
        return NSImage(contentsOf: url)
    }()
}

/// `size` is the rendered square side, since NSImage doesn't participate in
/// SwiftUI's font-based symbol sizing the way `Image(systemName:)` does.
/// Falls back to an SF Symbol if the bundled SVG somehow failed to load,
/// rather than showing nothing.
struct BrandIconView: View {
    var size: CGFloat = 18

    var body: some View {
        Group {
            if let image = BrandIcon.image {
                Image(nsImage: image)
                    .resizable()
            } else {
                Image(systemName: "waveform")
                    .resizable()
            }
        }
        .scaledToFit()
        .frame(width: size, height: size)
    }
}
