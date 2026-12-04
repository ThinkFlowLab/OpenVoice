import SwiftUI

enum OverlayContent: Equatable {
    case listening
    /// Transcribe/translate while still listening, updated roughly every
    /// 0.6s as HostListenSession's `.partial` events arrive — always the
    /// raw heard speech (the host only streams partials for the ASR step,
    /// never a partial translation), so translate mode shows the source
    /// language live and only swaps to the translation once `.final` lands.
    case liveText(String)
    case transcribing
    case result(text: String, translatedText: String?, speakerLabel: String? = nil)
    case error(String)
}

@MainActor
final class OverlayState: ObservableObject {
    @Published var content: OverlayContent = .listening
    /// Which hotkey's session is running — shown as a small label above
    /// the content so it's clear at a glance whether this is Transcribe/
    /// Translate/Agent. Set by OverlayWindowController.show(_:mode:),
    /// cleared on hide().
    @Published var mode: DictationMode?
}

struct OverlayContentView: View {
    /// Fixed width; height is intrinsic to the content (see each case's
    /// lineLimit below) so OverlayWindowController can measure it via
    /// NSHostingView.fittingSize and resize the window to fit — long
    /// Agent answers no longer get cut off at a fixed window height.
    static let width: CGFloat = 400

    @ObservedObject var state: OverlayState
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // No OS title bar on this borderless HUD, so the product name
            // has to live in the content itself — folded into the same
            // small label row as the mode, rather than its own line, to
            // keep the HUD's footprint the same as before.
            HStack(spacing: 4) {
                BrandIconView(size: 12)
                Text("OpenVoice")
                if let mode = state.mode {
                    Text("· \(mode.label)")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            content
        }
        .padding(16)
        .frame(width: Self.width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.regularMaterial)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(radius: 12)
    }

    @ViewBuilder
    private var content: some View {
        switch state.content {
        case .listening:
            statusRow(icon: "mic.fill", text: tr("Listening…", "正在录音…"), tint: .accentColor)
        case .liveText(let text):
            HStack(spacing: 10) {
                Image(systemName: "mic.fill")
                    .foregroundStyle(Color.accentColor)
                    .font(.title2)
                Text(text)
                    .font(.body)
                    .lineLimit(6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .transcribing:
            statusRow(icon: "waveform", text: tr("Transcribing…", "正在识别…"), tint: .accentColor)
        case .result(let text, let translatedText, let speakerLabel):
            VStack(alignment: .leading, spacing: 4) {
                if let speakerLabel {
                    Text(speakerLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(text)
                    .font(.body)
                    .lineLimit(4)
                if let translatedText, !translatedText.isEmpty {
                    // Agent's answer lives here (see DictationController) and
                    // can run to several sentences — much more room than the
                    // 2-line cap this used to have.
                    Text("→ \(translatedText)")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(10)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .error(let message):
            statusRow(icon: "exclamationmark.triangle.fill", text: message, tint: .red)
        }
    }

    private func statusRow(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .font(.title2)
            Text(text)
                .font(.body)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
