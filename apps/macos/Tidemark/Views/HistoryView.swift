import SwiftUI

/// Everything Tidemark removed, newest first; items still in the Trash can be put back.
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmClear = false
    @State private var problem: String?

    var body: some View {
        let c = model.cleanup
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("History").font(Theme.sans(28, .semibold)).tracking(-1)
                    Spacer()
                    if !c.history.isEmpty {
                        Button("Clear History…") { confirmClear = true }.buttonStyle(PlainPill())
                    }
                }
                Text(c.history.isEmpty ? "Nothing removed yet. Clean-ups are listed here, and items still in the Trash can be put back."
                        : "Items still in the Trash can be put back where they were. Nothing is ever overwritten.")
                    .font(Theme.sans(14)).foregroundStyle(Theme.ink2).padding(.top, 6).padding(.bottom, 18)
                ForEach(c.history, id: \.index) { e in
                    Row(entry: e, home: c.home) { Task { problem = await c.putBack(e) } }
                }
            }
            .padding(.horizontal, 32).padding(.vertical, 28)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onAppear { c.loadHistory() }
        .confirmationDialog("Clear the history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { c.clearHistory() }
        } message: {
            Text("Items stay in the Trash, but Tidemark can no longer put them back for you. You can still put them back from the Trash in Finder.")
        }
        .alert("Couldn't put it back", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: {
            Text(problem ?? "")
        }
    }
}

private struct Row: View {
    let entry: HistoryEntry
    let home: String
    let putBack: () -> Void

    var body: some View {
        let e = entry
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: e.restore ? "arrow.uturn.backward" : e.command.isEmpty ? "trash" : "terminal")
                .font(.system(size: 13)).foregroundStyle(Theme.ink2).frame(width: 18).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(e.restore ? "Put back: \(e.name)" : e.name).font(Theme.sans(13.5, .semibold)).foregroundStyle(Theme.ink)
                    Text(Date(timeIntervalSince1970: TimeInterval(e.time)).formatted(date: .abbreviated, time: .shortened))
                        .font(Theme.mono(11)).foregroundStyle(Theme.ink3)
                }
                if !e.path.isEmpty {
                    Text(e.path.hasPrefix(home + "/") ? "~" + e.path.dropFirst(home.count) : e.path)
                        .font(Theme.mono(11)).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                if !e.command.isEmpty {
                    Text("Ran \(e.command) · can't be put back").font(Theme.sans(11.5)).foregroundStyle(Theme.ink3)
                }
                if !e.error.isEmpty {
                    Text(e.error).font(Theme.sans(11.5)).foregroundStyle(.red).textSelection(.enabled)
                }
            }
            Spacer()
            if !e.restore { Text(Bytes.text(e.bytes)).font(Theme.mono(12)).foregroundStyle(Theme.ink2).padding(.top, 2) }
            if e.restorable {
                Button("Put Back", action: putBack).buttonStyle(PlainPill()).controlSize(.small)
            }
        }
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        .accessibilityElement(children: .combine)
    }
}
