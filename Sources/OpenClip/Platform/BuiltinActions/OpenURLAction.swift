// OpenURLAction.swift
// OpenClip
//
// Implements URL opening actions using macOS NSWorkspace workspace services.
import Foundation
#if canImport(AppKit)
import AppKit
#endif
import Core

public struct OpenURLAction: ConfigurableAction {
    public static let actionID = "builtin.openurl"
    public let id = OpenURLAction.actionID
    public var title: String { String(localized: "Open Link") }
    public let icon = ActionIcon.symbol("link")
    private let settingsStore: SettingsStore
    private let browsers: InstalledBrowsers

    public init() {
        self.init(settingsStore: DefaultSettingsStore.shared, browsers: .shared)
    }

    init(settingsStore: SettingsStore, browsers: InstalledBrowsers) {
        self.settingsStore = settingsStore
        self.browsers = browsers
    }
    
    @MainActor
    public func isEnabled(for context: ActionContext) -> Bool {
        return !context.selection.detectedContent(for: [.url]).urls.isEmpty
    }
    
    @MainActor
    public func perform(_ context: ActionContext) async throws -> ActionResult {
        let pinned = pickerBrowsers()
        return Self.open(context, in: pinned.count == 1 ? pinned[0].bundleID : nil)
    }

    /// Opens every link in `bundleID`, or, when nil, in the source browser else the default handler.
    @MainActor
    static func open(_ context: ActionContext, in bundleID: String?) -> ActionResult {
        var seen = Set<String>()
        let urls = context.selection.detectedContent(for: [.url]).urls
            .filter { seen.insert($0).inserted }
            .compactMap { URL(string: $0) }
        if !urls.isEmpty {
            let sourceBundleID = context.selection.sourceApp.bundleIdentifier
            let results: [ActionResult] = urls.map { url in
                if let browserID = bundleID ?? BrowserDetector.browserToOpen(url, sourceBundleIdentifier: sourceBundleID) {
                    return .openURLInApp(url: url, appBundleIdentifier: browserID)
                }
                return .openURL(url)
            }
            return results.count == 1 ? results[0] : .sequence(results)
        }
        return .failure(NSError(
            domain: Constants.actionErrorDomain,
            code: Constants.actionErrorCode,
            userInfo: [NSLocalizedDescriptionKey: String(localized: "No valid URL found in selection.")]
        ))
    }
    
    public func extractURL(from text: String) -> URL? {
        Self.extractFirstURL(from: text)
    }

    public static func extractFirstURL(from text: String) -> URL? {
        NativeContentDetector.urls(in: text).first
    }

    // MARK: - Browser Picker

    /// The browsers the Picker offers, in user order; empty when "Choose a browser each time" is off.
    @MainActor
    func pickerBrowsers() -> [DetectedBrowser] {
        guard settingsStore.get(.openLinkChoosesBrowser) else { return [] }
        return Self.arrange(browsers.current(), settingsStore: settingsStore).filter {
            Self.isShown($0, overrides: settingsStore.get(.openLinkBrowserOverrides))
        }
    }

    static func isShown(_ browser: DetectedBrowser, overrides: [String: Bool]) -> Bool {
        overrides[browser.bundleID] ?? BrowserDetector.isBrowser(bundleIdentifier: browser.bundleID)
    }

    /// Stored order first, then the rest alphabetically by name.
    static func arrange(_ list: [DetectedBrowser], settingsStore: SettingsStore) -> [DetectedBrowser] {
        let order = settingsStore.get(.extensionGroupMemberOrder)[actionID] ?? []
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return list.sorted { lhs, rhs in
            let l = rank[lhs.bundleID] ?? Int.max, r = rank[rhs.bundleID] ?? Int.max
            if l != r { return l < r }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}

extension OpenURLAction: PopupRowProviding {
    /// The Picker row replaces Open Link only in the bar; hotkeys, the palette and custom groups keep
    /// the plain action, which is why its own chrome never becomes `.showSubActions`.
    @MainActor
    func popupRow() -> any Action {
        let choices = pickerBrowsers()
        return choices.count >= 2 ? OpenLinkPickerAction(base: self, browsers: choices) : self
    }
}

private struct OpenLinkPickerAction: Action, SubActionProviding {
    let base: OpenURLAction
    let browsers: [DetectedBrowser]

    var id: String { base.id }
    var title: String { base.title }
    var icon: ActionIcon { base.icon }
    var chrome: ActionChrome {
        ActionChrome(badge: .none, rowStyle: .standard, popupBehavior: .showSubActions, source: .builtin)
    }

    @MainActor
    func isEnabled(for context: ActionContext) -> Bool { base.isEnabled(for: context) }

    @MainActor
    func perform(_ context: ActionContext) async throws -> ActionResult { try await base.perform(context) }

    @MainActor
    func subActions(in catalog: [any Action]) -> [any Action] {
        browsers.map(OpenInBrowserAction.init)
    }
}

private struct OpenInBrowserAction: Action {
    let browser: DetectedBrowser

    var id: String { "\(OpenURLAction.actionID).browser.\(browser.bundleID)" }
    var title: String { String(localized: "Open in \(browser.name)") }
    var icon: ActionIcon { .local(browser.appURL) }

    @MainActor
    func isEnabled(for context: ActionContext) -> Bool {
        !context.selection.detectedContent(for: [.url]).urls.isEmpty
    }

    @MainActor
    func perform(_ context: ActionContext) async throws -> ActionResult {
        OpenURLAction.open(context, in: browser.bundleID)
    }
}
