// coverage:ignore-file
//  DEBUG-only gallery of the pill control family (C15, M-80), opened from Debug → Control Gallery.
//  A design check, not product UI: its strings are verbatim and never reach the String Catalog.

#if DEBUG
    import AppKit
    import SwiftUI

    struct ControlShapeGalleryScene: Scene {
        static let windowID = "control-shape-gallery"

        var body: some Scene {
            Window(Text(verbatim: "Control Gallery"), id: Self.windowID) {
                ControlShapeGallery()
            }
            .defaultSize(width: 860, height: 960)
        }
    }

    struct ControlShapeGalleryCommands: Commands {
        var body: some Commands {
            CommandMenu(Text(verbatim: "Debug")) {
                ControlShapeGalleryOpenButton()
            }
        }
    }

    private struct ControlShapeGalleryOpenButton: View {
        @Environment(\.openWindow) private var openWindow

        var body: some View {
            Button {
                openWindow(id: ControlShapeGalleryScene.windowID)
            } label: {
                Text(verbatim: "Control Gallery")
            }
        }
    }

    struct ControlShapeGallery: View {
        var body: some View {
            Form {
                GalleryButtonsSection()
                GalleryIconButtonsSection()
                GallerySegmentedSection()
                GalleryPopUpSection()
                GalleryFieldsSection()
                GalleryTextBoxSection()
                GalleryValueRowSection()
            }
            .formStyle(.grouped)
        }
    }

    // MARK: Buttons

    private struct GalleryButtonsSection: View {
        var body: some View {
            Section {
                ForEach(GallerySize.allCases) { size in
                    LabeledContent {
                        GalleryButtonTrio()
                            .controlSize(size.controlSize)
                            .wnButtonShape(.capsule)
                    } label: {
                        Text(verbatim: "Capsule · \(size.name)")
                    }
                }
                LabeledContent {
                    GalleryButtonTrio()
                        .wnButtonShape(.rounded)
                } label: {
                    Text(verbatim: "Now: default .rounded · Regular")
                }
                LabeledContent {
                    GalleryButtonTrio()
                        .wnButtonShape(.capsule)
                        .disabled(true)
                } label: {
                    Text(verbatim: "Capsule · Disabled")
                }
                LabeledContent {
                    GalleryGlassButtons()
                } label: {
                    Text(verbatim: "Glass (26+) · Regular")
                }
            } header: {
                Text(verbatim: "Push buttons")
            } footer: {
                Text(verbatim: "macOS 15.6 keeps AppKit's own push-button geometry whatever shape is asked for.")
            }
        }
    }

    private struct GalleryButtonTrio: View {
        var body: some View {
            HStack {
                Button {
                } label: {
                    Text(verbatim: "Cancel")
                }
                .wnSecondaryButtonStyle()
                Button {
                } label: {
                    Text(verbatim: "Save")
                }
                .wnPrimaryButtonStyle()
                Button(role: .destructive) {
                } label: {
                    Text(verbatim: "Delete")
                }
                .wnDestructiveButtonStyle()
            }
        }
    }

    private struct GalleryGlassButtons: View {
        var body: some View {
            if #available(macOS 26.0, *) {
                HStack {
                    Button {
                    } label: {
                        Text(verbatim: "Not Now")
                    }
                    .buttonStyle(.glass)
                    Button {
                    } label: {
                        Text(verbatim: "Continue")
                    }
                    .buttonStyle(.glassProminent)
                    .tint(WNColor.fillPrimary)
                }
                .buttonBorderShape(.capsule)
            } else {
                Text(verbatim: "Needs macOS 26")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private struct GalleryIconButtonsSection: View {
        var body: some View {
            Section {
                ForEach(GallerySize.allCases) { size in
                    LabeledContent {
                        HStack {
                            ForEach(["chevron.left", "xmark", "plus", "ellipsis"], id: \.self) { symbol in
                                Button {
                                } label: {
                                    Image(systemName: symbol)
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.circle)
                            }
                        }
                        .controlSize(size.controlSize)
                    } label: {
                        Text(verbatim: "Circle · \(size.name)")
                    }
                }
                LabeledContent {
                    HStack {
                        ForEach(["doc.on.doc", "qrcode", "eye", "info.circle", "trash"], id: \.self) { symbol in
                            Button {
                            } label: {
                                Image(systemName: symbol)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                } label: {
                    Text(verbatim: "Borderless glyphs (stay bare)")
                }
            } header: {
                Text(verbatim: "Icon-only buttons")
            }
        }
    }

    // MARK: Segmented

    private struct GallerySegmentedSection: View {
        @State private var selection = 0

        var body: some View {
            Section {
                LabeledContent {
                    GallerySegmentedPicker(selection: $selection)
                } label: {
                    Text(verbatim: "Native, regular (now)")
                }
                LabeledContent {
                    GallerySegmentedPicker(selection: $selection)
                        .buttonBorderShape(.capsule)
                } label: {
                    Text(verbatim: "+ buttonBorderShape(.capsule)")
                }
                LabeledContent {
                    GallerySegmentedPicker(selection: $selection)
                        .controlSize(.large)
                } label: {
                    Text(verbatim: "+ controlSize(.large)")
                }
                LabeledContent {
                    GalleryAppKitCapsuleSegments(selection: $selection)
                        .fixedSize()
                } label: {
                    Text(verbatim: "AppKit borderShape .capsule (26+)")
                }
            } header: {
                Text(verbatim: "Segmented pickers: which one draws a capsule?")
            }
        }
    }

    private struct GallerySegmentedPicker: View {
        @Binding var selection: Int

        var body: some View {
            Picker(selection: $selection) {
                ForEach(Array(GalleryAppearance.allCases.enumerated()), id: \.offset) { index, option in
                    Text(verbatim: option.rawValue).tag(index)
                }
            } label: {
                Text(verbatim: "Appearance")
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .tint(WNColor.switchOnTint)
            .fixedSize()
        }
    }

    private struct GalleryAppKitCapsuleSegments: NSViewRepresentable {
        @Binding var selection: Int

        func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

        func makeNSView(context: Context) -> NSSegmentedControl {
            let control = NSSegmentedControl(
                labels: GalleryAppearance.allCases.map(\.rawValue),
                trackingMode: .selectOne,
                target: context.coordinator,
                action: #selector(Coordinator.changed(_:))
            )
            control.selectedSegmentBezelColor = WNNSColor.switchOnTint
            if #available(macOS 26.0, *) {
                control.borderShape = .capsule
            }
            return control
        }

        func updateNSView(_ control: NSSegmentedControl, context: Context) {
            context.coordinator.selection = $selection
            control.selectedSegment = selection
        }

        final class Coordinator: NSObject {
            var selection: Binding<Int>

            init(selection: Binding<Int>) { self.selection = selection }

            @objc func changed(_ sender: NSSegmentedControl) {
                selection.wrappedValue = sender.selectedSegment
            }
        }
    }

    // MARK: Pop-ups

    private struct GalleryPopUpSection: View {
        @State private var choice = GalleryAppearance.system

        var body: some View {
            Section {
                Picker(selection: $choice) {
                    ForEach(GalleryAppearance.allCases) { option in
                        Text(verbatim: option.rawValue).tag(option)
                    }
                } label: {
                    Text(verbatim: "In a form row (native, keep)")
                }
                LabeledContent {
                    Picker(selection: $choice) {
                        ForEach(GalleryAppearance.allCases) { option in
                            Text(verbatim: option.rawValue).tag(option)
                        }
                    } label: {
                        EmptyView()
                    }
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    Text(verbatim: "Standalone at native width (Report reason)")
                }
            } header: {
                Text(verbatim: "Pop-up pickers")
            }
        }
    }

    // MARK: Fields

    private struct GalleryFieldsSection: View {
        @State private var name = ""
        @State private var filled = "Mara Vale"
        @State private var password = ""
        @State private var megabytes = 2048

        var body: some View {
            Section {
                ForEach(GallerySize.allCases) { size in
                    LabeledContent {
                        HStack {
                            TextField(text: $name) { Text(verbatim: "Name") }
                                .wnPillField()
                            Button {
                            } label: {
                                Text(verbatim: "Save")
                            }
                            .wnPrimaryButtonStyle()
                            .wnButtonShape(.capsule)
                        }
                        .controlSize(size.controlSize)
                    } label: {
                        Text(verbatim: "Automatic · \(size.name)")
                    }
                }
                LabeledContent {
                    TextField(text: $filled) { Text(verbatim: "Name") }
                        .wnPillField(.drawn)
                } label: {
                    Text(verbatim: "Drawn (below 27) · Regular")
                }
                LabeledContent {
                    SecureField(text: $password) { Text(verbatim: "Password") }
                        .wnPillField()
                } label: {
                    Text(verbatim: "Secure · Automatic")
                }
                LabeledContent {
                    SecureField(text: $password) { Text(verbatim: "Password") }
                        .wnPillField(.drawn)
                } label: {
                    Text(verbatim: "Secure · Drawn")
                }
                LabeledContent {
                    TextField(text: $filled) { Text(verbatim: "Name") }
                        .wnPillField()
                        .disabled(true)
                } label: {
                    Text(verbatim: "Disabled")
                }
                LabeledContent {
                    HStack {
                        TextField(value: $megabytes, format: .number) { Text(verbatim: "Limit") }
                            .multilineTextAlignment(.trailing)
                            .wnPillField()
                            .frame(width: 88)
                        Text(verbatim: "MiB")
                            .foregroundStyle(.secondary)
                        Stepper(value: $megabytes, in: 64...65_536, step: 64) { EmptyView() }
                            .labelsHidden()
                    }
                } label: {
                    Text(verbatim: "Number + stepper (Data Usage)")
                }
                LabeledContent {
                    TextField(text: $name) { Text(verbatim: "Name") }
                        .textFieldStyle(.roundedBorder)
                } label: {
                    Text(verbatim: "Now: .roundedBorder")
                }
            } header: {
                Text(verbatim: "Single-line fields")
            } footer: {
                Text(verbatim: "Automatic is the system capsule field on macOS 27; Drawn is the fallback below 27.")
            }
        }
    }

    private struct GalleryTextBoxSection: View {
        @State private var short = ""
        @State private var long =
            "A longer explanation that wraps onto several lines, so the box grows while its corners keep the radius of a one-line field."

        var body: some View {
            Section {
                ForEach([GallerySize.regular, .large]) { size in
                    LabeledContent {
                        TextField(text: $short, axis: .vertical) { Text(verbatim: "Explanation (optional)") }
                            .lineLimit(1...4)
                            .wnTextBox()
                            .controlSize(size.controlSize)
                    } label: {
                        Text(verbatim: "Empty · \(size.name)")
                    }
                    LabeledContent {
                        TextField(text: $long, axis: .vertical) { Text(verbatim: "Description") }
                            .lineLimit(1...6)
                            .wnTextBox()
                            .controlSize(size.controlSize)
                    } label: {
                        Text(verbatim: "Long text · \(size.name)")
                    }
                }
            } header: {
                Text(verbatim: "Multi-line text boxes: fixed radius, never a pill")
            }
        }
    }

    private struct GalleryValueRowSection: View {
        @State private var revealed = false

        var body: some View {
            Section {
                LabeledContent {
                    WNPillValueRow(value: GallerySample.npub) {
                        Button {
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        Button {
                        } label: {
                            Image(systemName: "qrcode")
                        }
                    }
                } label: {
                    Text(verbatim: "Public key")
                }
                LabeledContent {
                    WNPillValueRow(value: revealed ? GallerySample.nsec : String(repeating: "•", count: 40)) {
                        Button {
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        Button {
                            revealed.toggle()
                        } label: {
                            Image(systemName: revealed ? "eye.slash" : "eye")
                        }
                    }
                } label: {
                    Text(verbatim: "Private key")
                }
                LabeledContent {
                    WNPillValueRow(value: GallerySample.address, monospaced: false) {
                        Button {
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                    }
                } label: {
                    Text(verbatim: "Donation address")
                }
            } header: {
                Text(verbatim: "Pill value rows")
            }
        }
    }

    // MARK: Samples

    private enum GallerySize: CaseIterable, Identifiable {
        case small, regular, large

        var id: Self { self }

        var name: String {
            switch self {
            case .small: "Small"
            case .regular: "Regular"
            case .large: "Large"
            }
        }

        var controlSize: ControlSize {
            switch self {
            case .small: .small
            case .regular: .regular
            case .large: .large
            }
        }
    }

    private enum GalleryAppearance: String, CaseIterable, Identifiable {
        case system = "System"
        case light = "Light"
        case dark = "Dark"

        var id: Self { self }
    }

    private enum GallerySample {
        static let npub = "npub13e407cf955d6qy88wumn8ghj7mn0wvhxcmmv9uq3zamnwvaz7tmwdaehgu3w"
        static let nsec = "nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5"
        static let address = "bc1qxy2kgdygjrsqtzq2n0yrf2493p83kkfjhx0wlh"
    }

    #Preview("Control gallery") {
        ControlShapeGallery()
            .frame(width: 860, height: 960)
    }
#endif
