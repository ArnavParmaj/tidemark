import SwiftUI

struct MenuBarLabel: View {
    let space: FreeSpace

    var body: some View {
        let free = space.free.map(Bytes.text)
        Label(free ?? "Tidemark", systemImage: space.low ? "exclamationmark.triangle" : "internaldrive")
            .labelStyle(.titleAndIcon)
            .accessibilityLabel("Tidemark" + (free.map { ", \($0) free" } ?? "") + (space.low ? ", low on space" : ""))
    }
}

/// The menu bar popover: free space and the biggest memory users, with the Memory screen's stop actions.
struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let m = model.menuMemory, space = model.freeSpace
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(space.free.map(Bytes.text) ?? "…").font(Theme.sans(22, .semibold)).tracking(-0.6)
                Text("free").font(Theme.sans(13)).foregroundStyle(Theme.ink2)
                Spacer()
                if space.low {
                    Label("Low on space", systemImage: "exclamationmark.triangle").font(Theme.sans(12, .medium)).foregroundStyle(.orange)
                }
            }
            .accessibilityElement(children: .combine)
            Divider().padding(.top, 12)
            // Asked here and not in an alert: an alert would take the focus and close the popover.
            if let s = m.confirming {
                VStack(alignment: .leading, spacing: 8) {
                    Text(s.question).font(Theme.sans(14, .semibold))
                    Text(s.consequence).font(Theme.sans(12)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("Cancel", role: .cancel) { m.confirming = nil }.keyboardShortcut(.cancelAction)
                        Button(s.button, role: s.force ? .destructive : nil) {
                            m.confirming = nil
                            Task { await m.stop(s) }
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(.vertical, 14)
            } else {
                Text("Using the most memory").font(Theme.sans(12, .semibold)).foregroundStyle(Theme.ink2).padding(.top, 12)
                if !m.loaded { ProgressView().controlSize(.small).padding(.vertical, 12) }
                ForEach(m.top(5)) { MemoryRow(memory: m, row: $0) }
            }
            HStack {
                Button("Open Tidemark") {
                    dismiss()
                    NSApp.unhide(nil)
                    if let w = MainWindow.open { w.makeKeyAndOrderFront(nil) } else { openWindow(id: MainWindow.id) }
                    NSApp.activate()
                }
                Spacer()
                Button("Quit Tidemark") { NSApp.terminate(nil) }
            }
            .padding(.top, 14)
        }
        .foregroundStyle(Theme.ink)
        .tint(Theme.accent)
        .padding(16)
        .frame(width: 440)
        .task {
            await space.refresh()
            while !Task.isCancelled {
                await m.refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .onDisappear { m.confirming = nil }
    }
}

@MainActor
enum MainWindow {
    static let id = "main"
    static func matches(_ w: NSWindow?) -> Bool { w?.identifier?.rawValue.hasPrefix(id) == true }
    /// A closed window stays in the list, invisible; a minimized one is invisible too, but can come back.
    static var open: NSWindow? { NSApp.windows.first { matches($0) && ($0.isVisible || $0.isMiniaturized) } }
}
