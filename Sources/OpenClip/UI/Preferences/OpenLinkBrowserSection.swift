// OpenLinkBrowserSection.swift
// OpenClip
//
// Open Link's "Choose a browser each time" switch and the Picker's browser list (on/off, drag to reorder).
import SwiftUI
import AppKit
import Core

struct OpenLinkBrowserSection: View {
    @Setting(SettingKey.openLinkChoosesBrowser) private var choosesBrowser
    @Setting(SettingKey.openLinkBrowserOverrides) private var overrides
    @Setting(SettingKey.extensionGroupMemberOrder) private var memberOrder
    @State private var detected: [DetectedBrowser] = InstalledBrowsers.shared.current()

    private var arranged: [DetectedBrowser] {
        // Reading the wrapped value keeps this view subscribed to order changes.
        _ = memberOrder
        return OpenURLAction.arrange(detected, settingsStore: DefaultSettingsStore.shared)
    }

    var body: some View {
        SettingsCard("Browser") {
            SettingsToggleRow(
                title: "Choose a browser each time",
                info: "Show a list of browsers when you open a link. Nothing changes your default browser.",
                isOn: $choosesBrowser
            )
            if choosesBrowser {
                SettingsDivider()
                let browsers = arranged
                ReorderableRows(
                    ids: browsers.map(\.bundleID),
                    dragPreviewTitle: { id in browsers.first { $0.bundleID == id }?.name ?? id },
                    onMove: { id, gap in
                        memberOrder[OpenURLAction.actionID] = RowReordering.reordering(browsers.map(\.bundleID), moving: id, toGap: gap)
                    },
                    dividerInset: SettingsDesignTokens.sectionCardPaddingH
                ) { id in
                    if let browser = browsers.first(where: { $0.bundleID == id }) {
                        row(for: browser)
                    }
                }
            }
        }
        .task {
            await InstalledBrowsers.shared.refresh()
            detected = InstalledBrowsers.shared.current()
        }
    }

    private func row(for browser: DetectedBrowser) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: browser.appURL.path))
                .resizable()
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            Text(browser.name)
            Spacer()
            Toggle("", isOn: shownBinding(for: browser))
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(Text(browser.name))
        }
        .padding(.horizontal, SettingsDesignTokens.sectionCardPaddingH)
        .padding(.vertical, SettingsDesignTokens.sectionCardPaddingV)
        .contentShape(Rectangle())
    }

    /// Stores only overrides of the known-browser default, so a later known-list change still applies.
    private func shownBinding(for browser: DetectedBrowser) -> Binding<Bool> {
        Binding(
            get: { OpenURLAction.isShown(browser, overrides: overrides) },
            set: { isOn in
                var updated = overrides
                updated[browser.bundleID] = isOn == BrowserDetector.isBrowser(bundleIdentifier: browser.bundleID) ? nil : isOn
                overrides = updated
            }
        )
    }
}
