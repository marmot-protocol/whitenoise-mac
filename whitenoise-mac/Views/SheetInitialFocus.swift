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
}

final class InitialFieldFocusResignerView: NSView {
    private var hasScheduled = false
    /// When the sheet joined its window, on `NSEvent.timestamp`'s clock (time since startup).
    private var openedAt: TimeInterval = 0

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !hasScheduled else { return }
        hasScheduled = true
        openedAt = ProcessInfo.processInfo.systemUptime
        // The sheet's window takes key, and with it the automatic first responder, a moment after
        // the content joins it; a few short passes cover that without a timer left running.
        for delay in [0.0, 0.1, 0.25] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.resignAutomaticFieldFocus()
            }
        }
    }

    private func resignAutomaticFieldFocus() {
        // Once the person has clicked or typed in the sheet, the focus is theirs.
        if let event = NSApp.currentEvent, event.timestamp > openedAt,
            [.leftMouseDown, .rightMouseDown, .keyDown].contains(event.type)
        {
            return
        }
        guard let window,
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
