import SwiftUI

/// What the cleanup rules found in the last scan. Nothing is selected until the user ticks it.
struct CleanupView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var c = model.cleanup
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Clean Up").font(Theme.sans(28, .semibold)).tracking(-1)
                    Text(subtitle).font(Theme.sans(14)).foregroundStyle(Theme.ink2).padding(.top, 6).padding(.bottom, 18)
                    if c.testHome {
                        Text("Test mode: rules look in \(c.home)").font(Theme.mono(11)).foregroundStyle(.orange).padding(.bottom, 12)
                    }
                    if model.phase == .done {
                        ForEach(c.groups) { GroupRow(group: $0) }
                        if !c.testHome {
                            Text("SIMULATORS").font(Theme.sans(10.5, .semibold)).tracking(0.8).foregroundStyle(Theme.ink3)
                                .padding(.top, 26).padding(.bottom, 4)
                            if c.loadingSimulators {
                                ProgressView().controlSize(.small).padding(.vertical, 10)
                            } else if c.simulators.isEmpty {
                                Text("No simulator runtimes to remove.").font(Theme.sans(12)).foregroundStyle(Theme.ink3).padding(.vertical, 10)
                            }
                            ForEach(c.simulators) { GroupRow(group: $0) }
                        }
                    }
                    ForEach(c.tools) { t in
                        Text(t.id.uppercased()).font(Theme.sans(10.5, .semibold)).tracking(0.8).foregroundStyle(Theme.ink3)
                            .padding(.top, 26).padding(.bottom, 4)
                        if let note = t.note { Text(note).font(Theme.sans(12)).foregroundStyle(Theme.ink3).padding(.vertical, 6) }
                        ForEach(t.groups) { GroupRow(group: $0) }
                    }
                }
                .padding(.horizontal, 32).padding(.vertical, 28)
                .frame(maxWidth: 780, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            Divider()
            HStack {
                Text(c.selected.isEmpty ? "Tick what you want to remove." :
                        "\(c.selected.count) selected · \(Bytes.text(c.selectedBytes))")
                    .font(Theme.sans(13)).foregroundStyle(Theme.ink2)
                Spacer()
                Button("Review…") { c.review() }.buttonStyle(InkButton()).disabled(c.selected.isEmpty)
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
        }
        .onAppear { c.loadSimulators(); c.loadTools() }
        // Back from opening Docker or Ollama.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in c.loadTools() }
    }

    private var subtitle: String {
        guard model.phase == .done else { return "Scan this Mac first; rules then show what can be removed safely." }
        let n = model.cleanup.groups.count
        return n == 0 ? "The rules found nothing to clean in this scan."
            : "\(Bytes.text(model.cleanup.foundBytes)) in \(n) kinds of rebuildable data. Nothing is selected until you tick it."
    }
}

struct TierDot: View {
    let tier: UInt8
    var body: some View {
        Circle().fill(tier == 1 ? Color.green : tier == 2 ? Color.yellow : tier == 3 ? Color.orange : Color.red)
            .frame(width: 7, height: 7)
            .accessibilityLabel(tier == 1 ? "Safe cache" : tier == 2 ? "Rebuildable" : tier == 3 ? "Your data" : "App")
    }
}

private struct GroupRow: View {
    @Environment(AppModel.self) private var model
    let group: CleanupModel.Group
    @State private var open = false

