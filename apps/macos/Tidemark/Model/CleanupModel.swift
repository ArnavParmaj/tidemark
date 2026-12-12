import AppKit
import Observation

/// One thing that can be cleaned: a rule's finding, a simulator runtime or simulator, or a
/// simulator left over from a runtime.
struct CleanItem: Identifiable, Hashable {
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
    var selected: Set<String> = []

    /// Review sheet state.
    var reviewing = false
    var problems: [String: String] = [:]
    var running = false
    var current = ""
    var outcomes: [CleanOutcome]?

    init(scanner: Scanner) {
        self.scanner = scanner
        #if DEBUG
        home = ProcessInfo.processInfo.environment["TIDEMARK_HOME"] ?? NSHomeDirectory()
        #else
        home = NSHomeDirectory()
        #endif
    }

    var allItems: [CleanItem] { (groups + simulators).flatMap { $0.items + $0.leftovers } }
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

    // MARK: Review and clean

    /// Records what each finding looks like now; the review screen shows anything that can't be cleaned.
    func review() {
        outcomes = nil
        problems = [:]
        let ids = selectedItems.compactMap(\.findingID)
        for p in scanner.prepare(ids: ids) {
            if let e = p.error { problems["f\(p.id)"] = e }
        }
        reviewing = true
    }

    func clean() {
        let items = selectedItems.filter { problems[$0.id] == nil }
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
            let done = Set(results.filter { $0.error == nil }.map(\.id))
            selected.subtract(done)
            for i in groups.indices { groups[i].items.removeAll { done.contains($0.id) } }
            groups.removeAll { $0.items.isEmpty }
            for i in simulators.indices { simulators[i].leftovers.removeAll { done.contains($0.id) } }
            simulators.removeAll { $0.items.allSatisfy { done.contains($0.id) } }
            Feedback.finished()
        }
    }

    private func clean(_ item: CleanItem) async -> CleanOutcome {
        if let id = item.findingID {
            let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
            if let e = scanner.check(id: id, running: running) { return fail(item, e) }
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
    func putBack(_ e: HistoryEntry) -> String? {
        let error = historyRestore(dir: historyDir, index: e.index, now: Int64(Date().timeIntervalSince1970))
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
                   command: o.trashURL == nil ? o.item.command.joined(separator: " ") : "", error: o.error ?? "")
    }

    private func fail(_ item: CleanItem, _ why: String) -> CleanOutcome {
        CleanOutcome(item: item, error: why, trashURL: nil, commandOutput: "")
    }
}
