import Testing
@testable import Tidemark

/// The low-space reminder's timing, and what the menu bar popover lists.
@MainActor
struct MenuBarTests {
    @Test func remindsOncePerDrop() {
        var reminded = false
        func at(_ free: UInt64) -> Bool {
            let r = FreeSpace.reminder(free: free, limit: 20, reminded: reminded)
            reminded = r.reminded
            return r.notify
        }
        #expect(!at(20)) // at the limit is not below it
        #expect(at(19))
        #expect(!at(18) && !at(21) && !at(19)) // hovering around the limit
        #expect(!at(22)) // recovered
        #expect(at(19))
    }

    @Test func readsTheDisk() throws {
        let c = try #require(FreeSpace.capacity())
        #expect(c.free > 0 && c.free < c.total)
    }

    @Test func popoverKeepsRowsWithNews() {
        let m = MemoryModel()
        m.rows = (0..<8).map { MemoryModel.Row(id: "\($0)", kind: .other, name: "", path: "", bytes: 1, count: 1) }
        m.errors["6"] = "It could not be stopped."
        m.stopping = ["7"]
        #expect(m.top(5).map(\.id) == ["0", "1", "2", "3", "4", "6", "7"])
    }
}
