// coverage:ignore-file
#if DEBUG
    import SwiftUI

    struct DebugBrowserView: View {
        @Bindable var browser: DebugBrowser
        @Binding var appearance: AppearancePreference

        private func allSelection<Value: Hashable>(_ selection: Binding<Set<Value>>) -> Binding<Bool> {
            Binding(get: { selection.wrappedValue.isEmpty }, set: { _ in selection.wrappedValue = [] })
        }

        private func membership<Value: Hashable>(_ value: Value, in selection: Binding<Set<Value>>) -> Binding<Bool> {
            Binding(
                get: { selection.wrappedValue.contains(value) },
                set: { enabled in
                    if enabled { selection.wrappedValue.insert(value) } else { selection.wrappedValue.remove(value) }
                })
        }

        private var areaLabel: String {
            if browser.selectedAreas.isEmpty { return "All Areas" }
            if browser.selectedAreas.count == 1, let area = browser.selectedAreas.first { return area }
            return "\(browser.selectedAreas.count) Areas"
        }

        private var statusLabel: String {
            if browser.reviews.isEmpty { return "All Statuses" }
            if browser.reviews.count == 1, let review = browser.reviews.first { return review.rawValue }
            return "\(browser.reviews.count) Statuses"
        }

        var body: some View {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        DebugFilterButton(title: areaLabel) {
                            Toggle(isOn: allSelection($browser.selectedAreas)) {
                                Text(verbatim: "All Areas")
                            }
                            Divider()
                            ForEach(browser.areas, id: \.self) { area in
                                Toggle(isOn: membership(area, in: $browser.selectedAreas)) {
                                    HStack(spacing: 4) {
                                        Text(verbatim: area)
                                        Spacer(minLength: 12)
                                        let counts = browser.areaCounts[area, default: [:]]
                                        if counts.isEmpty {
                                            DebugCountBadge(number: 0, review: .unreviewed)
                                        }
                                        ForEach(DebugBrowser.Review.allCases, id: \.self) { review in
                                            if let count = counts[review] {
                                                DebugCountBadge(number: count, review: review)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        Picker(selection: $appearance) {
                            Text(verbatim: "System").tag(AppearancePreference.system)
                            Text(verbatim: "Light").tag(AppearancePreference.light)
                            Text(verbatim: "Dark").tag(AppearancePreference.dark)
                        } label: {
                            Text(verbatim: "Appearance")
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                        .fixedSize()
                        .help(Text(verbatim: "Switch between Light and Dark (⌃⌥⌘T)"))
                    }
                    HStack(spacing: 8) {
                        DebugFilterButton(title: statusLabel) {
                            Toggle(isOn: allSelection($browser.reviews)) {
                                Text(verbatim: "All Statuses")
                            }
                            Divider()
                            ForEach(DebugBrowser.Review.allCases, id: \.self) { review in
                                Toggle(isOn: membership(review, in: $browser.reviews)) {
                                    HStack {
                                        Text(verbatim: review.rawValue)
                                        Spacer(minLength: 12)
                                        DebugCountBadge(
                                            number: browser.reviewCounts[review, default: 0], review: review)
                                    }
                                }
                            }
                            Divider()
                            Toggle(isOn: $browser.changedOnly) {
                                Text(verbatim: "Changed on This Branch")
                            }
                            .disabled(browser.changed == nil)
                            Text(
                                verbatim: browser.verifiedChanges == nil
                                    ? "Estimated from files. Shared changes can be missed."
                                    : "Dots mark verified changes in this build."
                            )
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        Picker(selection: $browser.comments) {
                            ForEach(DebugBrowser.Comments.allCases, id: \.self) { option in
                                Text(verbatim: option.rawValue).tag(option)
                            }
                        } label: {
                            Text(verbatim: "Comments")
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                    .controlSize(.small)
                    HStack(spacing: 8) {
                        MessagesSearchField(text: $browser.search, placeholder: "Find a state")
                        if browser.filtering {
                            Button {
                                browser.clearFilters()
                            } label: {
                                Text(verbatim: "Clear Filters")
                            }
                            .controlSize(.small)
                        }
                    }
                    if browser.changedOnly {
                        HStack {
                            Text(
                                verbatim: browser.verifiedChanges == nil
                                    ? "Changed on this branch · Estimated from files"
                                    : "Changed on this branch · Verified"
                            )
                            .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                browser.changedOnly = false
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.plain)
                            .help(Text(verbatim: "Remove branch filter"))
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
                DebugBrowserOutline(browser: browser)
                    .overlay {
                        if browser.groups.isEmpty {
                            Text(verbatim: "No matching states").foregroundStyle(.secondary)
                        }
                    }
            }
            .tint(.primary)
        }
    }

    /// A popover keeps multiple choices available and preserves the custom badge layout.
    private struct DebugFilterButton<Options: View>: View {
        let title: String
        @ViewBuilder let options: () -> Options
        @State private var isPresented = false

        var body: some View {
            Button {
                isPresented.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text(verbatim: title).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                }
                .frame(maxWidth: .infinity)
            }
            .help(Text(verbatim: title))
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                let list = VStack(alignment: .leading, spacing: 8, content: options)
                    .toggleStyle(.checkbox)
                    .controlSize(.regular)
                    .padding(12)
                ViewThatFits(in: .vertical) {
                    list.fixedSize(horizontal: false, vertical: true)
                    ScrollView { list }
                }
                .frame(width: DebugPickerView.width)
                .frame(maxHeight: 440)
            }
        }
    }

    #Preview("Review filter") {
        DebugFilterButton(title: "All Statuses") {
            Toggle(isOn: .constant(true)) { Text(verbatim: "All Statuses") }
            DebugCountBadge(number: 178, review: .unreviewed)
        }
        .padding()
    }

    private struct DebugBrowserOutline: NSViewRepresentable {
        let browser: DebugBrowser
        @Environment(\.isEnabled) private var isEnabled

        func makeNSView(context: Context) -> NSScrollView {
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            let outline = DebugStateOutline(frame: scroll.contentView.bounds)
            outline.configure()
            scroll.documentView = outline
            return scroll
        }

        func updateNSView(_ view: NSScrollView, context: Context) {
            guard let outline = view.documentView as? DebugStateOutline else { return }
            outline.isEnabled = isEnabled
            outline.update(browser)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
            let size = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 360, height: 300))
            return CGSize(
                width: size.width.isFinite ? size.width : 360, height: size.height.isFinite ? size.height : 300)
        }
    }

    #Preview("State browser") {
        DebugBrowserView(browser: DebugBrowser(), appearance: .constant(.system))
            .frame(width: 340, height: 500)
    }

    #Preview("Search results") {
        let browser = DebugBrowser()
        browser.search = "Sign In"
        return DebugBrowserOutline(browser: browser).frame(width: 380, height: 440)
    }
#endif
