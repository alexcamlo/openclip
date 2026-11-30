import XCTest
import AppKit
@testable import Core
@testable import OpenClip

@MainActor
final class OpenLinkPickerTests: XCTestCase {
    private var store: MemorySettingsStore!

    private let safari = DetectedBrowser(bundleID: "com.apple.Safari", name: "Safari", appURL: URL(fileURLWithPath: "/Applications/Safari.app"))
    private let chrome = DetectedBrowser(bundleID: "com.google.Chrome", name: "Google Chrome", appURL: URL(fileURLWithPath: "/Applications/Google Chrome.app"))
    private let chatGPT = DetectedBrowser(bundleID: "com.openai.chat", name: "ChatGPT", appURL: URL(fileURLWithPath: "/Applications/ChatGPT.app"))

    override func setUp() {
        super.setUp()
        TestIsolation.reset()
        store = MemorySettingsStore()
    }

    private func makeAction(_ detected: [DetectedBrowser]) async -> OpenURLAction {
        let browsers = InstalledBrowsers { detected }
        await browsers.refresh()
        return OpenURLAction(settingsStore: store, browsers: browsers)
    }

    private func context(_ text: String, source: String = "com.test") -> ActionContext {
        ActionContext(selection: SelectionContext(
            text: text,
            sourceApp: AppIdentity(bundleIdentifier: source, localizedName: "Source"),
            cursorPosition: .zero, timestamp: Date(), appPolicy: .default))
    }

    private func pickerRow(_ action: OpenURLAction) -> (any Action)? {
        let row = action.popupRow()
        return row.chrome.popupBehavior == .showSubActions ? row : nil
    }

    func testSwitchOffKeepsPlainOpenLink() async throws {
        let action = await makeAction([safari, chrome])
        XCTAssertNil(pickerRow(action))
        XCTAssertEqual(action.chrome.popupBehavior, .perform)
        let result = try await action.perform(context("https://a.com", source: "com.apple.Safari"))
        guard case .openURLInApp(_, let bundleID) = result else { return XCTFail("Expected source browser") }
        XCTAssertEqual(bundleID, "com.apple.Safari")
    }

    func testKnownBrowsersShownByDefaultAndOverridesFlipBothWays() async {
        store.set(.openLinkChoosesBrowser, value: true)
        let action = await makeAction([safari, chrome, chatGPT])
        XCTAssertEqual(action.pickerBrowsers().map(\.bundleID), ["com.google.Chrome", "com.apple.Safari"])

        store.set(.openLinkBrowserOverrides, value: ["com.openai.chat": true, "com.apple.Safari": false])
        XCTAssertEqual(action.pickerBrowsers().map(\.bundleID), ["com.openai.chat", "com.google.Chrome"])
    }

    func testStoredOrderFirstThenAlphabetical() async {
        store.set(.openLinkChoosesBrowser, value: true)
        store.set(.openLinkBrowserOverrides, value: ["com.openai.chat": true])
        store.set(.extensionGroupMemberOrder, value: [OpenURLAction.actionID: ["com.apple.Safari", "gone.app"]])
        let action = await makeAction([chrome, chatGPT, safari])
        XCTAssertEqual(action.pickerBrowsers().map(\.name), ["Safari", "ChatGPT", "Google Chrome"])
    }

    func testTwoOrMoreBrowsersShowPickerRowWithChildren() async throws {
        store.set(.openLinkChoosesBrowser, value: true)
        let action = await makeAction([safari, chrome])
        let row = try XCTUnwrap(pickerRow(action))
        XCTAssertEqual(row.id, OpenURLAction.actionID)
        XCTAssertEqual(action.chrome.popupBehavior, .perform, "registered action stays bindable and groupable")
        let children = SubActionResolver().subActions(of: row, in: [])
        XCTAssertEqual(children.map(\.id), ["builtin.openurl.browser.com.google.Chrome", "builtin.openurl.browser.com.apple.Safari"])
        XCTAssertEqual(children.first?.icon, .local(chrome.appURL))
    }

