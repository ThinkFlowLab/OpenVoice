import AppKit
import SwiftUI

/// The app's icon, dragged as the app's file URL, the way Finder drags an app:
/// what the lists in Privacy & Security accept.
struct AppIconDragSource: NSViewRepresentable {
    var size: CGFloat = 28

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}

    final class DragView: NSImageView, NSDraggingSource {
        init() {
            super.init(frame: .zero)
            image = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
            imageScaling = .scaleProportionallyUpOrDown
        }

        required init?(coder: NSCoder) { fatalError("not used from a nib") }

        override func mouseDown(with event: NSEvent) {
            let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
            item.setDraggingFrame(bounds, contents: image)
            // System Settings takes the drop only after the password prompt, so the drag ends as refused:
            // sliding back would look as if OpenVoice wasn't added.
            beginDraggingSession(with: [item], event: event, source: self)
                .animatesToStartingPositionsOnCancelOrFail = false
        }

        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            [.copy, .link, .generic]
        }
    }
}

/// A small window that stays in front of System Settings while it shows a
/// privacy list, with the icon to drag into it and an arrow pointing up at
/// the list. Closes itself once the permission is granted.
@MainActor
enum DragHelper {
    private static var panel: NSPanel?

    static func show(_ title: String, granted: KeyPath<Permissions, Bool>) {
        // `swift run` has no bundle to drag.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        panel?.close()
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = "OpenVoice"
        panel.level = .floating
        panel.hidesOnDeactivate = false  // System Settings becomes the active app
        panel.isReleasedWhenClosed = false
        let content = NSHostingView(rootView: DragHelperView(title: title, granted: granted) { [weak panel] in
            panel?.close()
        })
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.midX - panel.frame.width / 2, y: screen.minY + 40))
        }
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

private struct DragHelperView: View {
    let title: String
    let granted: KeyPath<Permissions, Bool>
    let close: () -> Void
    @ObservedObject private var permissions = Permissions.shared
    @State private var up = false

    var body: some View {
        HStack(spacing: 14) {
            AppIconDragSource().frame(width: 48, height: 48)
            Image(systemName: "arrow.up")
                .font(.title)
                .foregroundStyle(.tint)
                .offset(y: up ? -8 : 0)
                .animation(.easeInOut(duration: 0.6).repeatForever(), value: up)
                .onAppear { up = true }
            if Permissions.supportsAppChoice, granted == \.accessibility {
                Text(Permissions.accessibilityHelp)
                    .frame(width: 300, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(tr("Drag OpenVoice into the \(title) list, then switch it on. macOS asks for your password and adds it a few seconds later.",
                        "把 OpenVoice 拖进「\(title)」列表，然后打开开关。macOS 会要求输入密码，几秒后加入。"))
                    .frame(width: 260, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .onChange(of: permissions[keyPath: granted]) { _, now in if now { close() } }
    }
}