    var body: some View {
        let c = model.cleanup
        let byItem = group.tier >= 3
        // A simulator or the build cache is its own group: nothing more to list.
        let listed = group.items.first?.path != nil || group.items.first?.title != group.title
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 10) {
                if !byItem {
                    // Tier 3 is never selected by category (spec 4.3).
                    Toggle(isOn: Binding(
                        get: { group.items.allSatisfy { c.selected.contains($0.id) } },
                        set: { on in for i in group.items { if on { c.selected.insert(i.id) } else { c.selected.remove(i.id) } } }
                    )) { EmptyView() }
                    .toggleStyle(.checkbox).labelsHidden()
                    .accessibilityLabel("Select \(group.title)")
                }
                TierDot(tier: group.tier)
                Text(group.title).font(Theme.sans(14, .semibold)).foregroundStyle(Theme.ink)
                if listed && group.items.count > 1 {
                    Text("\(group.items.count) items").font(Theme.mono(11)).foregroundStyle(Theme.ink3)
                }
                Spacer()
                Text(Bytes.text(group.bytes)).font(Theme.mono(13)).foregroundStyle(Theme.ink)
                if (listed && !byItem) || !group.leftovers.isEmpty {
                    Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                            .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 20, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.ink3)
                    .accessibilityLabel(open ? "Hide items" : "Show items")
                }
            }
            Group {
                Text(group.explain).foregroundStyle(Theme.ink2)
                if !group.rebuild.isEmpty { Text(group.rebuild).foregroundStyle(Theme.ink3) }
                if byItem { Text("Your data: tick each item on its own.").foregroundStyle(.orange) }
            }
            .font(Theme.sans(12)).padding(.leading, byItem ? 17 : 41)
            if listed && (open || byItem) {
                ForEach(group.items) { ItemLine(item: $0) }.padding(.top, 4)
            }
            if open && !group.leftovers.isEmpty {
                Text("Leftovers: simulators set up with this system").font(Theme.sans(11.5, .semibold)).foregroundStyle(Theme.ink2)
                    .padding(.leading, 41).padding(.top, 6)
                ForEach(group.leftovers) { ItemLine(item: $0) }
            }
        }
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

private struct ItemLine: View {
    @Environment(AppModel.self) private var model
    let item: CleanItem

    var body: some View {
        let c = model.cleanup
        HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { c.selected.contains(item.id) },
                                 set: { if $0 { c.selected.insert(item.id) } else { c.selected.remove(item.id) } })) { EmptyView() }
                .toggleStyle(.checkbox).labelsHidden()
                .accessibilityLabel(item.path ?? item.title)
            Text(item.path.map { tilde($0, home: c.home) } ?? item.title)
                .font(Theme.mono(11.5)).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(Bytes.text(item.bytes)).font(Theme.mono(11.5)).foregroundStyle(Theme.ink2)
            if let p = item.path {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) } label: {
                    Image(systemName: "magnifyingglass").font(.system(size: 11))
                }
                .buttonStyle(.plain).foregroundStyle(Theme.ink3).help("Show in Finder").accessibilityLabel("Show in Finder")
            }
        }
        .padding(.leading, 41).padding(.vertical, 2)
    }
}

func tilde(_ path: String, home: String) -> String {
    path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}

