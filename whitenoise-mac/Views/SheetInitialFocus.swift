//
//  SheetInitialFocus.swift
//  whitenoise-mac
//
//  Opening a sheet does not put the caret in a field or select its text (M-31). AppKit makes a
//  new sheet's first text field first responder on its own, which SwiftUI's focus state does not
//  see, so this clears that one automatic focus once the sheet is up. The fields keep their
//  order in the key loop: Tab still reaches the first one first.
//

import AppKit
import SwiftUI

extension View {
    /// Leaves every field of this sheet unfocused when it opens; the person clicks or tabs in.
    func opensWithoutFieldFocus() -> some View {
        background(InitialFieldFocusResigner())
    }
}

private struct InitialFieldFocusResigner: NSViewRepresentable {
    func makeNSView(context: Context) -> InitialFieldFocusResignerView { InitialFieldFocusResignerView() }
    func updateNSView(_ view: InitialFieldFocusResignerView, context: Context) {}

    static func dismantleNSView(_ view: InitialFieldFocusResignerView, coordinator: ()) {
        view.stopWatchingInteraction()
    }
}

final class InitialFieldFocusResignerView: NSView {
    private var hasScheduled = false
    /// Set by the first click or key press in the sheet: from then on the focus is the person's.
    private var hasUserInteracted = false
    private var interactionMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else {
            stopWatchingInteraction()
            return
        }
        guard !hasScheduled else { return }
        hasScheduled = true
        // Watched for the whole window of passes below rather than read from `NSApp.currentEvent`
        // at each one, which by then may be the click's mouse-up or a later mouse move.
        interactionMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window === self.window { self.hasUserInteracted = true }
            }
            return event
        }
        // The sheet's window takes key, and with it the automatic first responder, a moment after
        // the content joins it; a few short passes cover that without a timer left running.
        let delays = [0.0, 0.1, 0.25]
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.resignAutomaticFieldFocus()
                if delay == delays.last { self?.stopWatchingInteraction() }
            }
        }
    }

    fileprivate func stopWatchingInteraction() {
        if let interactionMonitor { NSEvent.removeMonitor(interactionMonitor) }
        interactionMonitor = nil
    }

    private func resignAutomaticFieldFocus() {
        guard !hasUserInteracted,
            let window,
            let editor = window.firstResponder as? NSTextView,
            editor.isFieldEditor
        else { return }
        window.makeFirstResponder(nil)
    }
}

#Preview {
    VStack(alignment: .leading) {
        TextField("Name", text: .constant("Design Crew"))
            .textFieldStyle(.roundedBorder)
    }
    .padding()
    .frame(width: 320)
    .opensWithoutFieldFocus()
}