    func testChildOpensEveryLinkInChosenBrowser() async throws {
        store.set(.openLinkChoosesBrowser, value: true)
        let action = await makeAction([safari, chrome])
        let row = try XCTUnwrap(pickerRow(action))
        let chromeChild = try XCTUnwrap(SubActionResolver().subActions(of: row, in: []).first)
        let result = try await chromeChild.perform(context("https://a.com https://b.com https://a.com", source: "com.apple.Safari"))
        guard case .sequence(let effects) = result else { return XCTFail("Expected sequence") }
        XCTAssertEqual(effects.count, 2)
        for effect in effects {
            guard case .openURLInApp(_, let bundleID) = effect else { return XCTFail("Expected openURLInApp") }
            XCTAssertEqual(bundleID, "com.google.Chrome")
        }
    }

    func testOneBrowserOpensDirectlyAndZeroFallsBack() async throws {
        store.set(.openLinkChoosesBrowser, value: true)
        store.set(.openLinkBrowserOverrides, value: ["com.apple.Safari": false])
        let action = await makeAction([safari, chrome])
        XCTAssertNil(pickerRow(action))
        guard case .openURLInApp(_, let one) = try await action.perform(context("https://a.com", source: "com.apple.Safari")) else {
            return XCTFail("Expected openURLInApp")
        }
        XCTAssertEqual(one, "com.google.Chrome")

        store.set(.openLinkBrowserOverrides, value: ["com.apple.Safari": false, "com.google.Chrome": false])
        XCTAssertNil(pickerRow(action))
        guard case .openURL = try await action.perform(context("https://a.com")) else {
            return XCTFail("Expected default handler with no browsers on")
        }
    }

    func testCustomGroupKeepsPlainOpenLink() async throws {
        store.set(.openLinkChoosesBrowser, value: true)
        let action = await makeAction([safari, chrome])
        XCTAssertTrue(ActionIdentity.isEligibleForGrouping(action))
        XCTAssertTrue(ActionIdentity.isBindable(action))
        let group = CustomGroupAction(id: "vgroup.test", title: "G", iconName: "folder", memberActionIDs: [action.id])
        let members = group.subActions(in: [action])
        XCTAssertEqual(members.map(\.id), [action.id])
        XCTAssertEqual(members.first?.chrome.popupBehavior, .perform)
    }

    func testDetectionDropsDuplicatesMissingAndNonApplicationsPaths() {
        let urls = [
            "/Applications/Safari.app",
            "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app",
            "/Users/me/Library/Caches/ms-playwright/chromium/Google Chrome for Testing.app",
            "/Applications/Gone.app",
            "/Applications/Google Chrome.app",
        ].map { URL(fileURLWithPath: $0) }
        let ids = ["Safari": "com.apple.Safari", "Google Chrome for Testing": "com.google.chrome.for.testing",
                   "Gone": "gone", "Google Chrome": "com.google.Chrome"]
        let result = InstalledBrowsers.browsers(
            from: urls,
            bundleID: { ids[$0.deletingPathExtension().lastPathComponent] },
            exists: { !$0.path.contains("Gone") })
        XCTAssertEqual(result.map(\.bundleID), ["com.apple.Safari", "com.google.Chrome"])
        XCTAssertEqual(result.first?.appURL.path, "/Applications/Safari.app")
    }

    func testCryptexSafariPathIsKept() {
        let cryptex = URL(fileURLWithPath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app")
        let result = InstalledBrowsers.browsers(from: [cryptex], bundleID: { _ in "com.apple.Safari" }, exists: { _ in true })
        XCTAssertEqual(result.count, 1)
    }

    func testAppBundleIconLoads() {
        XCTAssertNotNil(LocalIconCache.shared.image(for: URL(fileURLWithPath: "/System/Applications/Calculator.app")))
    }
}
