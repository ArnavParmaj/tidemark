import Foundation
import Testing
@testable import Tidemark

/// Device backups, with made-up ones in a throwaway home folder.
@MainActor
struct BackupTests {
    let home = NSTemporaryDirectory() + "tidemark-tests-" + UUID().uuidString
    var root: String { home + "/Library/Application Support/MobileSync/Backup" }
    let fm = FileManager.default

    func make(_ name: String, state: String = "finished") throws -> String {
        let path = root + "/\(name)-\(UUID().uuidString)"
        try fm.createDirectory(atPath: path + "/00", withIntermediateDirectories: true)
        try "x".write(toFile: path + "/00/data", atomically: false, encoding: .utf8)
        let lists: [String: [String: Any]] = [
            "Info": ["Device Name": name, "Product Type": "iPad13,4", "Product Version": "18.2", "Last Backup Date": Date(timeIntervalSince1970: 1_700_000_000)],
            "Manifest": ["IsEncrypted": true],
            "Status": ["SnapshotState": state],
        ]
        for (file, d) in lists {
            try PropertyListSerialization.data(fromPropertyList: d, format: .binary, options: 0).write(to: URL(fileURLWithPath: path + "/\(file).plist"))
        }
        return path
    }

    func found() -> [BackupsModel.Backup]? {
        if case .found(let list) = BackupsModel.list(home: home) { list } else { nil }
    }

    @Test func readsBackups() throws {
        defer { try? fm.removeItem(atPath: home) }
        #expect(found()?.isEmpty == true)  // no folder at all: no backups
        _ = try make("Test iPad")
        try fm.createDirectory(atPath: root + "/bare", withIntermediateDirectories: true)
        let list = try #require(found())
        #expect(list.map(\.name) == ["Test iPad", "bare"])
        #expect(list[0].device == "iPad · iPadOS 18.2" && list[0].encrypted && list[0].finished)
        #expect(!list[1].finished && list[1].date == nil)
    }

    @Test func lockedIsNotEmptyAndLinksAreNotFollowed() throws {
        defer { try? fm.removeItem(atPath: home) }
        _ = try make("Test iPad")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: root)
        var locked = false
        if case .locked = BackupsModel.list(home: home) { locked = true }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root)
        #expect(locked)

        try fm.moveItem(atPath: root, toPath: home + "/elsewhere")
        try fm.createSymbolicLink(atPath: root, withDestinationPath: home + "/elsewhere")
        #expect(found() == nil)
    }

    @Test func refusesUnfinishedAndRunningBackups() throws {
        defer { try? fm.removeItem(atPath: home) }
        let (done, partial) = (try make("done"), try make("partial", state: "uploading"))
        #expect(BackupsModel.refusal(done, running: []) == nil)
        #expect(BackupsModel.refusal(done, running: ["AppleMobileBackup"]) != nil)
        #expect(BackupsModel.refusal(partial, running: []) != nil)
        // Root's processes are seen too: a backup may not run as the user.
        #expect(BackupsModel.programs().contains("launchd"))
    }

    @Test func needsTheExtraTickThenGoesToTheTrashAndBack() async throws {
        let cleanup = CleanupModel(scanner: Scanner(), home: home)
        defer {
            for o in cleanup.outcomes ?? [] { if let t = o.trashURL { try? fm.removeItem(at: t) } }
            try? fm.removeItem(atPath: home)
        }
        let path = try make("Test iPad")
        let model = BackupsModel(cleanup: cleanup)
        var backup = try #require(found()?.first)
        backup.bytes = 1

        func clean() async throws {
            cleanup.clean()
            let deadline = Date().addingTimeInterval(20)
            while cleanup.running, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        }

        model.review(backup)
        #expect(cleanup.problems.isEmpty)
        try await clean()
        #expect(cleanup.outcomes?.first?.error != nil && fm.fileExists(atPath: path))

        cleanup.understood = true
        model.review(backup)
        #expect(!cleanup.understood)  // asked again every time
        cleanup.understood = true
        try await clean()
        #expect(cleanup.outcomes?.first?.error == nil && !fm.fileExists(atPath: path))

        cleanup.loadHistory()
        let entry = try #require(cleanup.history.first)
        #expect(await cleanup.putBack(entry) == nil)
        #expect(fm.fileExists(atPath: path + "/00/data"))
    }
}
