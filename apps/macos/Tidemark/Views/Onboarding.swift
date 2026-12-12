import Combine
import SwiftUI

/// Full-window welcome in three steps; text on the left, a live illustration on the right.
struct Onboarding: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let done: () -> Void
    @State private var step = 0
    @State private var hasAccess = FullDiskAccess.granted
    @State private var wholeDisk = true
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                ForEach(0..<3) { i in
                    page(i)
                        .offset(x: reduceMotion ? 0 : CGFloat(i - step) * 640)
                        .opacity(i == step ? 1 : 0)
                        .blur(radius: i == step || reduceMotion ? 0 : 6)
                        .allowsHitTesting(i == step)
                        .accessibilityHidden(i != step)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.55, dampingFraction: 1), value: step)
            Divider()
            footer.padding(.horizontal, 72).padding(.vertical, 18)
        }
        .background(Theme.paper)
        .onReceive(timer) { _ in if step == 1 { hasAccess = FullDiskAccess.granted } }
        .onKeyPress(.rightArrow) { if step < 2 { step += 1 }; return .handled }
        .onKeyPress(.leftArrow) { if step > 0 { step -= 1 }; return .handled }
    }

    @ViewBuilder private func page(_ i: Int) -> some View {
        HStack(spacing: 40) {
            VStack(alignment: .leading, spacing: 0) {
                Text(["01 / 03 · WELCOME", "02 / 03 · ACCESS", "03 / 03 · FIRST SCAN"][i])
                    .font(Theme.mono(11)).tracking(0.4).foregroundStyle(Theme.ink3)
                Text(["See what's filling your Mac.", "Let Tidemark read the whole disk.", "Where should Tidemark look first?"][i])
                    .font(Theme.sans(40, .semibold)).tracking(-1.8).lineSpacing(-4)
                    .foregroundStyle(Theme.ink)
                    .padding(.top, 14).padding(.bottom, 16)
                    .fixedSize(horizontal: false, vertical: true)
                switch i {
                case 0: welcome
                case 1: access
                default: firstScan
                }
            }
            .frame(maxWidth: 430, alignment: .leading)
            Group {
                switch i {
                case 0: DrawingRing()
                case 1: SettingsIllustration(on: hasAccess)
                default: AppIconView().frame(width: 200, height: 200).shadow(color: .black.opacity(0.25), radius: 30, y: 24)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 460)
        }
        .padding(.leading, 88).padding(.trailing, 72).padding(.top, 40)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 0) {
            lead("Tidemark maps every folder on your disk and tells you what each one is, so you can decide what to keep.")
            VStack(spacing: 0) {
                promise("checkmark.shield", "You decide", "Nothing is removed until you pick it and confirm.")
                promise("trash", "Trash first", "Removed items go to the Trash, so you can undo.")
                promise("lock", "Stays on your Mac", "No account, no tracking, no uploads.")
            }
            .overlay(alignment: .bottom) { Divider() }
        }
    }

    private var access: some View {
        VStack(alignment: .leading, spacing: 0) {
            lead("macOS hides Mail, Messages, Safari and some app data unless you turn on Full Disk Access. Tidemark only reads. Without it, those folders show up as locked.")
            HStack(spacing: 8) {
                Circle().fill(hasAccess ? Color.green : Color.orange).frame(width: 7, height: 7)
                Text(hasAccess ? "Full Disk Access is on" : "Full Disk Access is off").font(Theme.mono(12.5)).foregroundStyle(Theme.ink2)
            }
            .padding(.bottom, 22)
            .animation(.snappy, value: hasAccess)
            HStack(spacing: 10) {
                Button("Open System Settings") { FullDiskAccess.openSettings() }.buttonStyle(InkButton())
                Button("Show App in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }
                .buttonStyle(PlainPill())
            }
        }
    }

    private var firstScan: some View {
        VStack(alignment: .leading, spacing: 0) {
            lead("You can scan something else at any time from the sidebar.")
            VStack(spacing: 0) {
                choice(true, "This Mac", "Everything on Macintosh HD", "~1 min")
                choice(false, "A folder or drive", "Pick one in the next step", "varies")
            }
            .overlay(alignment: .bottom) { Divider() }
            .padding(.bottom, 28)
            Button("Start Scan") {
                done()
                if wholeDisk { model.startScan(.disk) } else { model.pickFolder() }
            }
            .buttonStyle(InkButton())
            .keyboardShortcut(.defaultAction)
        }
    }

    private var footer: some View {
        HStack {
            HStack(spacing: 6) {
                ForEach(0..<3) { i in
                    Capsule().fill(i == step ? Theme.ink : Theme.line).frame(width: i == step ? 30 : 18, height: 2)
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 1), value: step)
            Spacer()
            if step > 0 { Button("Back") { step -= 1 }.buttonStyle(.plain).foregroundStyle(Theme.ink2).padding(.trailing, 14) }
            if step < 2 {
                Button(step == 1 && !hasAccess ? "Skip for Now" : "Continue") { step += 1 }
                    .buttonStyle(PlainPill())
                    .keyboardShortcut(step < 2 ? .defaultAction : .init(.space, modifiers: []))
            }
        }
    }

    private func lead(_ s: String) -> some View {
        Text(s).font(Theme.sans(15)).foregroundStyle(Theme.ink2).lineSpacing(4).padding(.bottom, 26)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func promise(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.sans(13.5, .semibold)).foregroundStyle(Theme.ink)
                Text(text).font(Theme.sans(12.5)).foregroundStyle(Theme.ink2)
            }
            Spacer()
        }
        .padding(.vertical, 11)
        .overlay(alignment: .top) { Divider() }
    }

    private func choice(_ disk: Bool, _ title: String, _ text: String, _ time: String) -> some View {
        Button { wholeDisk = disk } label: {
            HStack(spacing: 12) {
                Circle().strokeBorder(wholeDisk == disk ? Theme.accent : Theme.ink3, lineWidth: wholeDisk == disk ? 5 : 1.5)
                    .frame(width: 16, height: 16)
                    .animation(.snappy, value: wholeDisk)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.sans(14, .semibold)).foregroundStyle(Theme.ink)
                    Text(text).font(Theme.sans(12.5)).foregroundStyle(Theme.ink2)
                }
                Spacer()
                Text(time).font(Theme.mono(11)).foregroundStyle(Theme.ink3)
            }
            .padding(.vertical, 14).padding(.horizontal, 4)
            .contentShape(Rectangle())
            .overlay(alignment: .top) { Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(wholeDisk == disk ? .isSelected : [])
    }
}

