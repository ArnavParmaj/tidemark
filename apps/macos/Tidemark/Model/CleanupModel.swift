import AppKit
import Observation

/// One thing that can be cleaned: a rule's finding, a simulator runtime or simulator, a
/// simulator left over from a runtime, or an app or one of its leftovers.
struct CleanItem: Identifiable, Hashable {
    static func == (a: CleanItem, b: CleanItem) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    let id: String
    let ruleID: String
    let title: String
    /// Findings only.
    let path: String?
    let bytes: UInt64
    let tier: UInt8
    /// The tool's own command; empty means move to the Trash.
    let command: [String]
    let fallbackTrash: Bool
    let findingID: UInt32?
    let explain: String
    let rebuild: String
    let requiresNotRunning: [String]
    /// Apps and their leftovers: the folder the item must stay in (no rule describes them).
    var appRoot: String? = nil
    /// Owned by the system: moved with the administrator password prompt.
    var admin = false
    /// Duplicates: the copy that stays, by path and file number. Refused if it changed.
    var keep: (path: String, ino: UInt64)? = nil
    /// iPhone and iPad backups: need the extra "I understand" tick.
    var backup = false
    /// Your data, and hard or impossible to get back: a backup, or a command with no undo.
    var needsTick: Bool { backup || (tier >= 3 && !undoable) }
    var undoable: Bool { command.isEmpty }
}

struct CleanOutcome: Identifiable {
    let item: CleanItem
    /// Why it was not cleaned; nil if it was.
    let error: String?
    /// Where the item went in the Trash, for undo (step 4).
    let trashURL: URL?
    let commandOutput: String
    var id: String { item.id }
}

@MainActor @Observable
final class CleanupModel {
    /// A rule's findings, or one simulator runtime with its simulators as leftovers.
    struct Group: Identifiable {
        let id: String
        let title: String
        let explain: String
        let rebuild: String
        let tier: UInt8
        var items: [CleanItem]
        /// Leftovers tied to the group's item, unticked by default (spec 4.7).
        var leftovers: [CleanItem] = []
        var bytes: UInt64 { items.reduce(0) { $0 + $1.bytes } }
    }

    /// The scan on screen; findings and plans belong to it.
    var scanner: Scanner
    /// Rules match against this folder as `~`. Debug builds can point it at a throwaway folder
    /// with TIDEMARK_HOME, so testing never touches real files.
    let home: String
    var testHome: Bool { home != NSHomeDirectory() }

    var groups: [Group] = []
    var simulators: [Group] = []
    var loadingSimulators = false

    /// Docker or Ollama: what it holds, or why that can't be shown.
    struct Tool: Identifiable {
        let id: String
        let note: String?
        var groups: [Group]
    }
    var tools: [Tool] = []
    private var loadingTools = false
    /// Something was removed while the lists were loading, so what comes back may be out of date.
    private var loadToolsAgain = false
    var selected: Set<String> = []

    /// Review sheet state: the items under review, and who to tell what was cleaned.
    var reviewing = false
    var reviewItems: [CleanItem] = []
    private var afterClean: ((Set<String>) -> Void)?
    private let uninstaller = Uninstaller()
    private var planIDs: [String: UInt32] = [:]
    var problems: [String: String] = [:]
    /// The extra tick for items that need one, asked again in every review.
    var understood = false
    var running = false
    var current = ""
    var outcomes: [CleanOutcome]?

    /// `home` is for tests: a throwaway folder. Release builds always use the real home folder.
    init(scanner: Scanner, home: String? = nil) {
        self.scanner = scanner
        #if DEBUG
        self.home = home ?? ProcessInfo.processInfo.environment["TIDEMARK_HOME"] ?? NSHomeDirectory()
        #else
        self.home = NSHomeDirectory()
        #endif
    }

    var allItems: [CleanItem] { (groups + simulators + tools.flatMap(\.groups)).flatMap { $0.items + $0.leftovers } }
    var selectedItems: [CleanItem] { allItems.filter { selected.contains($0.id) } }
    var selectedBytes: UInt64 { selectedItems.reduce(0) { $0 + $1.bytes } }
    var foundBytes: UInt64 { (groups + simulators).reduce(0) { $0 + $1.bytes } }

