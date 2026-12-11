// Spike 4: Sparkle 2 update of an ad-hoc signed app. On launch: record appVersion + FDA status, then check for updates.
import AppKit
import Sparkle

let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
let resultFile = "/private/tmp/claude-501/s/815633760569/scratchpad/sparkle-result.txt"

@MainActor func record() {
    let mail = NSHomeDirectory() + "/Library/Mail"
    let fda = (try? FileManager.default.contentsOfDirectory(atPath: mail)) != nil ? "FDA=granted" : "FDA=blocked"
    let q = Bundle.main.bundleURL.withUnsafeFileSystemRepresentation { p -> String in
        var buf = [CChar](repeating: 0, count: 256)
        let n = getxattr(p, "com.apple.quarantine", &buf, 255, 0, 0)
        return n > 0 ? String(decoding: buf.prefix(n).map { UInt8(bitPattern: $0) }, as: UTF8.self) : "none"
    }
    let line = "\(Date()) version=\(appVersion) \(fda) quarantine=\(q) path=\(Bundle.main.bundlePath)\n"
    if let h = FileHandle(forWritingAtPath: resultFile) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
    else { try? line.write(toFile: resultFile, atomically: true, encoding: .utf8) }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    var window: NSWindow!
    func applicationDidFinishLaunching(_ n: Notification) {
        record()
        window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 420, height: 120), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Tidemark Sparkle spike — appVersion \(appVersion)"
        let label = NSTextField(labelWithString: "Version \(appVersion). Checking for updates…")
        label.frame = NSRect(x: 20, y: 50, width: 380, height: 24)
        window.contentView?.addSubview(label)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.updater.checkForUpdates(nil) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let d = Delegate()
    app.delegate = d
    app.setActivationPolicy(.regular)
    app.run()
}
