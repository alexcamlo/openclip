// InstalledBrowsers.swift
// OpenClip
//
// Apps LaunchServices reports for `https`, cached so popup render paths never query LaunchServices.
import AppKit

struct DetectedBrowser: Sendable, Equatable {
    let bundleID: String
    let name: String
    let appURL: URL
}

final class InstalledBrowsers: @unchecked Sendable {
    static let shared = InstalledBrowsers()

    private let lock = NSLock()
    private let detect: @Sendable () -> [DetectedBrowser]
    private let maxAge: TimeInterval
    private var snapshot: [DetectedBrowser] = []
    private var detectedAt: Date?
    private var isRefreshing = false

    init(maxAge: TimeInterval = 60, detect: @escaping @Sendable () -> [DetectedBrowser] = InstalledBrowsers.detectFromLaunchServices) {
        self.maxAge = maxAge
        self.detect = detect
    }

    /// The cached list; starts a background refresh when it is missing or older than `maxAge`.
    func current() -> [DetectedBrowser] {
        let (list, isStale) = lock.withLock { () -> ([DetectedBrowser], Bool) in
            let stale = !isRefreshing && (detectedAt.map { Date().timeIntervalSince($0) > maxAge } ?? true)
            if stale { isRefreshing = true }
            return (snapshot, stale)
        }
        if isStale {
            Task.detached(priority: .utility) { [self] in store(detect()) }
        }
        return list
    }

    func refresh() async {
        lock.withLock { isRefreshing = true }
        let detect = self.detect
        let list = await Task.detached(priority: .utility) { detect() }.value
        store(list)
    }

    private func store(_ list: [DetectedBrowser]) {
        lock.withLock {
            snapshot = list
            detectedAt = Date()
            isRefreshing = false
        }
    }

    @Sendable static func detectFromLaunchServices() -> [DetectedBrowser] {
        guard let probe = URL(string: "https://example.com") else { return [] }
        return browsers(from: NSWorkspace.shared.urlsForApplications(toOpen: probe))
    }

    /// Keeps installed apps only: drops duplicates and copies outside an `Applications` folder (e.g.
    /// Chrome for Testing in caches); Safari's Cryptex path still contains `/Applications/`.
    static func browsers(
        from appURLs: [URL],
        bundleID: (URL) -> String? = { Bundle(url: $0)?.bundleIdentifier },
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> [DetectedBrowser] {
        var seen = Set<String>()
        return appURLs.compactMap { url in
            guard url.path.contains("/Applications/"), exists(url),
                  let id = bundleID(url), seen.insert(id).inserted else { return nil }
            return DetectedBrowser(bundleID: id, name: url.deletingPathExtension().lastPathComponent, appURL: url)
        }
    }
}