    /// After every finished scan: what the rules find in it. Selections are dropped, since
    /// item IDs belong to one scan.
    func refresh() {
        selected.removeAll()
        var byRule: [String: Group] = [:]
        var order: [String] = []
        for f in scanner.findings(home: home) {
            let item = CleanItem(id: "f\(f.id)", ruleID: f.ruleId, title: f.ruleName, path: f.path, bytes: f.bytes,
                                 tier: f.tier, command: f.command, fallbackTrash: f.fallbackTrash, findingID: f.id,
                                 explain: f.explain, rebuild: f.rebuild, requiresNotRunning: f.requiresNotRunning)
            if byRule[f.ruleId] == nil {
                order.append(f.ruleId)
                byRule[f.ruleId] = Group(id: f.ruleId, title: f.ruleName, explain: f.explain, rebuild: f.rebuild,
                                         tier: f.tier, items: [])
            }
            byRule[f.ruleId]!.items.append(item)
        }
        groups = order.compactMap { byRule[$0] }.sorted { $0.bytes > $1.bytes }
    }

    /// Reads simulator runtimes from `xcrun simctl` (a second or two). Skipped for a test home:
    /// simulators are always real.
    func loadSimulators() {
        guard !testHome, !loadingSimulators, simulators.isEmpty else { return }
        loadingSimulators = true
        Task {
            let found = await Task.detached { Tidemark.simulators() }.value
            simulators = found.enumerated().map { i, s in
                let item = CleanItem(id: "s\(i)", ruleID: s.ruleId, title: s.name, path: nil, bytes: s.bytes, tier: 2,
                                     command: s.command, fallbackTrash: false, findingID: nil,
                                     explain: s.explain, rebuild: s.rebuild, requiresNotRunning: [])
                let leftovers = s.leftovers.enumerated().map { j, l in
                    CleanItem(id: "s\(i).\(j)", ruleID: "xcode.simulator", title: l.name, path: nil, bytes: l.bytes,
                              tier: 2, command: l.command, fallbackTrash: false, findingID: nil,
                              explain: "", rebuild: "", requiresNotRunning: [])
                }
                return Group(id: item.id, title: s.name, explain: s.explain, rebuild: s.rebuild, tier: 2,
                             items: [item], leftovers: leftovers)
            }
            loadingSimulators = false
        }
    }

    /// Asks Docker and Ollama what they hold, if they are running. Skipped for a test home: both
    /// are always real.
    func loadTools() {
        guard !testHome else { return }
        if loadingTools { loadToolsAgain = true; return }
        loadingTools = true
        let home = home, access = FullDiskAccess.granted
        Task {
            let found = await Task.detached {
                // shortcut: Docker's standard place for its disk; ask Docker if people move it.
                let raw = access ? allocSize(path: home + "/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw") : 0
                let size = raw > 0 ? "Docker's disk file takes \(Bytes.text(raw)) on this Mac. " : ""
                return [("Docker", dockerItems(home: home), size, "After a removal, it can take a while until macOS gets the space back."),
                        ("Ollama", ollamaModels(home: home), "", "")]
            }.value
            tools = found.filter(\.1.installed).map { name, report, size, about in
                let note = size + (report.note ?? (report.items.isEmpty ? "Nothing to remove." : about))
                return Tool(id: name, note: note.isEmpty ? nil : note, groups: Self.toolGroups(report.items))
            }
            let ids = Set(tools.flatMap(\.groups).flatMap(\.items).map(\.id))
            selected = selected.filter { !$0.hasPrefix("tool:") || ids.contains($0) }
            loadingTools = false
            if loadToolsAgain { loadToolsAgain = false; loadTools() }
        }
    }

    /// One group per kind, in the order the engine lists them.
    static func toolGroups(_ items: [ToolItem]) -> [Group] {
        var out: [Group] = []
        for t in items {
            let item = CleanItem(id: "tool:" + t.command.joined(separator: " "), ruleID: t.ruleId, title: t.name, path: nil,
                                 bytes: t.bytes, tier: t.tier, command: t.command, fallbackTrash: false, findingID: nil,
                                 explain: t.explain, rebuild: t.rebuild, requiresNotRunning: [])
            if let i = out.firstIndex(where: { $0.id == t.ruleId }) {
                out[i].items.append(item)
            } else {
                out.append(Group(id: t.ruleId, title: t.kind, explain: t.explain, rebuild: t.rebuild, tier: t.tier, items: [item]))
            }
        }
        return out
    }

