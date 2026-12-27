import AppKit
import Foundation
import Observation

/// What the chart should do when the shapes change.
enum ChartTransition: Equatable {
    case none
    /// Zoomed into `child`, which was a segment of the previous layout.
    case zoomIn(child: UInt32)
    /// Zoomed out; `from` is the previous root, now a segment of the new layout.
    case zoomOut(from: UInt32)
    /// New data for the same root (live scan): segments move to their new sizes.
    case live
}

struct ScanStats: Equatable {
    var files: UInt64 = 0
    var dirs: UInt64 = 0
    var bytes: UInt64 = 0
    var path = ""
    var started = Date()
    var elapsed: TimeInterval = 0
}

@MainActor @Observable
final class AppModel {
    enum Phase: Equatable { case idle, scanning, done, failed(String) }
    enum Target: Hashable {
        case disk
        case folder(URL)
        var path: String {
            switch self {
            case .disk: "/System/Volumes/Data"
            case .folder(let url): url.path
            }
        }
    }

    private var scanner: Scanner
    /// Finished scans of other locations, so switching back shows them without scanning again.
    /// shortcut: kept in memory until quit (about 80 MB per million files); drop the oldest if
    /// people scan many large drives in one session.
    private var kept: [Target: Kept] = [:]
    private struct Kept { let scanner: Scanner; let stats: ScanStats; let lastScan: Date?; let categoryTotals: [UInt64] }
    let cleanup: CleanupModel
    let apps: AppsModel
    let files: FilesModel
    let backups: BackupsModel
    let attachments: AttachmentsModel
    let memory = MemoryModel()
    private var poll: Timer?

    var phase: Phase = .idle
    var target: Target = .disk
    var stats = ScanStats()
    var lastScan: Date?
    var capacityTotal: UInt64 = 0
    var capacityFree: UInt64 = 0

    /// Root … current zoom root.
    var focusChain: [NodeInfo] = []
    var shapes: [Segment] = []
    var transition: ChartTransition = .none
    /// Bumped whenever `shapes` changes, so the chart can react once per change.
    var layoutVersion = 0
    var children: [NodeInfo] = []
    var categoryTotals: [UInt64] = []
    var chartAspect: Double = 1.4
    var chartTreemap = false
    var ledgerTab: LedgerTab = .folders
    var section: Section = .map
    enum Section: Hashable { case map, cleanup, files, apps, memory, history }
    enum LedgerTab: Hashable { case folders, categories }

    var focus: NodeInfo? { focusChain.last }
    var atRoot: Bool { focusChain.count <= 1 }
    var isWholeDisk: Bool { target == .disk }
    var capacityUsed: UInt64 { capacityTotal > capacityFree ? capacityTotal - capacityFree : 0 }
    var scannedTotal: UInt64 { focusChain.first?.bytes ?? 0 }
    /// Used space the scan could not attribute to folders (macOS, snapshots, unreadable folders).
    var hiddenBytes: UInt64 {
        guard isWholeDisk else { return 0 }
        let scanned = phase == .scanning ? stats.bytes : scannedTotal
        return capacityUsed > scanned ? capacityUsed - scanned : 0
    }

    init() {
        let first = Scanner()
        scanner = first
        cleanup = CleanupModel(scanner: first)
        apps = AppsModel(cleanup: cleanup)
        files = FilesModel(cleanup: cleanup)
        backups = BackupsModel(cleanup: cleanup)
        attachments = AttachmentsModel(cleanup: cleanup)
        refreshCapacity()
        if cleanup.testHome { startScan(.folder(URL(fileURLWithPath: cleanup.home))) }
    }

