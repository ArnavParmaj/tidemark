import Foundation
import Testing
@testable import Tidemark

/// Docker and Ollama items in the clean-up flow. Commands never run here: a test home refuses them.
@MainActor
struct ToolTests {
    func item(_ rule: String, _ name: String, tier: UInt8) -> ToolItem {
        ToolItem(ruleId: rule, kind: rule, name: name, bytes: 1, tier: tier, command: ["docker", rule, name], explain: "e", rebuild: "r")
    }

    @Test func groupsByKind() {
        let groups = CleanupModel.toolGroups([item("image", "a", tier: 2), item("volume", "db", tier: 3), item("image", "b", tier: 2)])
        #expect(groups.map(\.id) == ["image", "volume"])
        #expect(groups[0].items.map(\.title) == ["a", "b"])
        #expect(groups[0].items.allSatisfy { !$0.needsTick } && groups[1].items[0].needsTick)
    }

    @Test func aVolumeNeedsTheExtraTick() async throws {
        let home = NSTemporaryDirectory() + "tidemark-tests-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: home) }
        let model = CleanupModel(scanner: Scanner(), home: home)
        let volume = CleanupModel.toolGroups([item("volume", "db", tier: 3)])[0].items

        func clean(understood: Bool) async throws -> String? {
            model.review(volume) { _ in }
            #expect(!model.understood)
            model.understood = understood
            model.clean()
            let deadline = Date().addingTimeInterval(20)
            while model.running, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
            return model.outcomes?.first?.error
        }
        #expect(try await clean(understood: false)?.contains("understand") == true)
        #expect(try await clean(understood: true)?.contains("test mode") == true)
    }
}