/// A sample disk ring that draws itself, ring by ring (decoration only; no real data yet).
struct DrawingRing: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()

    private static let rings: [[(Double, DiskCategory)]] = [
        [(0.42, .developer), (0.18, .media), (0.12, .apps), (0.08, .system), (0.06, .documents), (0.04, .other)],
        [(0.2, .developer), (0.14, .developer), (0.06, .caches), (0.12, .media), (0.04, .media), (0.07, .apps), (0.03, .apps), (0.05, .system), (0.04, .documents), (0.02, .icloud)],
        [(0.11, .developer), (0.06, .developer), (0.09, .developer), (0.03, .caches), (0.08, .media), (0.03, .media), (0.04, .apps), (0.03, .system), (0.02, .documents)],
    ]

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { tl in
            Canvas { ctx, size in
                let k = reduceMotion ? 9 : tl.date.timeIntervalSince(start)
                let cx = size.width / 2, cy = size.height / 2
                let R = min(cx, cy) * 0.86, r0 = R * 0.36, ring = (R - r0) / 3
                let gap = Theme.paper
                for (d, segs) in Self.rings.enumerated() {
                    var x = 0.0
                    for (w, cat) in segs {
                        let local = min(1, max(0, (k - Double(d) * 0.45 - x * 0.5) / 0.9))
                        defer { x += w }
                        guard local > 0 else { continue }
                        let e = 1 - pow(1 - local, 3)
                        let a0 = x * 2 * .pi - .pi / 2, a1 = a0 + w * 2 * .pi * e
                        let ri = r0 + Double(d) * ring + 1, ro = ri + ring - 2
                        var p = Path()
                        p.addArc(center: CGPoint(x: cx, y: cy), radius: ro, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
                        p.addArc(center: CGPoint(x: cx, y: cy), radius: ri, startAngle: .radians(a1), endAngle: .radians(a0), clockwise: true)
                        p.closeSubpath()
                        ctx.fill(p, with: .color(cat.color(dark: scheme == .dark)))
                        ctx.stroke(p, with: .color(gap), lineWidth: 1.5)
                    }
                }
            }
        }
        .onAppear { start = Date() }
        .accessibilityHidden(true)
    }
}

struct SettingsIllustration: View {
    let on: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Privacy & Security  ›").foregroundStyle(.secondary)
                Text("Full Disk Access").fontWeight(.semibold)
                Spacer()
            }
            .font(.system(size: 12)).padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            row(icon: AnyView(RoundedRectangle(cornerRadius: 6).fill(Color.gray)), "Terminal", true).opacity(0.5)
            Divider()
            row(icon: AnyView(AppIconView()), "Tidemark", on)
            Divider()
            row(icon: AnyView(RoundedRectangle(cornerRadius: 6).fill(Color.blue)), "Backup Utility", true).opacity(0.5)
        }
        .frame(width: 400)
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line))
        .shadow(color: .black.opacity(0.15), radius: 20, y: 12)
        .accessibilityHidden(true)
    }

    private func row(icon: AnyView, _ name: String, _ value: Bool) -> some View {
        HStack(spacing: 10) {
            icon.frame(width: 24, height: 24)
            Text(name).font(.system(size: 13))
            Spacer()
            Capsule().fill(value ? Theme.accent : Color.secondary.opacity(0.3)).frame(width: 26, height: 15)
                .overlay(alignment: value ? .trailing : .leading) { Circle().fill(.white).padding(2) }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: value)
    }
}
