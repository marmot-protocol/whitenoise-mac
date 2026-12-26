// coverage:ignore-file
#if DEBUG
    import SwiftUI

    struct DebugBrowserView: View {
        @Bindable var browser: DebugBrowser
        @Binding var appearance: AppearancePreference

        var body: some View {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Menu {
                            ForEach(browser.areas, id: \.self) { area in
                                Button {
                                    browser.chooseArea(area)
                                } label: {
                                    let count = browser.pages[area, default: []].reduce(0) { $0 + $1.shown.count }
                                    Text(verbatim: "\(area) (\(count))")
                                    if area == browser.area { Image(systemName: "checkmark") }
                                }
                            }
                        } label: {
                            Text(verbatim: browser.area).lineLimit(1).truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .disabled(browser.areas.isEmpty)
                        .help(Text(verbatim: browser.area))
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
                        MessagesSearchField(text: $browser.search, placeholder: "Find a state")
                        Menu {
                            Picker(selection: $browser.filter) {
                                ForEach(DebugBrowser.Filter.allCases, id: \.self) { filter in
                                    Text(verbatim: filter.rawValue).tag(filter)
                                }
                            } label: {
                                Text(verbatim: "Status")
                            }
                            .pickerStyle(.inline)
                            Divider()
                            Toggle(isOn: $browser.changedOnly) {
                                Text(verbatim: "Changed on This Branch")
                            }
                            .disabled(browser.changed == nil)
                            Text(verbatim: "Estimated from files. Shared changes can be missed.")
                        } label: {
                            HStack(spacing: 4) {
                                Image(
                                    systemName: browser.changedOnly
                                        ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
                                )
                                Text(verbatim: browser.filter.rawValue)
                            }
                        }
                        .controlSize(.small)
                        .fixedSize()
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
                            VStack(spacing: 8) {
                                Text(verbatim: "No matching states").foregroundStyle(.secondary)
                                if browser.filtering {
                                    Button {
                                        browser.clearFilters()
                                    } label: {
                                        Text(verbatim: "Clear Filters")
                                    }
                                }
                            }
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
