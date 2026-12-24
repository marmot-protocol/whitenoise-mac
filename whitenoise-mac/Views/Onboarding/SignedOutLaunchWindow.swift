import AppKit
import SwiftUI

/// Keeps the window of a signed-out launch invisible while it goes from the messenger's size to the
/// onboarding card's and a tiling window manager moves it. A slow start still shows its splash.
struct SignedOutLaunchWindow: ViewModifier {
    let isStarting: Bool
    @State private var isHidden: Bool

    init(isStarting: Bool, isSignedOut: Bool) {
        self.isStarting = isStarting
        _isHidden = State(initialValue: isStarting && isSignedOut)
    }

    func body(content: Content) -> some View {
        content
            .background { WindowHider(isHidden: isHidden) }
            .task(id: isStarting) {
                try? await Task.sleep(for: isStarting ? .seconds(1) : .milliseconds(300))
                if !Task.isCancelled { isHidden = false }
            }
    }
}

/// Transparent rather than ordered out: SwiftUI orders the window in, and a window manager has to
/// see it to place it.
private struct WindowHider: NSViewRepresentable {
    let isHidden: Bool

    func makeNSView(context: Context) -> HiderView { HiderView() }

    func updateNSView(_ view: HiderView, context: Context) {
        view.hidesWindow = isHidden
    }

    final class HiderView: NSView {
        var hidesWindow = false {
            didSet { applyToWindow() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyToWindow()
        }

        private func applyToWindow() {
            window?.alphaValue = hidesWindow ? 0 : 1
        }
    }
}

#Preview {
    Text(verbatim: "Shown once the launch has settled")
        .frame(width: 300, height: 200)
        .modifier(SignedOutLaunchWindow(isStarting: false, isSignedOut: true))
}
