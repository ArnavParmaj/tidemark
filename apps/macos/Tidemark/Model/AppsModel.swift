import AppKit
import Observation

/// The app uninstaller: installed apps with sizes and last use, each app's leftovers by exact
/// bundle ID, and leftovers of apps that are gone. Removal goes through the Clean Up review.
@MainActor @Observable
final class AppsModel {
    struct App: Identifiable {
        var id: String { path }
        let path: String
        let name: String
        let bundleID: String
        let version: String
        let lastUsed: Date?
        /// Owned by the system: removal asks for the Mac password.
        let admin: Bool
        let appStore: Bool
        var bytes: UInt64?
        var cask: String?
        /// Loaded when the row is opened.
        var leftovers: [AppLeftover]?
    }

    struct OrphanGroup: Identifiable {
        var id: String { bundleID }
        let bundleID: String
        var items: [CleanItem]
    }

    private let cleanup: CleanupModel
    var apps: [App] = []
    var loading = false
    var orphans: [OrphanGroup]?
    var loadingOrphans = false
    var selected: Set<String> = []

    init(cleanup: CleanupModel) { self.cleanup = cleanup }

    var home: String { cleanup.home }
    /// Where apps are looked for. A test home only ever offers its own apps.
    var appDirs: [String] {
        cleanup.testHome ? [home + "/Applications"] : ["/Applications", NSHomeDirectory() + "/Applications"]
    }

    var totalBytes: UInt64 { apps.reduce(0) { $0 + ($1.bytes ?? 0) } }

    // MARK: Loading

    /// Lists and sizes the apps once; apps removed through Tidemark are taken off the list.
    /// Loading again would drop opened leftovers while their ticks stay.
    func load() {
        guard !loading, apps.isEmpty else { return }
        loading = true
        let dirs = appDirs, home = home, test = cleanup.testHome
        Task {
            // Info.plists and Spotlight lookups are slow: off the main actor with the sizing.
            var list = await Task.detached {
                var list = AppsModel.listApps(in: dirs)
                let byPath = Dictionary(
                    (test ? [] : brewCasks(home: home)).map { ($0.appPath, $0.token) },
                    uniquingKeysWith: { a, _ in a })
                for i in list.indices {
                    list[i].bytes = allocSize(path: list[i].path)
                    list[i].cask = byPath[list[i].path]
                }
                return list
            }.value
            list.sort { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
            apps = list
            loading = false
        }
    }

    /// Apps directly in each folder and one folder down (vendors' folders). Links are skipped,
    /// as are apps without a bundle ID, Apple's system apps and Tidemark itself.
    nonisolated static func listApps(in dirs: [String]) -> [App] {
        let fm = FileManager.default
        var found: [String] = []
        for dir in dirs {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                let p = dir + "/" + name
                guard isRealDir(p) else { continue }
                if name.hasSuffix(".app") {
                    found.append(p)
                } else if !name.hasPrefix(".") {
                    for sub in (try? fm.contentsOfDirectory(atPath: p)) ?? [] where sub.hasSuffix(".app") && isRealDir(p + "/" + sub) {
                        found.append(p + "/" + sub)
                    }
                }
            }
        }
        let own = Bundle.main.bundleIdentifier ?? "io.github.arnavparmaj.tidemark"
        return found.compactMap { path in
            guard !path.hasPrefix("/System/"), let b = Bundle(path: path), let id = b.bundleIdentifier,
                  id != own else { return nil }
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            let version = b.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
            let lastUsed = NSMetadataItem(url: URL(fileURLWithPath: path))?.value(forAttribute: "kMDItemLastUsedDate") as? Date
            // Moving a folder needs write access to it and to the folder it is in.
            let admin = !fm.isWritableFile(atPath: path) || !fm.isWritableFile(atPath: (path as NSString).deletingLastPathComponent)
            let appStore = fm.fileExists(atPath: path + "/Contents/_MASReceipt")
            return App(path: path, name: name, bundleID: id, version: version, lastUsed: lastUsed,
                       admin: admin, appStore: appStore)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    nonisolated private static func isRealDir(_ p: String) -> Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: p) else { return false }
        return a[.type] as? FileAttributeType == .typeDirectory
    }

    /// Reads an app's leftovers (sizes them too) the first time its row is opened.
    func loadLeftovers(_ app: App) {
        guard app.leftovers == nil else { return }
        let (home, id, name) = (home, app.bundleID, app.name)
        Task {
            let found = await Task.detached { appLeftovers(home: home, bundleId: id, appName: name) }.value
            if let i = apps.firstIndex(where: { $0.path == app.path }) { apps[i].leftovers = found }
        }
    }

