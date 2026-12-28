import SwiftUI

/// What is using memory, biggest first. Reads again every few seconds while it is open.
struct MemoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.memory
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Memory").font(Theme.sans(28, .semibold)).tracking(-1)
                Text("What is running and how much of this Mac's \(memoryText(ProcessInfo.processInfo.physicalMemory)) it holds. A full memory is normal: macOS uses what is free. Stop something only if you don't need it.")
                    .font(Theme.sans(14)).foregroundStyle(Theme.ink2).padding(.top, 6).padding(.bottom, 18)
                    .fixedSize(horizontal: false, vertical: true)
                if !m.loaded { ProgressView().controlSize(.small) }
                ForEach(m.rows) { MemoryRow(memory: m, row: $0) }
                if m.loaded {
                    Text("Not listed: anything under \(memoryText(MemoryModel.smallest)), and the core of macOS, which only an administrator can read.")
                        .font(Theme.sans(12)).foregroundStyle(Theme.ink3).padding(.top, 14)
                }
            }
            .padding(.horizontal, 32).padding(.vertical, 28)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task {
            while !Task.isCancelled {
                await m.refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .alert(m.confirming.map(\.question) ?? "", isPresented: Binding(get: { m.confirming != nil }, set: { if !$0 { m.confirming = nil } }),
               presenting: m.confirming) { s in
            Button(s.button, role: s.force ? .destructive : nil) { Task { await m.stop(s) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.consequence) }
    }
}

struct MemoryRow: View {
    let memory: MemoryModel
    let row: MemoryModel.Row

    var body: some View {
        let m = memory
        let stubborn = m.stubborn[row.id] != nil
        HStack(spacing: 10) {
            icon.frame(width: 28, height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).font(Theme.sans(14, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(explain(m.models)).font(Theme.sans(11.5)).foregroundStyle(Theme.ink3)
                    .lineLimit(3).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
                if stubborn {
                    Text("Still running. It may be waiting for you, for example to save a document.")
                        .font(Theme.sans(11.5)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let e = m.errors[row.id] { Text(e).font(Theme.sans(11.5)).foregroundStyle(.red).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(memoryText(row.bytes)).font(Theme.mono(13)).foregroundStyle(Theme.ink)
            ZStack(alignment: .trailing) { // keeps its width without a button, so sizes line up
                if m.stopping.contains(row.id) {
                    ProgressView().controlSize(.small).accessibilityLabel("Stopping \(row.name)")
                } else if let title = action(stubborn, m.models) {
                    Button(title) { m.ask(row, force: stubborn) }.accessibilityLabel("\(title) \(row.name)")
                }
            }
            .frame(minWidth: 104, alignment: .trailing)
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    @ViewBuilder private var icon: some View {
        switch row.kind {
        case .app: Image(nsImage: NSWorkspace.shared.icon(forFile: row.path)).resizable()
        case .simulator: symbol("iphone")
        case .docker: symbol("shippingbox")
        case .ollama: symbol("brain")
        case .system: symbol("gearshape")
        case .other: symbol("terminal")
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 17)).foregroundStyle(Theme.ink2)
    }

    private func explain(_ models: [String]) -> String {
        switch row.kind {
        case .simulator: "A simulator runs a whole system in the background, even with its window closed."
        case .docker: "Docker runs containers in a Linux virtual machine, which holds memory even when they are idle."
        case .ollama: models.isEmpty ? "Runs AI models on this Mac. No model is loaded now."
            : "Runs AI models on this Mac. Loaded now: \(models.joined(separator: ", "))."
        case .app: row.count == 1 ? "An app." : "An app, counted with its \(row.count - 1) helper process\(row.count == 2 ? "" : "es")."
        case .system: "Part of macOS, which starts and stops it as needed."
        case .other: "A program running in the background" + (row.count > 1 ? " (\(row.count) processes)" : "")
            + ", at \(tilde(row.path, home: NSHomeDirectory()))"
        }
    }

    /// Nil when there is no safe way to stop it.
    private func action(_ stubborn: Bool, _ models: [String]) -> String? {
        switch row.kind {
        case .simulator: "Shut Down…"
        case .docker: "Stop…"
        case .ollama: models.isEmpty ? nil : "Unload…"
        case .app: stubborn ? "Force Quit…" : "Quit…"
        case .system, .other: nil
        }
    }
}

extension MemoryModel.Stop {
    var question: String {
        switch kind {
        case .simulator: "Shut down \(name)?"
        case .docker: "Stop Docker?"
        case .ollama: "Unload \(models.joined(separator: ", "))?"
        default: force ? "Force quit \(name)?" : "Quit \(name)?"
        }
    }

    var button: String {
        switch kind {
        case .simulator: "Shut Down"
        case .docker: "Stop"
        case .ollama: "Unload"
        default: force ? "Force Quit" : "Quit"
        }
    }

    var consequence: String {
        switch kind {
        case .simulator: "Apps running in it close. Its apps and data stay, and you can start it again from Xcode."
        case .docker: "All running containers stop. Images, volumes and stopped containers stay."
        case .ollama: "The model leaves memory and stays on disk. Ollama loads it again the next time it is used."
        default: force ? "Changes you haven't saved in \(name) may be lost."
            : "\(name) can still ask you to save open documents. Programs it started usually stop too."
        }
    }
}

/// Memory comes in powers of two: a Mac sold with 16 GB should not read "17.2 GB".
private func memoryText(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory)
}