    // MARK: Review and clean

    /// The ticked Clean Up items.
    func review() {
        review(selectedItems) { [weak self] done in
            guard let self else { return }
            selected.subtract(done)
            for i in groups.indices { groups[i].items.removeAll { done.contains($0.id) } }
            groups.removeAll { $0.items.isEmpty }
            for i in simulators.indices { simulators[i].leftovers.removeAll { done.contains($0.id) } }
            simulators.removeAll { $0.items.allSatisfy { done.contains($0.id) } }
            // Removing a container can free its image and volumes, so ask again.
            if done.contains(where: { $0.hasPrefix("tool:") }) { loadTools() }
        }
    }

    /// Records what each item looks like now; the review screen shows anything that can't be
    /// cleaned. `afterClean` gets the IDs of the items that were cleaned.
    func review(_ items: [CleanItem], afterClean: @escaping (Set<String>) -> Void) {
        outcomes = nil
        problems = [:]
        understood = false
        reviewItems = items
        self.afterClean = afterClean
        for p in scanner.prepare(ids: items.compactMap(\.findingID)) {
            if let e = p.error { problems["f\(p.id)"] = e }
        }
        planIDs = [:]
        for item in items {
            guard let root = item.appRoot, let path = item.path else { continue }
            let id = UInt32(planIDs.count)
            planIDs[item.id] = id
            let app = item.requiresNotRunning.first ?? ""
            if let e = uninstaller.prepare(id: id, path: path, root: root, bundleId: app, bytes: item.bytes) {
                problems[item.id] = e
            } else if item.backup, let e = BackupsModel.refusal(path) {
                problems[item.id] = e
            }
        }
        reviewing = true
    }

    func clean() {
        let items = reviewItems.filter { problems[$0.id] == nil }
        running = true
        Task {
            var results: [CleanOutcome] = []
            for (n, item) in items.enumerated() {
                current = "\(n + 1) of \(items.count): \(item.title)"
                let o = await clean(item)
                results.append(o)
                // Each item is logged before the next one moves; without a log there is no undo, so stop.
                if let e = record(o) {
                    results += items[(n + 1)...].map { fail($0, "Not started: the history could not be saved (\(e)).") }
                    break
                }
            }
            outcomes = results
            running = false
            // macOS's password prompt can close the sheet; bring it back for the summary.
            reviewing = true
            afterClean?(Set(results.filter { $0.error == nil }.map(\.id)))
            Feedback.finished()
        }
    }

