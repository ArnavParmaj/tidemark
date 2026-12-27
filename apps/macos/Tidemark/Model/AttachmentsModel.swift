import Foundation
import Observation

/// Files kept by Mail and Messages. Mail's downloads are copies it made when an attachment was
/// opened, and can be removed through the Clean Up review. Messages' attachments belong to the
/// conversations and may exist nowhere else, so they can only be looked at.
@MainActor @Observable
final class AttachmentsModel {
    enum Source: CaseIterable {
        case mail, messages
        var folder: String {
            switch self {
            case .mail: "/Library/Containers/com.apple.mail/Data/Library/Mail Downloads"
            case .messages: "/Library/Messages/Attachments"
            }
        }
    }

    enum Listing: Sendable {
        /// The largest files, and the count and size of all of them.
        case found([YourFile], count: Int, bytes: UInt64)
        case locked
        case failed(String)
    }

    private let cleanup: CleanupModel
    var listings: [Source: Listing] = [:]
    var selected: Set<String> = []
    private var loading = false
    /// Asked to load while loading: look once more, or a file put back meanwhile stays missing.
    private var again = false

    init(cleanup: CleanupModel) { self.cleanup = cleanup }

    var home: String { cleanup.home }

    func load() {
        // Reading another app's folder without Full Disk Access makes macOS ask; explain first.
        guard cleanup.testHome || FullDiskAccess.granted else {
            for s in Source.allCases { listings[s] = .locked }
            selected = []
            return
        }
        guard !loading else { again = true; return }
        loading = true
        let home = home
        Task {
            for s in Source.allCases {
                listings[s] = await Task.detached { Self.list(home + s.folder) }.value
            }
            selected.formIntersection(mailFiles.map(\.path))
            loading = false
            if again { again = false; load() }
        }
    }

    private var mailFiles: [YourFile] {
        if case .found(let files, _, _) = listings[.mail] { files } else { [] }
    }
    private var selectedFiles: [YourFile] { mailFiles.filter { selected.contains($0.path) } }
    var selectedBytes: UInt64 { selectedFiles.reduce(0) { $0 + $1.bytes } }

    func review() {
        let items = selectedFiles.map { f in
            CleanItem(id: "file:" + f.path, ruleID: "mail.download", title: (f.path as NSString).lastPathComponent, path: f.path,
                      bytes: f.bytes, tier: 3, command: [], fallbackTrash: false, findingID: nil, explain: "",
                      rebuild: "A copy: the message still has the original unless you deleted it. If you edited this copy, your changes are only here.",
                      requiresNotRunning: ["com.apple.mail"], appRoot: home + Source.mail.folder)
        }
        cleanup.review(items) { [weak self] _ in self?.load() }
    }

    /// Every file below `root`, largest first. A package (a Pages document) counts as one file.
    /// shortcut: only the 200 largest are listed; add paging if people need the small ones.
    nonisolated static func list(_ root: String, limit: Int = 200) -> Listing {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: root, isDirectory: true)
        do {
            if try fm.attributesOfItem(atPath: root)[.type] as? FileAttributeType == .typeSymbolicLink {
                return .failed("\(root) is a link to somewhere else, and Tidemark never follows links.")
            }
            _ = try fm.contentsOfDirectory(atPath: root)
        } catch CocoaError.fileReadNoSuchFile {
            return .found([], count: 0, bytes: 0)
        } catch CocoaError.fileReadNoPermission {
            return .locked
        } catch {
            return .failed(error.localizedDescription)
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isPackageKey, .totalFileAllocatedSizeKey, .contentModificationDateKey]
        var files: [YourFile] = []
        guard let all = fm.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            return .failed("This folder can't be read.")
        }
        for case let f as URL in all {
            // Below `root` as given: the enumerator may spell it differently (/private/var for /var).
            let path = root + "/" + f.pathComponents.suffix(all.level).joined(separator: "/")
            guard let v = try? f.resourceValues(forKeys: keys) else { continue }
            let package = v.isPackage == true
            guard package || v.isRegularFile == true else { continue }
            // Zero: the content is in iCloud, not on this Mac.
            let bytes = package ? allocSize(path: path) : UInt64(v.totalFileAllocatedSize ?? 0)
            guard bytes > 0 else { continue }
            files.append(YourFile(path: path, bytes: bytes, mtime: Int64(v.contentModificationDate?.timeIntervalSince1970 ?? 0), accessed: 0, ino: 0))
        }
        files.sort { ($0.bytes, $1.path) > ($1.bytes, $0.path) }
        return .found(Array(files.prefix(limit)), count: files.count, bytes: files.reduce(0) { $0 + $1.bytes })
    }
}