    /// Leftovers of apps that are gone. Installed means anywhere on the Mac (Spotlight) or
    /// running, including every bundle inside an app: extensions keep data under their own IDs.
    func findOrphans() {
        guard !loadingOrphans else { return }
        loadingOrphans = true
        let (home, test, dirs) = (home, cleanup.testHome, appDirs)
        let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        Task {
            let found = await Task.detached {
                // Spotlight may not have indexed every app, so the app folders always count too.
                let listed = AppsModel.listApps(in: dirs).map(\.path)
                let appPaths = test ? listed : Array(Set(listed + AppsModel.spotlightApps()))
                let ids = AppsModel.bundleIDs(inside: appPaths) + running
                return appOrphans(home: home, installed: ids)
            }.value
            orphans = found.map { o in
                OrphanGroup(bundleID: o.bundleId, items: o.leftovers.map { leftoverItem($0, bundleID: o.bundleId, appName: o.bundleId) })
            }
            loadingOrphans = false
        }
    }

    nonisolated static func spotlightApps() -> [String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["kMDItemContentType == 'com.apple.application-bundle'"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// Bundle IDs of each app and of every bundle nested in it (extensions, helpers, XPC services).
    nonisolated static func bundleIDs(inside apps: [String]) -> [String] {
        let kinds: Set<String> = ["app", "appex", "xpc", "bundle", "plugin", "framework", "systemextension", "saver", "prefPane"]
        var ids: [String] = []
        for app in apps {
            if let id = Bundle(path: app)?.bundleIdentifier { ids.append(id) }
            guard let e = FileManager.default.enumerator(atPath: app + "/Contents") else { continue }
            for case let rel as String in e {
                let ext = (rel as NSString).pathExtension
                // Images and translations hold no bundles; skipping them makes this several times faster.
                if (rel as NSString).lastPathComponent == "Resources" || ext == "lproj" {
                    e.skipDescendants()
                } else if kinds.contains(ext), let id = Bundle(path: app + "/Contents/" + rel)?.bundleIdentifier {
                    ids.append(id)
                }
            }
        }
        return ids
    }

    // MARK: Items for the review

    func appItem(_ a: App) -> CleanItem {
        CleanItem(id: "app:" + a.path, ruleID: "app.uninstall", title: a.name, path: a.path, bytes: a.bytes ?? 0, tier: 4,
                  command: a.cask.map { ["brew", "uninstall", "--cask", $0] } ?? [], fallbackTrash: false, findingID: nil,
                  explain: "", rebuild: "", requiresNotRunning: [a.bundleID],
                  appRoot: (a.path as NSString).deletingLastPathComponent, admin: a.admin && a.cask == nil)
    }

    func leftoverItem(_ l: AppLeftover, bundleID: String, appName: String) -> CleanItem {
        CleanItem(id: "left:" + l.path, ruleID: "app.leftover", title: "\(appName): \(l.kind)", path: l.path, bytes: l.bytes,
                  tier: 4, command: [], fallbackTrash: false, findingID: nil, explain: "",
                  rebuild: l.maybeShared ? "Matched by the app's name, not its ID: another app may use it too." : "",
                  requiresNotRunning: [bundleID], appRoot: (l.path as NSString).deletingLastPathComponent)
    }

    var allItems: [CleanItem] {
        apps.flatMap { a in [appItem(a)] + (a.leftovers ?? []).map { leftoverItem($0, bundleID: a.bundleID, appName: a.name) } }
            + (orphans ?? []).flatMap(\.items)
    }
    var selectedItems: [CleanItem] { allItems.filter { selected.contains($0.id) } }
    var selectedBytes: UInt64 { selectedItems.reduce(0) { $0 + $1.bytes } }

    func review() {
        cleanup.review(selectedItems) { [weak self] done in
            guard let self else { return }
            selected.subtract(done)
            apps.removeAll { done.contains("app:" + $0.path) }
            for i in apps.indices { apps[i].leftovers?.removeAll { done.contains("left:" + $0.path) } }
            if orphans != nil {
                for i in orphans!.indices { orphans![i].items.removeAll { done.contains($0.id) } }
                orphans!.removeAll { $0.items.isEmpty }
            }
        }
    }
}
