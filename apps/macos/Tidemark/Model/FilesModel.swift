import AppKit
import Observation

/// Your own files (tier 3): large, old and duplicate files in the last scan. Nothing is ticked
/// for you; removal goes through the Clean Up review, Trash and History.
@MainActor @Observable
final class FilesModel {
    enum Tab: String, CaseIterable, Identifiable { case large = "Large", old = "Old", duplicates = "Duplicates", backups = "Device Backups", attachments = "Attachments"; var id: Self { self } }

    struct OldFile: Identifiable {
        var id: String { file.path }
        let file: YourFile
        /// Spotlight's last-used date, else the access time; nil when neither is known.
        let lastOpened: Date?
    }

    private let cleanup: CleanupModel
    var tab: Tab = .large
    var largeMB: UInt64 = 500 { didSet { loadLists() } }
    var oldMB: UInt64 = 100 { didSet { loadLists() } }
    var oldMonths = 12 { didSet { loadLists() } }
    var dupMB: UInt64 = 1 { didSet { duplicates = nil } }

    var large: [YourFile]?
    var old: [OldFile]?
    var duplicates: [[YourFile]]?
    var dupStatus: DupStatus?
    private var search: DupSearch?
    var root = ""
    var selected: Set<String> = []
    /// The scan the lists belong to.
    private var loadedFor: ObjectIdentifier?

    init(cleanup: CleanupModel) { self.cleanup = cleanup }

    var home: String { cleanup.home }
    private static let mb: UInt64 = 1_000_000

    // MARK: Loading

    /// Loads the lists for the scan on screen, once per scan.
    func appear() {
        let id = ObjectIdentifier(cleanup.scanner)
        guard loadedFor != id else { return }
        loadedFor = id
        cancelDuplicates()
        duplicates = nil
        selected = []
        loadLists()
    }

    func loadLists() {
        let scanner = cleanup.scanner, home = home
        let (lMin, oMin) = (largeMB * Self.mb, oldMB * Self.mb)
        let cutoff = Calendar.current.date(byAdding: .month, value: -oldMonths, to: Date())!
        large = nil
        old = nil
        Task {
            let (r, l, o) = await Task.detached {
                let o = scanner.oldFiles(home: home, minBytes: oMin, before: Int64(cutoff.timeIntervalSince1970)).compactMap { f -> OldFile? in
                    let used = NSMetadataItem(url: URL(fileURLWithPath: f.path))?.value(forAttribute: "kMDItemLastUsedDate") as? Date
                    let last = used ?? (f.accessed > 0 ? Date(timeIntervalSince1970: TimeInterval(f.accessed)) : nil)
                    if let last, last >= cutoff { return nil }  // opened since
                    return OldFile(file: f, lastOpened: last)
                }
                return (scanner.filesRoot(home: home), scanner.largeFiles(home: home, minBytes: lMin), o)
            }.value
            guard scanner === cleanup.scanner else { return }
            (root, large, old) = (r, l, o)
        }
    }

    func findDuplicates() {
        cancelDuplicates()
        let scanner = cleanup.scanner, home = home, min = dupMB * Self.mb, s = DupSearch()
        search = s
        dupStatus = DupStatus(done: 0, total: 0)
        let poll = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if self?.search === s { self?.dupStatus = s.status() } }
        }
        Task {
            let groups = await Task.detached { scanner.duplicates(home: home, minBytes: min, search: s) }.value
            poll.invalidate()
            guard search === s else { return }
            search = nil
            dupStatus = nil
            duplicates = groups
        }
    }

    func cancelDuplicates() {
        search?.cancel()
        search = nil
        dupStatus = nil
    }

    // MARK: Items

    func item(_ f: YourFile, rule: String, note: String = "", keep: (String, UInt64)? = nil) -> CleanItem {
        CleanItem(id: "file:" + f.path, ruleID: rule, title: (f.path as NSString).lastPathComponent, path: f.path,
                  bytes: f.bytes, tier: 3, command: [], fallbackTrash: false, findingID: nil, explain: "",
                  rebuild: note, requiresNotRunning: [], appRoot: root, keep: keep)
    }

    /// Groups where every copy is ticked: removing them all would lose the file.
    var allCopiesTicked: Bool {
        (duplicates ?? []).contains { g in g.allSatisfy { selected.contains("file:" + $0.path) } }
    }

    var selectedItems: [CleanItem] {
        var out: [String: CleanItem] = [:]
        for f in large ?? [] where selected.contains("file:" + f.path) { out["file:" + f.path] = item(f, rule: "files.large") }
        for o in old ?? [] where selected.contains("file:" + o.file.path) { out["file:" + o.file.path] = item(o.file, rule: "files.old") }
        for g in duplicates ?? [] {
            // The copy that stays: the first one left unticked.
            guard let k = g.first(where: { !selected.contains("file:" + $0.path) }) else { continue }
            for f in g where selected.contains("file:" + f.path) {
                out["file:" + f.path] = item(f, rule: "files.duplicate", note: "Same content as \(tilde(k.path, home: home)), which stays.", keep: (k.path, k.ino))
            }
        }
        return out.values.sorted { $0.bytes > $1.bytes }
    }
    var selectedBytes: UInt64 { selectedItems.reduce(0) { $0 + $1.bytes } }

    func review() {
        guard !allCopiesTicked else { return }
        cleanup.review(selectedItems) { [weak self] done in
            guard let self else { return }
            selected.subtract(done)
            let gone = { (p: String) in done.contains("file:" + p) }
            large?.removeAll { gone($0.path) }
            old?.removeAll { gone($0.file.path) }
            duplicates = duplicates?.map { $0.filter { !gone($0.path) } }.filter { $0.count > 1 }
        }
    }
}
