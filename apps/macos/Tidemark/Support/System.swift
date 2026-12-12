import AppKit
import Quartz

/// Sound and trackpad haptics at key moments only, each with its own setting.
@MainActor
enum Feedback {
    static let key = "feedbackEnabled"
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// 0 off, 1 light, 2 medium, 3 strong. Defaults to light, or off if sounds and haptics were off.
    static let hapticKey = "hapticStrength"
    static var hapticStrength: Int { UserDefaults.standard.object(forKey: hapticKey) as? Int ?? (enabled ? 1 : 0) }
    private static var lastTick = Date.distantPast

    /// A scan or a clean-up finished.
    static func finished() {
        guard enabled else { return }
        NSSound(named: "Glass")?.play()
    }

    static func zoomSnap() { tick() }

    /// Moving onto another segment. Only felt while a finger is on the trackpad.
    static func segmentHover() {
        // Sweeping fast across many thin slices would buzz; one tick per 60 ms at most.
        guard Date().timeIntervalSince(lastTick) > 0.06 else { return }
        tick()
    }

    /// Light is macOS's firmest public pattern; Medium and Strong drive the trackpad motor directly
    /// (pulses 5 and 6, picked by feel on a MacBook trackpad), falling back to the public pattern.
    static func tick(strength: Int = hapticStrength) {
        guard (1...3).contains(strength) else { return }
        lastTick = Date()
        if strength >= 2, let motor = TrackpadMotor.shared, motor.pulse(strength == 3 ? 6 : 5) { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }
}

/// The built-in trackpad's actuator through the private MultitouchSupport framework: the public
/// haptics API only offers gentle patterns. Loaded with dlopen, so a macOS without it just falls back.
/// shortcut: private API, may change in a future macOS; re-check pulse IDs 5 and 6 on each major release.
final class TrackpadMotor: @unchecked Sendable {
    static let shared = TrackpadMotor()
    private typealias Actuate = @convention(c) (UnsafeMutableRawPointer, Int32, UInt32, Float, Float) -> Int32
    private let actuator: UnsafeMutableRawPointer
    private let actuate: Actuate

    private init?() {
        typealias CreateDefault = @convention(c) () -> UnsafeMutableRawPointer?
        typealias GetID = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt64>) -> Int32
        typealias FromID = @convention(c) (UInt64) -> UnsafeMutableRawPointer?
        typealias Open = @convention(c) (UnsafeMutableRawPointer) -> Int32
        guard let lib = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY),
              let a = dlsym(lib, "MTDeviceCreateDefault"), let b = dlsym(lib, "MTDeviceGetDeviceID"),
              let c = dlsym(lib, "MTActuatorCreateFromDeviceID"), let d = dlsym(lib, "MTActuatorOpen"),
              let e = dlsym(lib, "MTActuatorActuate"),
              let device = unsafeBitCast(a, to: CreateDefault.self)()
        else { return nil }
        var id: UInt64 = 0
        guard unsafeBitCast(b, to: GetID.self)(device, &id) == 0,
              let act = unsafeBitCast(c, to: FromID.self)(id),
              unsafeBitCast(d, to: Open.self)(act) == 0
        else { return nil }
        actuator = act
        actuate = unsafeBitCast(e, to: Actuate.self)
    }

    /// True if the motor accepted the pulse.
    func pulse(_ id: Int32) -> Bool { actuate(actuator, id, 0, 0, 0) == 0 }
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
