import AppKit
import SwiftUI

/// Colors, type and metrics taken from the approved mockup (docs/design/mockup.html).
enum Theme {
    static let sidebarWidth: CGFloat = 216
    static let ledgerWidth: CGFloat = 340

    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom("Space Grotesk", size: size).weight(weight)
    }
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom("Geist Mono", size: size).weight(weight).monospacedDigit()
    }

    static let paper = dynamic(light: 0xFBFAF7, dark: 0x1A1816)
    static let rail = dynamic(light: 0xF2EFEA, dark: 0x151412)
    static let ink = dynamic(light: 0x1C1917, dark: 0xF3F0EB)
    static let ink2 = dynamic(light: 0x57534E, dark: 0xB6AEA5)
    static let ink3 = dynamic(light: 0x6F6861, dark: 0x958C83)
    static let accent = dynamic(light: 0x0F7F74, dark: 0x36C2B0)
    static let line = Color.primary.opacity(0.10)
    static let line2 = Color.primary.opacity(0.05)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

/// The eight categories, in the order the engine reports them.
enum DiskCategory: Int, CaseIterable, Identifiable {
    case apps, developer, media, documents, caches, icloud, system, other
    var id: Int { rawValue }

    var name: String {
        ["Apps", "Developer", "Media", "Documents", "Caches", "iCloud", "System", "Other"][rawValue]
    }

    /// Checked for deuteranopia, protanopia and tritanopia (closest pair ΔE ≥ 12.9).
    func color(dark: Bool) -> Color {
        let light: [UInt32] = [0x2A65AD, 0x0F8A7A, 0xD9623A, 0xE8A317, 0xD8CC52, 0x62B2E6, 0xA7ADB4, 0x6E5A4A]
        let night: [UInt32] = [0x5B8FE0, 0x2BB39F, 0xF07C50, 0xF2B33A, 0xE8DF7A, 0x8CCAF2, 0xB8BDC3, 0x9C8572]
        return Color(nsColor: NSColor(hex: (dark ? night : light)[rawValue]))
    }

    init(_ raw: UInt8) { self = DiskCategory(rawValue: Int(raw)) ?? .other }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    /// Mixes toward white (amount > 0) or black (amount < 0), like the mockup's `shade()`.
    func shaded(_ amount: Double) -> Color {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .gray
        let target: CGFloat = amount < 0 ? 0 : 1
        let p = CGFloat(min(abs(amount), 1))
        return Color(
            .sRGB, red: c.redComponent + (target - c.redComponent) * p,
            green: c.greenComponent + (target - c.greenComponent) * p,
            blue: c.blueComponent + (target - c.blueComponent) * p)
    }
}

enum Bytes {
    static let gb = 1_000_000_000.0

    /// "155", "44.9", "6.70", "512" (MB below 1 GB), matching Finder's decimal units.
    static func number(_ bytes: UInt64) -> String {
        let g = Double(bytes) / gb
        if g >= 100 { return String(format: "%.0f", g) }
        if g >= 10 { return String(format: "%.1f", g) }
        if g >= 1 { return String(format: "%.2f", g) }
        let m = Double(bytes) / 1_000_000
        if m >= 1 { return String(format: "%.0f", m) }
        return String(format: "%.0f", Double(bytes) / 1000)
    }

    static func unit(_ bytes: UInt64) -> String {
        bytes >= 1_000_000_000 ? "GB" : bytes >= 1_000_000 ? "MB" : "KB"
    }

    static func text(_ bytes: UInt64) -> String { "\(number(bytes)) \(unit(bytes))" }
}
