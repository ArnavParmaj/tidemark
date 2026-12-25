import SwiftUI

/// Locations: the disk and any folder or drive scanned. Tools: Clean Up.
struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @State private var hasAccess = FullDiskAccess.granted

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                AppIconView().frame(width: 26, height: 26)
                Text("Tidemark").font(Theme.sans(15, .semibold)).tracking(-0.3)
            }
            .padding(.horizontal, 8).padding(.bottom, 20)

            Text("LOCATIONS").font(Theme.sans(10.5, .semibold)).tracking(0.8).foregroundStyle(Theme.ink3)
                .padding(.horizontal, 10).padding(.bottom, 8)

            LocationRow(icon: "internaldrive", title: "Macintosh HD",
                        subtitle: "\(Bytes.text(model.capacityFree)) free of \(Bytes.text(model.capacityTotal))",
                        meter: Double(model.capacityUsed) / Double(max(1, model.capacityTotal)),
                        selected: model.isWholeDisk && model.section == .map) {
                model.open(.disk)
            }
            ForEach(model.scannedFolders, id: \.self) { url in
                LocationRow(icon: url.path.hasPrefix("/Volumes/") && url.pathComponents.count == 3 ? "externaldrive" : "folder",
                            title: url.lastPathComponent, subtitle: url.deletingLastPathComponent().path(percentEncoded: false),
                            meter: nil, selected: model.target == .folder(url) && model.section == .map) {
                    model.open(.folder(url))
                }
            }
            LocationRow(icon: "folder.badge.plus", title: "Scan a Folder…", subtitle: "or an external drive", meter: nil, selected: false) {
                model.pickFolder()
            }

            Text("TOOLS").font(Theme.sans(10.5, .semibold)).tracking(0.8).foregroundStyle(Theme.ink3)
                .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 8)
            LocationRow(icon: "sparkles", title: "Clean Up",
                        subtitle: model.phase == .done ? "\(Bytes.text(model.cleanup.foundBytes)) found" : "after a scan",
                        meter: nil, selected: model.section == .cleanup) {
                model.section = .cleanup
            }
            LocationRow(icon: "doc.on.doc", title: "Your Files", subtitle: "large, old, duplicates",
                        meter: nil, selected: model.section == .files) {
                model.section = .files
            }
            LocationRow(icon: "square.grid.2x2", title: "Apps", subtitle: "remove apps and leftovers",
                        meter: nil, selected: model.section == .apps) {
                model.section = .apps
            }
            LocationRow(icon: "memorychip", title: "Memory", subtitle: "what is running now",
                        meter: nil, selected: model.section == .memory) {
                model.section = .memory
            }
            LocationRow(icon: "clock.arrow.circlepath", title: "History", subtitle: "put back from the Trash",
                        meter: nil, selected: model.section == .history) {
                model.section = .history
            }

            Spacer()
            if !hasAccess {
                // Reduced mode: the app works, but folders only Full Disk Access unlocks show as locked.
                VStack(alignment: .leading, spacing: 5) {
                    Label("Limited access", systemImage: "lock.fill").font(Theme.sans(12, .semibold)).foregroundStyle(Theme.ink)
                    Text("Mail, Messages, Safari and some app data show as locked.")
                        .font(Theme.sans(11)).foregroundStyle(Theme.ink2)
                    Button("Turn On Full Disk Access…") { FullDiskAccess.openSettings() }
                        .buttonStyle(.link).font(Theme.sans(11, .medium))
                }
                .padding(.horizontal, 4).padding(.bottom, 12)
            }
            Divider().padding(.bottom, 10)
            HStack {
                Text("Last scan")
                Spacer()
                // Redrawn every 30 s; a relative date is only worked out when the view draws.
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text(model.lastScan.map { $0.formatted(.relative(presentation: .named)) } ?? "never").font(Theme.mono(11))
                }
            }
            .font(Theme.sans(11)).foregroundStyle(Theme.ink3).padding(.horizontal, 4).padding(.bottom, 10)
            Button {
                model.phase == .scanning ? model.cancelScan() : model.startScan(model.target)
            } label: {
                Label(model.phase == .scanning ? "Stop Scan" : "Scan Again",
                      systemImage: model.phase == .scanning ? "stop.fill" : "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PlainPill())
            .controlSize(.small)
        }
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.rail.opacity(0.6))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasAccess = FullDiskAccess.granted
        }
    }
}

struct LocationRow: View {
    let icon: String
    let title: String
    let subtitle: String
    let meter: Double?
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: icon).font(.system(size: 14)).foregroundStyle(selected ? Theme.accent : Theme.ink2).frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.sans(13, selected ? .semibold : .regular)).foregroundStyle(Theme.ink).lineLimit(1)
                    Text(subtitle).font(Theme.mono(11)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                    if let meter {
                        Capsule().fill(Theme.line).frame(height: 3)
                            .overlay(alignment: .leading) {
                                GeometryReader { g in Capsule().fill(selected ? Theme.accent : Theme.ink2).frame(width: g.size.width * meter) }
                            }
                            .padding(.top, 4)
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.accent.opacity(0.1) : hover ? Theme.line2 : .clear, in: .rect(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
