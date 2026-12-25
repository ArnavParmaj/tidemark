import SwiftUI

/// iPhone and iPad backups on this Mac. Needs no scan, so it works before the first one.
struct BackupsList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Finder's backups of your iPhone and iPad. One may be the only copy of what was on that device. Backups in iCloud are separate and not shown here.")
                .font(Theme.sans(12)).foregroundStyle(Theme.ink3).padding(.bottom, 10)
            switch model.backups.listing {
            case nil: ProgressView().controlSize(.small)
            case .found(let list):
                if list.isEmpty { note("No device backups on this Mac.") }
                ForEach(list) { row($0) }
            case .locked:
                note("Tidemark can't see your backups without Full Disk Access.")
                Button("Turn On Full Disk Access…") { FullDiskAccess.openSettings() }
                    .buttonStyle(PlainPill()).padding(.top, 10)
            case .failed(let why): note(why)
            }
        }
        .onAppear { model.backups.load() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.backups.load() }
    }

    private func row(_ b: BackupsModel.Backup) -> some View {
        let date = b.date.map { "Backed up \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "Backup date unknown"
        let detail = [b.device, date, b.finished ? "" : "Not finished"].filter { !$0.isEmpty }.joined(separator: " · ")
        let url = URL(fileURLWithPath: b.path)
        return HStack(spacing: 10) {
            Image(systemName: b.device.hasPrefix("iPad") ? "ipad" : "iphone").font(.system(size: 18))
                .foregroundStyle(Theme.ink2).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(b.name).font(Theme.sans(13, .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(detail).font(Theme.sans(11)).foregroundStyle(Theme.ink3)
                if b.encrypted {
                    Text("Encrypted: also holds saved passwords and Health data.").font(Theme.sans(11)).foregroundStyle(Theme.ink3)
                }
            }
            Spacer()
            if let bytes = b.bytes { Text(Bytes.text(bytes)).font(Theme.mono(12.5)).foregroundStyle(Theme.ink) } else { ProgressView().controlSize(.mini) }
            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "magnifyingglass").font(.system(size: 11)) }
                .buttonStyle(.plain).foregroundStyle(Theme.ink3).help("Show in Finder").accessibilityLabel("Show in Finder")
            Button("Remove…") { model.backups.review(b) }.buttonStyle(PlainPill()).disabled(b.bytes == nil)
                .accessibilityLabel("Remove the backup of \(b.name)")
        }
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func note(_ s: String) -> some View { Text(s).font(Theme.sans(12.5)).foregroundStyle(Theme.ink2) }
}
