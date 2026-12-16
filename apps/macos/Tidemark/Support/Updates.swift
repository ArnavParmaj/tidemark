import AppKit
import Sparkle

/// Sparkle: checks our GitHub Releases for a newer version, verifies it with our public key and
/// installs it. Only builds that carry a public key (release builds) ever check.
@MainActor
enum Updates {
    static let controller: SPUStandardUpdaterController? = {
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        guard !key.isEmpty else { return nil }
        return SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }()

    static func check() { controller?.checkForUpdates(nil) }

    /// macOS runs an app opened straight from a download or a disk image from a hidden read-only
    /// copy (App Translocation). Updates can't replace that copy, so ask to move it first.
    static func warnIfTranslocated() {
        guard Bundle.main.bundlePath.contains("/AppTranslocation/") else { return }
        let alert = NSAlert()
        alert.messageText = "Move Tidemark to Applications"
        alert.informativeText = "macOS is running Tidemark from a temporary, read-only copy, so it can't update itself. Quit, drag Tidemark into the Applications folder in Finder, then open it from there."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Continue Anyway")
        if alert.runModal() == .alertFirstButtonReturn { NSApp.terminate(nil) }
    }
}