    private func clean(_ item: CleanItem) async -> CleanOutcome {
        let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        if let id = item.findingID, let e = scanner.check(id: id, running: running) { return fail(item, e) }
        if let id = planIDs[item.id], let e = uninstaller.check(id: id, running: running) { return fail(item, e) }
        if item.needsTick && !understood { return fail(item, "You didn't confirm that you understand what this removes.") }
        if item.backup, let e = BackupsModel.refusal(item.path ?? "") { return fail(item, e) }
        if let k = item.keep {
            var st = stat()
            if lstat(k.path, &st) != 0 || UInt64(st.st_ino) != k.ino {
                return fail(item, "The copy you are keeping (\(tilde(k.path, home: home))) is gone or was replaced, so this one stays.")
            }
        }
        // A tool's command acts on the real home folder, so a test home never runs one.
        if !item.command.isEmpty && testHome && !item.fallbackTrash {
            return fail(item, "Commands don't run in test mode.")
        }
        if !item.command.isEmpty && !testHome {
            let (command, home) = (item.command, home)
            let r = await Task.detached { runCommand(command: command, home: home) }.value
            NSLog("Tidemark clean: %@ ran %@ ok=%d", item.ruleID, r.tool, r.ok)
            if r.toolFound || !item.fallbackTrash {
                return CleanOutcome(item: item, error: r.ok ? nil : r.output, trashURL: nil, commandOutput: r.output)
            }
        }
        guard let path = item.path else { return fail(item, "Nothing to move to the Trash.") }
        if item.admin {
            let dest = Admin.trashDestination(for: path)
            if let e = await Admin.move(path, to: dest) { return fail(item, e) }
            return CleanOutcome(item: item, error: nil, trashURL: URL(fileURLWithPath: dest), commandOutput: "")
        }
        var out: NSURL?
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &out)
            return CleanOutcome(item: item, error: nil, trashURL: out as URL?, commandOutput: "")
        } catch {
            return fail(item, error.localizedDescription)
        }
    }

    // MARK: History

    /// The undo log; a test home keeps its own.
    var historyDir: String { home + "/Library/Application Support/Tidemark/history" }
    var history: [HistoryEntry] = []

    func loadHistory() { history = historyEntries(dir: historyDir) }

    /// Puts an item back from the Trash; returns why not, if it couldn't.
    func putBack(_ e: HistoryEntry) async -> String? {
        let now = Int64(Date().timeIntervalSince1970)
        let error: String?
        if e.admin {
            // Moved with the password prompt, so it goes back the same way.
            if !e.restorable || !FileManager.default.fileExists(atPath: e.trashPath) {
                error = "It is no longer in the Trash, or was already put back."
            } else if FileManager.default.fileExists(atPath: e.path) {
                error = historyRecordRestore(dir: historyDir, index: e.index, now: now, error: "Something with the same name is there now.")
                    ?? "Something with the same name is there now."
            } else {
                let moved = await Admin.move(e.trashPath, to: e.path)
                error = historyRecordRestore(dir: historyDir, index: e.index, now: now, error: moved) ?? moved
            }
        } else {
            error = historyRestore(dir: historyDir, index: e.index, now: now)
        }
        loadHistory()
        return error
    }

    func clearHistory() {
        if let e = historyClear(dir: historyDir) { NSLog("Tidemark: clear history failed: %@", e) }
        loadHistory()
    }

    private func record(_ o: CleanOutcome) -> String? {
        historyAdd(dir: historyDir, time: Int64(Date().timeIntervalSince1970), ruleId: o.item.ruleID, name: o.item.title,
                   path: o.item.path ?? "", trashPath: o.trashURL?.path ?? "", bytes: o.item.bytes,
                   command: o.trashURL == nil ? o.item.command.joined(separator: " ") : "", error: o.error ?? "",
                   admin: o.item.admin && o.trashURL != nil)
    }

    private func fail(_ item: CleanItem, _ why: String) -> CleanOutcome {
        CleanOutcome(item: item, error: why, trashURL: nil, commandOutput: "")
    }
}

/// Moves an item the user can't move alone (owned by the system), through macOS's administrator
/// password prompt running one fixed `mv -n`. Tidemark never sees the password. See spike 7.
enum Admin {
    /// A free name in the user's Trash, like Finder's "Name 12.34.56".
    static func trashDestination(for path: String) -> String {
        let trash = NSHomeDirectory() + "/.Trash/"
        let name = (path as NSString).lastPathComponent
        var dest = trash + name
        if FileManager.default.fileExists(atPath: dest) {
            let stamp = Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
            let ext = (name as NSString).pathExtension
            let base = (name as NSString).deletingPathExtension + " " + stamp.replacingOccurrences(of: ":", with: ".")
            dest = trash + (ext.isEmpty ? base : base + "." + ext)
        }
        return dest
    }

    /// Nil on success, else why not. Never overwrites: `mv -n`, then checks the item really moved.
    static func move(_ from: String, to: String) async -> String? {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let cmd = "/bin/mv -n -- \(q(from)) \(q(to))"
        let script = "do shell script \"" + cmd.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\" with administrator privileges"
        return await MainActor.run {
            var err: NSDictionary?
            NSAppleScript(source: script)?.executeAndReturnError(&err)
            if let err {
                return (err[NSAppleScript.errorNumber] as? Int) == -128 ? "Cancelled." : (err[NSAppleScript.errorMessage] as? String ?? "The move failed.")
            }
            let fm = FileManager.default
            return fm.fileExists(atPath: to) && !fm.fileExists(atPath: from) ? nil : "Nothing was moved: something with the same name is there."
        }
    }
}
