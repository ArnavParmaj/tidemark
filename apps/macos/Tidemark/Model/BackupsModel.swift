import Darwin
import Foundation
import Observation

/// iPhone and iPad backups made by Finder. Each folder in `MobileSync/Backup` is one backup, and
/// only the small property lists at its top are read. Removal goes through the Clean Up review,
/// one backup at a time, with an extra confirmation.
@MainActor @Observable
final class BackupsModel {
    struct Backup: Identifiable, Sendable {
        var id: String { path }
        let path: String
        let name: String
        /// "iPhone · iOS 18.2", as far as the backup says.
        let device: String
        let date: Date?
        let encrypted: Bool
        let finished: Bool
        var bytes: UInt64?
    }

    enum Listing: Sendable {
        case found([Backup])
        /// Full Disk Access is off: not the same as having no backups.
        case locked
        case failed(String)
    }

    private let cleanup: CleanupModel
    var listing: Listing?
    private var loading = false
    /// Asked to load while loading: look once more, or a backup put back meanwhile stays missing.
    private var again = false

    init(cleanup: CleanupModel) { self.cleanup = cleanup }

    private nonisolated static func folder(_ home: String) -> String { home + "/Library/Application Support/MobileSync/Backup" }

    /// Lists the backups, then sizes them one by one (a backup can hold 100,000s of files).
    func load() {
        guard !loading else { again = true; return }
        loading = true
        let home = cleanup.home
        Task {
            defer {
                loading = false
                if again { again = false; load() }
            }
            let new = await Task.detached { Self.list(home: home) }.value
            guard case .found(var backups) = new else { listing = new; return }
            if case .found(let old) = listing {
                for i in backups.indices { backups[i].bytes = old.first { $0.path == backups[i].path && $0.date == backups[i].date }?.bytes }
            }
            listing = .found(backups)
            for path in backups.filter({ $0.bytes == nil }).map(\.path) {
                let bytes = await Task.detached { allocSize(path: path) }.value
                update { list in if let i = list.firstIndex(where: { $0.path == path }) { list[i].bytes = bytes } }
            }
        }
    }

    private func update(_ change: (inout [Backup]) -> Void) {
        guard case .found(var list) = listing else { return }
        change(&list)
        listing = .found(list)
    }

    func review(_ b: Backup) {
        guard let bytes = b.bytes else { return }
        let item = CleanItem(
            id: "backup:" + b.path, ruleID: "ios.backup", title: b.name, path: b.path, bytes: bytes, tier: 3,
            command: [], fallbackTrash: false, findingID: nil, explain: "",
            rebuild: "This may be the only copy of what was on that device. Backups in iCloud are separate and stay.",
            requiresNotRunning: [], appRoot: Self.folder(cleanup.home), backup: true)
        cleanup.review([item]) { [weak self] done in
            self?.update { $0.removeAll { done.contains("backup:" + $0.path) } }
        }
    }

    // MARK: Reading

    nonisolated static func list(home: String) -> Listing {
        let root = folder(home)
        // People move backups to another drive and leave a link here; Tidemark never follows links.
        for p in [(root as NSString).deletingLastPathComponent, root] where type(p) == .typeSymbolicLink {
            return .failed("Your backups are kept somewhere else: \(p) is a link, and Tidemark never follows links.")
        }
        do {
            let backups = try FileManager.default.contentsOfDirectory(atPath: root)
                .map { root + "/" + $0 }.filter { type($0) == .typeDirectory }.map(read)
            return .found(backups.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) })
        } catch CocoaError.fileReadNoSuchFile {
            return .found([])
        } catch CocoaError.fileReadNoPermission {
            return .locked
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    nonisolated private static func type(_ path: String) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
    }

    nonisolated private static func plist(_ path: String) -> [String: Any] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return [:] }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] ?? [:]
    }

    /// Key names as in libimobiledevice's idevicebackup2, which writes the same files.
    nonisolated private static func read(_ path: String) -> Backup {
        let info = plist(path + "/Info.plist")
        // "iPhone15,2" and "iPad13,4": the letters are the kind of device.
        let kind = (info["Product Type"] as? String).map { String($0.prefix { $0.isLetter }) } ?? ""
        let version = (info["Product Version"] as? String).map { (kind == "iPad" ? "iPadOS " : "iOS ") + $0 } ?? ""
        return Backup(
            path: path, name: info["Device Name"] as? String ?? (path as NSString).lastPathComponent,
            device: [kind, version].filter { !$0.isEmpty }.joined(separator: " · "),
            date: info["Last Backup Date"] as? Date,
            encrypted: plist(path + "/Manifest.plist")["IsEncrypted"] as? Bool ?? false,
            finished: isFinished(path))
    }

    nonisolated private static func isFinished(_ path: String) -> Bool {
        plist(path + "/Status.plist")["SnapshotState"] as? String == "finished"
    }

    // MARK: Guard

    /// Why a backup must not be moved right now; nil if it may. A backup being written changes
    /// files deep inside it, which the general guards can't see.
    nonisolated static func refusal(_ path: String, running: Set<String> = programs()) -> String? {
        if !running.isDisjoint(with: ["AppleMobileBackup", "idevicebackup2"]) {
            return "A device is being backed up or restored. Wait until it is done."
        }
        return isFinished(path) ? nil : "This backup isn't finished. Finish it in Finder, or delete it there under Manage Backups."
    }

    /// Names of all running programs, other users' included.
    nonisolated static func programs() -> Set<String> {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 256)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        return Set(pids.prefix(max(n, 0)).compactMap { pid in
            var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let length = Int(proc_pidpath(pid, &buffer, UInt32(buffer.count)))
            guard length > 0 else { return nil }
            return (String(decoding: buffer.prefix(length), as: UTF8.self) as NSString).lastPathComponent
        })
    }
}
