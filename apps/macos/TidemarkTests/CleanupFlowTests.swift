import Foundation
import Testing
@testable import Tidemark

/// The clean-up flow end to end, in a throwaway home folder: review, the guards right before
/// each item, the Trash, the undo log and Put Back. Items trashed here land in the real Trash
/// (macOS has no other), so every test removes exactly the items it trashed.
@MainActor
struct CleanupFlowTests {
    let home: String
    let model: CleanupModel

    init() throws {
        home = NSTemporaryDirectory() + "tidemark-tests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home + "/Documents", withIntermediateDirectories: true)
        model = CleanupModel(scanner: Scanner(), home: home)
    }

    /// A file in the test home, named uniquely so nothing else in the Trash is ever touched.
    func file(_ name: String, _ text: String = "x") throws -> String {
        let path = home + "/Documents/\(name)-\(UUID().uuidString).txt"
        try text.write(toFile: path, atomically: false, encoding: .utf8)
        return path
    }

    func item(_ path: String, keep: (String, UInt64)? = nil) -> CleanItem {
        CleanItem(id: "file:" + path, ruleID: "files.test", title: (path as NSString).lastPathComponent, path: path,
                  bytes: 1, tier: 3, command: [], fallbackTrash: false, findingID: nil, explain: "", rebuild: "",
                  requiresNotRunning: [], appRoot: home, keep: keep)
    }

    func ino(_ path: String) -> UInt64 {
        var st = stat()
        return lstat(path, &st) == 0 ? UInt64(st.st_ino) : 0
    }

    /// Reviews and cleans `items`, waits for the summary, and returns the IDs reported as cleaned.
    func clean(_ items: [CleanItem]) async throws -> Set<String> {
        var cleaned: Set<String> = []
        model.review(items) { cleaned = $0 }
        #expect(model.problems.isEmpty)
        model.clean()
        let deadline = Date().addingTimeInterval(20)
        while model.running || model.outcomes == nil {
            if Date() > deadline { Issue.record("The clean-up did not finish."); break }
            try await Task.sleep(for: .milliseconds(20))
        }
        return cleaned
    }

    /// Removes what the test put in the Trash, and the test home.
    func tidy() {
        for o in model.outcomes ?? [] {
            if let t = o.trashURL, t.lastPathComponent.contains("-") { try? FileManager.default.removeItem(at: t) }
        }
        try? FileManager.default.removeItem(atPath: home)
    }

    @Test func cleansLogsEachItemAndPutsBack() async throws {
        defer { tidy() }
        let (a, b) = (try file("a"), try file("b"))
        let cleaned = try await clean([item(a), item(b)])

        #expect(cleaned == ["file:" + a, "file:" + b])
        let outcomes = try #require(model.outcomes)
        #expect(outcomes.allSatisfy { $0.error == nil && $0.trashURL != nil })
        #expect(!FileManager.default.fileExists(atPath: a) && !FileManager.default.fileExists(atPath: b))

        // One entry per item, in the order they moved, each one restorable.
        model.loadHistory()
        #expect(model.history.map(\.path) == [b, a])  // newest first
        #expect(model.history.allSatisfy { $0.restorable && !$0.trashPath.isEmpty })

        let entryA = try #require(model.history.first { $0.path == a })
        #expect(await model.putBack(entryA) == nil)
        #expect(try String(contentsOfFile: a, encoding: .utf8) == "x")
        #expect(model.history.first { $0.index == entryA.index }?.restorable == false)
    }

    @Test func keepsADuplicateWhenTheKeptCopyWasReplaced() async throws {
        defer { tidy() }
        let (kept, extra) = (try file("kept"), try file("extra"))
        // The kept copy's file number no longer matches: it was replaced since the search.
        let cleaned = try await clean([item(extra, keep: (kept, ino(kept) + 1))])

        #expect(cleaned.isEmpty)
        #expect(model.outcomes?.first?.error?.contains("stays") == true)
        #expect(FileManager.default.fileExists(atPath: extra))
        model.loadHistory()
        #expect(model.history.count == 1 && model.history[0].restorable == false && !model.history[0].error.isEmpty)
    }

    @Test func stopsWhenTheHistoryCannotBeSaved() async throws {
        defer { tidy() }
        // A file where the history folder must go: the log can't be written.
        try FileManager.default.createDirectory(atPath: home + "/Library/Application Support", withIntermediateDirectories: true)
        try "".write(toFile: home + "/Library/Application Support/Tidemark", atomically: false, encoding: .utf8)
        let (a, b) = (try file("a"), try file("b"))
        _ = try await clean([item(a), item(b)])

        // Without a log there is no undo, so nothing after the first item moves.
        let outcomes = try #require(model.outcomes)
        #expect(outcomes.count == 2)
        #expect(outcomes[1].error?.hasPrefix("Not started") == true)
        #expect(FileManager.default.fileExists(atPath: b))
    }
}