/// The dry run: exactly what will happen to each ticked item, then progress, then the summary.
struct ReviewSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let c = model.cleanup
        VStack(alignment: .leading, spacing: 0) {
            if let outcomes = c.outcomes {
                summary(outcomes)
            } else if c.running {
                Spacer()
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Cleaning \(c.current)").font(Theme.sans(13)).foregroundStyle(Theme.ink2).lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                Spacer()
            } else {
                review
            }
        }
        .padding(24)
        .frame(width: 640, height: 540)
        .background(Theme.paper)
        .interactiveDismissDisabled(c.running)
    }

    private var review: some View {
        let c = model.cleanup
        let items = c.reviewItems
        let ok = items.filter { c.problems[$0.id] == nil }
        let ticks = ok.filter(\.needsTick)
        let names = ticks.prefix(3).map(\.title).joined(separator: ", ") + (ticks.count > 3 ? " and \(ticks.count - 3) more" : "")
        @Bindable var bindable = c
        return VStack(alignment: .leading, spacing: 0) {
            Text("Review").font(Theme.sans(22, .semibold)).tracking(-0.6)
            Text("Exactly what will happen. Nothing has changed yet.").font(Theme.sans(13)).foregroundStyle(Theme.ink2)
                .padding(.top, 4).padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                TierDot(tier: item.tier)
                                Text(item.title).font(Theme.sans(13, .semibold))
                                Spacer()
                                Text(Bytes.text(item.bytes)).font(Theme.mono(12))
                            }
                            if let p = item.path {
                                Text(tilde(p, home: c.home)).font(Theme.mono(11)).foregroundStyle(Theme.ink2)
                                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                            }
                            method(item)
                            if !item.rebuild.isEmpty { Text(item.rebuild).font(Theme.sans(11.5)).foregroundStyle(Theme.ink3) }
                            if let why = c.problems[item.id] {
                                Text("Will be skipped: \(why)").font(Theme.sans(11.5, .medium)).foregroundStyle(.red)
                            }
                        }
                        .padding(.vertical, 10)
                        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
                    }
                }
            }
            Text("Items moved to the Trash can be put back until you empty it; that is also when their space is freed.")
                .font(Theme.sans(11.5)).foregroundStyle(Theme.ink3).padding(.top, 12)
            if !ticks.isEmpty {
                Toggle(ticks[0].backup ? "I understand: without this backup, I can't restore “\(names)” from this Mac."
                       : "I understand: this can't be undone. Removed for good: \(names).", isOn: $bindable.understood)
                    .toggleStyle(.checkbox).font(Theme.sans(13, .medium)).padding(.top, 12)
            }
            HStack {
                Spacer()
                Button("Cancel") { c.reviewing = false }.buttonStyle(PlainPill()).keyboardShortcut(.cancelAction)
                Button("Clean Up \(Bytes.text(ok.reduce(0) { $0 + $1.bytes }))") { c.clean() }
                    .buttonStyle(InkButton()).disabled(ok.isEmpty || (!ticks.isEmpty && !c.understood))
            }
            .padding(.top, 12)
        }
    }

    @ViewBuilder private func method(_ item: CleanItem) -> some View {
        if item.undoable || (model.cleanup.testHome && item.fallbackTrash) {
            Text(!item.undoable ? "Moves to the Trash (test mode: commands don't run)"
                 : item.admin ? "Moves to the Trash · asks for your Mac password" : "Moves to the Trash").font(Theme.sans(11.5)).foregroundStyle(Theme.ink2)
        } else {
            (Text("Runs ") + Text(item.command.joined(separator: " ")).font(Theme.mono(11)) + Text(" · can't be undone"))
                .font(Theme.sans(11.5, .medium)).foregroundStyle(.orange)
            if item.fallbackTrash {
                Text("Moves to the Trash instead if \(item.command[0]) isn't installed.").font(Theme.sans(11.5)).foregroundStyle(Theme.ink3)
            }
        }
    }

    private func summary(_ outcomes: [CleanOutcome]) -> some View {
        let c = model.cleanup
        let trashed = outcomes.filter { $0.error == nil && $0.trashURL != nil }
        let ran = outcomes.filter { $0.error == nil && $0.trashURL == nil }
        let failed = outcomes.filter { $0.error != nil }
        let sum = { (o: [CleanOutcome]) in Bytes.text(o.reduce(0) { $0 + $1.item.bytes }) }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Done").font(Theme.sans(22, .semibold)).tracking(-0.6).padding(.bottom, 6)
            if !trashed.isEmpty {
                Label("Moved \(trashed.count) \(trashed.count == 1 ? "item" : "items") to the Trash · \(sum(trashed))", systemImage: "trash")
            }
            if !ran.isEmpty {
                Label("Ran \(ran.count) clean \(ran.count == 1 ? "command" : "commands") · about \(sum(ran)) freed", systemImage: "terminal")
            }
            if !failed.isEmpty {
                Label("\(failed.count) not cleaned", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(failed) { o in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(o.item.path.map { tilde($0, home: c.home) } ?? o.item.title).font(Theme.mono(11))
                                Text(o.error ?? "").font(Theme.sans(11.5)).foregroundStyle(Theme.ink2).textSelection(.enabled)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Spacer()
            Text("Space from the Trash is freed when you empty it. Scan again to update the map.")
                .font(Theme.sans(11.5)).foregroundStyle(Theme.ink3)
            HStack {
                Spacer()
                Button("Done") { c.reviewing = false }.buttonStyle(InkButton()).keyboardShortcut(.defaultAction)
            }
        }
        .font(Theme.sans(13))
    }
}