    func refreshCapacity() {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        if let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys) {
            capacityTotal = UInt64(v.volumeTotalCapacity ?? 0)
            // Like Finder: space macOS can purge on its own counts as free.
            capacityFree = UInt64(max(0, v.volumeAvailableCapacityForImportantUsage ?? 0))
        }
    }

    // MARK: Scanning

    /// Folders and drives scanned this session, for the sidebar.
    var scannedFolders: [URL] {
        let all = kept.keys.map { $0 } + [target]
        return Set(all.compactMap { if case .folder(let u) = $0 { u } else { nil } }).sorted { $0.path < $1.path }
    }

    /// Shows a location. Scans it only the first time; "Scan Again" scans it again.
    func open(_ target: Target) {
        section = .map
        if target == self.target, phase == .done || phase == .scanning {
            if focusChain.count > 1 { zoomOut(to: 0) }
            return
        }
        if phase != .scanning, let k = kept.removeValue(forKey: target) {
            stash()
            self.target = target
            scanner = k.scanner
            cleanup.scanner = k.scanner
            stats = k.stats
            lastScan = k.lastScan
            categoryTotals = k.categoryTotals
            phase = .done
            refreshCapacity()
            if let root = node(0) { focusChain = [root] }
            reload(.none)
            cleanup.refresh()
            return
        }
        startScan(target)
    }

    /// Keeps the finished scan on screen for later, before another location replaces it.
    private func stash() {
        guard phase == .done else { return }
        kept[target] = Kept(scanner: scanner, stats: stats, lastScan: lastScan, categoryTotals: categoryTotals)
    }

    func startScan(_ target: Target) {
        section = .map
        guard phase != .scanning else { return }
        if target != self.target { stash() }
        kept[target] = nil
        scanner = Scanner()
        cleanup.scanner = scanner
        self.target = target
        refreshCapacity()
        phase = .scanning
        stats = ScanStats()
        focusChain = []
        children = []
        categoryTotals = []
        let listener = Listener { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        scanner.start(path: target.path, listener: listener)
        poll = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reloadLive() }
        }
    }

    func cancelScan() { scanner.cancel() }

    private func handle(_ event: Listener.Event) {
        switch event {
        case .progress(let p):
            stats.files = p.files
            stats.dirs = p.dirs
            stats.bytes = p.bytes
            stats.path = p.currentPath
            stats.elapsed = Date().timeIntervalSince(stats.started)
        case .finished(let s):
            poll?.invalidate()
            stats.elapsed = Double(s.elapsedMs) / 1000
            stats.files = s.files
            stats.dirs = s.dirs
            phase = .done
            lastScan = Date()
            if let root = node(0) { focusChain = [root] }
            categoryTotals = scanner.categoryTotals()
            reload(.live)
            cleanup.refresh()
            Feedback.finished()
        case .failed(let message):
            poll?.invalidate()
            phase = .failed(message)
        }
    }

    private var liveBusy = false

    /// Live ring during a scan. The engine call walks the whole growing tree, so it runs off the
    /// main thread, and a tick is skipped while the previous one is still running.
    private func reloadLive() {
        guard phase == .scanning, !liveBusy else { return }
        liveBusy = true
        let scanner = scanner, aspect = chartAspect, free = isWholeDisk ? capacityFree : 0, hidden = hiddenBytes
        Task.detached {
            let root = scanner.node(id: 0)
            let data = scanner.layout(root: 0, rings: 4, minFraction: 0.002, aspect: aspect, free: free, hidden: hidden)
            await MainActor.run { [weak self] in
                guard let self else { return }
                liveBusy = false
                guard phase == .scanning, let root = named(root) else { return }
                focusChain = [root]
                shapes = Segment.decode(data)
                transition = .live
                layoutVersion += 1
            }
        }
    }

    // MARK: Navigation

    func zoom(into id: UInt32) {
        guard phase != .scanning, let n = node(id), n.isDir, n.childCount > 0,
              let current = focus, n.id != current.id else { return }
        // A deeper ring can be clicked directly: add every folder between the current root and it.
        var path = [n]
        var cur = n
        while cur.parent != current.id, cur.id != 0, let p = node(cur.parent) {
            path.insert(p, at: 0)
            cur = p
        }
        guard cur.parent == current.id else { return }
        focusChain.append(contentsOf: path)
        reload(.zoomIn(child: id))
        Feedback.zoomSnap()
    }

    /// Zooms out to `focusChain[index]`.
    func zoomOut(to index: Int) {
        guard phase != .scanning, index >= 0, index < focusChain.count - 1 else { return }
        let from = focusChain[index + 1].id
        focusChain.removeSubrange((index + 1)...)
        reload(.zoomOut(from: from))
        Feedback.zoomSnap()
    }

    func zoomOut() { zoomOut(to: focusChain.count - 2) }

    func reload(_ transition: ChartTransition) {
        guard let focus else { shapes = []; return }
        let root = focusChain.count == 1
        let data = scanner.layout(
            root: focus.id, rings: 4, minFraction: 0.002, aspect: chartAspect,
            free: root && isWholeDisk ? capacityFree : 0,
            hidden: root ? hiddenBytes : 0)
        shapes = Segment.decode(data)
        self.transition = transition
        layoutVersion += 1
        if phase != .scanning { children = scanner.children(id: focus.id, limit: 300) }
    }

    func node(_ id: UInt32) -> NodeInfo? { named(scanner.node(id: id)) }

    /// The scan root shows as "Macintosh HD" (or the folder's name), never as "/".
    private func named(_ n: NodeInfo?) -> NodeInfo? {
        guard var n, n.id == 0 else { return n }
        n.name = isWholeDisk ? "Macintosh HD" : (n.name as NSString).lastPathComponent
        return n
    }

    /// Which category the ledger's Categories tab is pointing at; the ring highlights it.
    var highlightedCategory: DiskCategory?
    func path(_ id: UInt32) -> String { scanner.path(id: id) }

    // MARK: Actions (nothing is deleted in M2)

    func reveal(_ id: UInt32) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path(id))])
    }

    func copyPath(_ id: UInt32) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path(id), forType: .string)
    }

    func quickLook(_ id: UInt32) { QuickLook.shared.show(URL(fileURLWithPath: path(id))) }

    func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Scan"
        panel.message = "Choose a folder or a drive to scan."
        if panel.runModal() == .OK, let url = panel.url { open(.folder(url)) }
    }
}

/// Bridges engine callbacks (background threads) to the main actor.
final class Listener: ScanListener {
    enum Event: Sendable {
        case progress(Progress)
        case finished(ScanSummary)
        case failed(String)
    }

    private let send: @Sendable (Event) -> Void
    init(_ send: @escaping @Sendable (Event) -> Void) { self.send = send }

    func onProgress(progress: Progress) { send(.progress(progress)) }
    func onFinished(summary: ScanSummary) { send(.finished(summary)) }
    func onFailed(message: String) { send(.failed(message)) }
}

extension Progress: @unchecked Sendable {}
extension ScanSummary: @unchecked Sendable {}
extension NodeInfo: @unchecked Sendable {}
