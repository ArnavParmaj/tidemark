import Foundation
import Observation
import UserNotifications

/// Free space for the menu bar, and the low-space reminder. Both are off until turned on in Settings.
/// Kept apart from `AppModel.capacityFree`, which has to stay as it was when the disk was scanned.
@MainActor @Observable
final class FreeSpace {
    static let indicatorKey = "menuBarIndicator"
    static let remindKey = "lowSpaceReminder"
    static let limitKey = "lowSpaceLimitGB"
    static let defaultLimit = 20
    /// Set once a reminder was shown, so a drop is reported once, also across launches.
    static let remindedKey = "lowSpaceReminded"

    private(set) var free: UInt64?
    /// Below the user's limit. Never set while the reminder is off.
    private(set) var low = false
    /// The reminder is on, but macOS doesn't let Tidemark show notifications.
    private(set) var blocked = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private let presenter = Presenter()

    /// Total and free bytes of the startup disk. Like Finder, space macOS can purge counts as free.
    nonisolated static func capacity() -> (total: UInt64, free: UInt64)? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys), let total = v.volumeTotalCapacity else { return nil }
        // macOS answers 0 when it can't work out what is purgeable.
        let purgeable = v.volumeAvailableCapacityForImportantUsage ?? 0
        let free = purgeable > 0 ? purgeable : Int64(v.volumeAvailableCapacity ?? 0)
        return (UInt64(max(0, total)), UInt64(max(0, free)))
    }

    func start() {
        guard loop == nil else { return }
        UNUserNotificationCenter.current().delegate = presenter
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    func refresh() async {
        let settings = UserDefaults.standard
        guard settings.bool(forKey: Self.indicatorKey) || settings.bool(forKey: Self.remindKey) else { return }
        guard let now = await Task.detached(operation: { Self.capacity()?.free }).value else { return }
        free = now
        guard settings.bool(forKey: Self.remindKey) else { low = false; return }
        let limit = UInt64(max(1, settings.object(forKey: Self.limitKey) == nil ? Self.defaultLimit : settings.integer(forKey: Self.limitKey)))
        low = now < limit * 1_000_000_000
        let next = Self.reminder(free: now, limit: limit * 1_000_000_000, reminded: settings.bool(forKey: Self.remindedKey))
        settings.set(next.reminded, forKey: Self.remindedKey)
        guard next.notify else { return }
        // On its own: macOS may wait for the user's permission, and the number has to stay current.
        Task {
            if await !notify(free: now, limit: limit) {
                UserDefaults.standard.set(false, forKey: Self.remindedKey) // not shown, so it still has to be
            }
        }
    }

    /// One reminder per drop below the limit. Space has to recover by a tenth of the limit before the
    /// next, so a disk hovering around the limit doesn't nag.
    nonisolated static func reminder(free: UInt64, limit: UInt64, reminded: Bool) -> (notify: Bool, reminded: Bool) {
        if free < limit { return (!reminded, true) }
        return (false, reminded && free < limit + limit / 10)
    }

    /// Asks macOS for permission; it shows its question only the first time.
    func requestPermission() async {
        blocked = await !((try? UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false)
    }

    private func notify(free: UInt64, limit: UInt64) async -> Bool {
        await requestPermission()
        guard !blocked else { return false }
        let content = UNMutableNotificationContent()
        content.title = "\(Bytes.text(free)) free on this Mac"
        content.body = "That is below the \(limit) GB you set. Tidemark can show what takes up space."
        content.sound = .default
        let request = UNNotificationRequest(identifier: "low-space", content: content, trigger: nil)
        do { try await UNUserNotificationCenter.current().add(request) } catch { return false }
        return true
    }

    /// Without this, macOS hides an app's notifications while the app is in front.
    private final class Presenter: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
            [.banner, .list, .sound]
        }
    }
}
