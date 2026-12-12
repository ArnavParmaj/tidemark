import AppKit
import Quartz

/// Sound and trackpad haptics at key moments only, each with its own setting.
@MainActor
enum Feedback {
    static let key = "feedbackEnabled"
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// 0 off, 1 light, 2 medium, 3 strong. macOS has no intensity control, only three patterns
    /// that feel progressively firmer. Defaults to light, or off if sounds and haptics were off.
    static let hapticKey = "hapticStrength"
    static var hapticStrength: Int { UserDefaults.standard.object(forKey: hapticKey) as? Int ?? (enabled ? 1 : 0) }
    private static var lastTick = Date.distantPast

    static func scanFinished() {
        guard enabled else { return }
        NSSound(named: "Glass")?.play()
    }

    static func zoomSnap() { tick() }

    /// Moving onto another main segment. Only felt while a finger is on the trackpad.
    static func segmentHover() {
        // Sweeping fast across many slices would buzz; one tick per 40 ms at most.
        guard Date().timeIntervalSince(lastTick) > 0.04 else { return }
        tick()
    }

    static func tick(strength: Int = hapticStrength) {
        let pattern: NSHapticFeedbackManager.FeedbackPattern
        switch strength {
        case 1: pattern = .alignment
        case 2: pattern = .generic
        case 3: pattern = .levelChange
        default: return
        }
        lastTick = Date()
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

/// Full Disk Access cannot be queried directly; reading a file only it unlocks is the standard probe.
enum FullDiskAccess {
    static var granted: Bool {
        let probes = [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            NSHomeDirectory() + "/Library/Safari",
        ]
        return probes.contains { path in
            let fd = open(path, O_RDONLY)
            if fd >= 0 { close(fd); return true }
            return false
        }
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Minimal Quick Look panel driver.
@MainActor
final class QuickLook: NSObject, QLPreviewPanelDataSource {
    static let shared = QuickLook()
    private var url: URL?

    func show(_ url: URL) {
        self.url = url
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 1 }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { url as NSURL? }
    }
}
