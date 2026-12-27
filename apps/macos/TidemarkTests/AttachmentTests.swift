import Foundation
import Testing
@testable import Tidemark

/// Mail and Messages attachments, with made-up files in a throwaway home folder.
@MainActor
struct AttachmentTests {
    let home = NSTemporaryDirectory() + "tidemark-tests-" + UUID().uuidString
    let fm = FileManager.default

    func make(_ source: AttachmentsModel.Source, _ name: String, kb: Int) throws -> String {
        let path = home + source.folder + "/" + UUID().uuidString + "/" + name
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(repeating: 1, count: kb << 10).write(to: URL(fileURLWithPath: path))
        return path
    }

    @Test func listsTheLargestAndCountsAll() throws {
        defer { try? fm.removeItem(atPath: home) }
        let root = home + AttachmentsModel.Source.messages.folder
        guard case .found(let none, 0, 0) = AttachmentsModel.list(root), none.isEmpty else { Issue.record("no folder: no attachments"); return }
        for (name, kb) in [("small.jpg", 8), ("big.mov", 64), ("mid.png", 32), ("doc.rtfd/TXT.rtf", 16), ("empty.txt", 0)] {
            _ = try make(.messages, name, kb: kb)
        }
        try fm.createSymbolicLink(atPath: root + "/link.mov", withDestinationPath: "/bin/ls")
        guard case .found(let files, let count, let bytes) = AttachmentsModel.list(root, limit: 3) else { Issue.record("not listed"); return }
        // The package is one item; the empty file and the link are left out.
        #expect(files.map { ($0.path as NSString).lastPathComponent } == ["big.mov", "mid.png", "doc.rtfd"])
        #expect(count == 4 && bytes >= 120 << 10)
    }

    @Test func lockedAndLinkedFoldersAreNotEmpty() throws {
        defer { try? fm.removeItem(atPath: home) }
        let root = home + AttachmentsModel.Source.messages.folder
        _ = try make(.messages, "a.jpg", kb: 8)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: root)
        let locked = AttachmentsModel.list(root)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root)
        guard case .locked = locked else { Issue.record("should be locked"); return }
        try fm.moveItem(atPath: root, toPath: home + "/elsewhere")
        try fm.createSymbolicLink(atPath: root, withDestinationPath: home + "/elsewhere")
        guard case .failed = AttachmentsModel.list(root) else { Issue.record("should not follow the link"); return }
    }

    @Test func onlyMailDownloadsReachTheReview() async throws {
        defer { try? fm.removeItem(atPath: home) }
        let (mail, chat) = (try make(.mail, "report.pdf", kb: 8), try make(.messages, "photo.jpg", kb: 8))
        let cleanup = CleanupModel(scanner: Scanner(), home: home)
        let model = AttachmentsModel(cleanup: cleanup)
        model.load()
        let deadline = Date().addingTimeInterval(20)
        while model.listings.count < 2, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        model.selected = [mail, chat]
        model.review()
        #expect(cleanup.reviewItems.map(\.path) == [mail])
        #expect(cleanup.reviewItems.first?.requiresNotRunning == ["com.apple.mail"])
        #expect(cleanup.problems.isEmpty)
    }
}
