// coverage:ignore-file
#if DEBUG
    import SwiftUI

    struct DebugBrowserView: View {
        @Bindable var browser: DebugBrowser
        @Binding var appearance: AppearancePreference

        private func membership<Value: Hashable>(_ value: Value, in selection: Binding<Set<Value>>) -> Binding<Bool> {
            Binding(
                get: { selection.wrappedValue.contains(value) },
                set: { enabled in
                    if enabled { selection.wrappedValue.insert(value) }
                    else { selection.wrappedValue.remove(value) }
                })
        }

        private func areaTitle(_ area: String) -> String {
            let counts = browser.areaCounts[area, default: [:]]
            let summary = DebugBrowser.Review.allCases.compactMap { review in
                counts[review].map { "\(review.dot) \($0)" }
            }
            return area + "   " + (summary.isEmpty ? "0" : summary.joined(separator: "  "))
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
                        Menu {
                            Button { browser.selectedAreas = [] } label: {
                                Text(verbatim: "All Areas")
                                if browser.selectedAreas.isEmpty { Image(systemName: "checkmark") }
                            }
                            Divider()
                            ForEach(browser.areas, id: \.self) { area in
                                Toggle(isOn: membership(area, in: $browser.selectedAreas)) {
                                    Text(verbatim: areaTitle(area))
                                }
                            }
                        } label: {
                            Text(verbatim: areaLabel).lineLimit(1).truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .menuActionDismissBehavior(.disabled)
                        .help(Text(verbatim: areaLabel))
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
                        Menu {
                            Button { browser.reviews = [] } label: {
                                Text(verbatim: "All Statuses")
                                if browser.reviews.isEmpty { Image(systemName: "checkmark") }
                            }
                            Divider()
                            ForEach(DebugBrowser.Review.allCases, id: \.self) { review in
                                Toggle(isOn: membership(review, in: $browser.reviews)) {
                                    let count = browser.reviewCounts[review, default: 0]
                                    Text(verbatim: "\(review.dot) \(review.rawValue) (\(count))")
                                }
                            }
                            Divider()
                            Toggle(isOn: $browser.changedOnly) {
                                Text(verbatim: "Changed on This Branch")
                            }
                            .disabled(browser.changed == nil)
                            Text(verbatim: "Estimated from files. Shared changes can be missed.")
                        } label: {
                            Text(verbatim: statusLabel).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .menuActionDismissBehavior(.disabled)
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
                            Button { browser.clearFilters() } label: {
                                Text(verbatim: "Clear Filters")
                            }
                            .controlSize(.small)
                        }
                    }
                    if browser.changedOnly {
                        HStack {
                            Text(verbatim: "Changed on this branch · Estimated from files")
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
