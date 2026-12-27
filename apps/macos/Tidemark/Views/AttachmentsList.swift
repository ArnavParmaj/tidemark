import SwiftUI

/// Attachments kept by Mail (removable copies) and Messages (look only). Needs no scan.
struct AttachmentsList: View {
    @Environment(AppModel.self) private var model
    @Binding var preview: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if case .locked = model.attachments.listings[.mail], case .locked = model.attachments.listings[.messages] {
                note("Tidemark can't see your attachments without Full Disk Access.")
                Button("Turn On Full Disk Access…") { FullDiskAccess.openSettings() }
                    .buttonStyle(PlainPill()).padding(.top, 10)
            } else {
                section(.mail, "Mail downloads", "Copies Mail made when you opened an attachment. Unless you deleted the message, it still has its own. Quit Mail before removing any.")
                section(.messages, "Messages attachments", "These belong to your conversations and may be the only copy, so Tidemark only shows them. Delete them in Messages.")
                    .padding(.top, 26)
            }
        }
        .onAppear { model.attachments.load() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.attachments.load() }
    }

    private func section(_ s: AttachmentsModel.Source, _ title: String, _ explain: String) -> some View {
        @Bindable var a = model.attachments
        return VStack(alignment: .leading, spacing: 0) {
            Text(title).font(Theme.sans(15, .semibold)).foregroundStyle(Theme.ink)
            Text(explain).font(Theme.sans(12)).foregroundStyle(Theme.ink3).padding(.top, 3).padding(.bottom, 8)
            switch a.listings[s] {
            case nil: ProgressView().controlSize(.small)
            case .found(let files, let count, let bytes):
                if files.isEmpty {
                    note("No attachments here.")
                } else {
                    note(count > files.count ? "\(count) files · \(Bytes.text(bytes)) · the \(files.count) largest are listed" : "\(count) \(count == 1 ? "file" : "files") · \(Bytes.text(bytes))")
                    LazyVStack(spacing: 0) {
                        ForEach(files, id: \.path) { f in
                            FileRow(file: f, detail: "Changed \(FileRow.date(f.mtime))", ticked: s == .mail ? $a.selected.contains(f.path) : nil, preview: $preview)
                        }
                    }
                }
            case .locked: note("macOS doesn't let Tidemark read this folder.")
            case .failed(let why): note(why)
            }
        }
    }

    private func note(_ s: String) -> some View { Text(s).font(Theme.sans(12.5)).foregroundStyle(Theme.ink2) }
}

extension Binding where Value == Set<String> {
    /// A tick box's state: whether the set holds `id`.
    @MainActor func contains(_ id: String) -> Binding<Bool> {
        Binding<Bool>(get: { wrappedValue.contains(id) },
                      set: { if $0 { wrappedValue.insert(id) } else { wrappedValue.remove(id) } })
    }
}
