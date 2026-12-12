import SwiftUI

/// Installed apps with size and last use. Ticking an app offers its leftovers, unticked.
struct AppsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let a = model.apps
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Apps").font(Theme.sans(28, .semibold)).tracking(-1)
                    Text(a.loading ? "Reading apps…" :
                            "\(a.apps.count) apps · \(Bytes.text(a.totalBytes)). Open an app to see the data it left in your Library.")
                        .font(Theme.sans(14)).foregroundStyle(Theme.ink2).padding(.top, 6).padding(.bottom, 18)
                    if model.cleanup.testHome {
                        Text("Test mode: apps and leftovers come from \(a.home)").font(Theme.mono(11)).foregroundStyle(.orange).padding(.bottom, 12)
                    }
                    if a.loading && a.apps.isEmpty { ProgressView().controlSize(.small) }
                    ForEach(a.apps) { AppRow(app: $0) }

                    Text("LEFTOVERS OF REMOVED APPS").font(Theme.sans(10.5, .semibold)).tracking(0.8).foregroundStyle(Theme.ink3)
                        .padding(.top, 28).padding(.bottom, 6)
                    if let orphans = a.orphans {
                        if orphans.isEmpty {
                            Text("None found: everything in your Library belongs to an installed app.")
                                .font(Theme.sans(12)).foregroundStyle(Theme.ink3)
                        }
                        ForEach(orphans) { o in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(o.bundleID).font(Theme.mono(12.5, .medium)).foregroundStyle(Theme.ink)
                                ForEach(o.items) { ItemTick(item: $0) }
                            }
                            .padding(.vertical, 10)
                            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
                        }
                    } else {
                        Text("Data in your Library whose app is no longer on this Mac, matched by exact bundle ID.")
                            .font(Theme.sans(12)).foregroundStyle(Theme.ink2)
                        Button(a.loadingOrphans ? "Looking…" : "Look for Leftovers") { a.findOrphans() }
                            .buttonStyle(PlainPill()).disabled(a.loadingOrphans).padding(.top, 8)
                    }
                }
                .padding(.horizontal, 32).padding(.vertical, 28)
                .frame(maxWidth: 780, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            Divider()
            HStack {
                Text(a.selected.isEmpty ? "Tick what you want to remove." :
                        "\(a.selected.count) selected · \(Bytes.text(a.selectedBytes))")
                    .font(Theme.sans(13)).foregroundStyle(Theme.ink2)
                Spacer()
                Button("Review…") { a.review() }.buttonStyle(InkButton()).disabled(a.selected.isEmpty)
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
        }
        .onAppear { a.load() }
    }
}

private struct AppRow: View {
    @Environment(AppModel.self) private var model
    let app: AppsModel.App
    @State private var open = false

    var body: some View {
        let a = model.apps
        let item = a.appItem(app)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Toggle(isOn: tick(item.id, in: a)) { EmptyView() }
                    .toggleStyle(.checkbox).labelsHidden().accessibilityLabel("Remove \(app.name)")
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(app.name).font(Theme.sans(14, .semibold)).foregroundStyle(Theme.ink)
                        if !app.version.isEmpty { Text(app.version).font(Theme.mono(11)).foregroundStyle(Theme.ink3) }
                        if app.appStore { badge("App Store") }
                        if let cask = app.cask { badge("Homebrew: \(cask)") }
                        if app.admin && app.cask == nil { badge("needs password") }
                    }
                    Text(app.lastUsed.map { "Used \($0.formatted(.relative(presentation: .named)))" } ?? "Last used: unknown")
                        .font(Theme.sans(11.5)).foregroundStyle(Theme.ink3)
                }
                Spacer()
                Text(app.bytes.map(Bytes.text) ?? "…").font(Theme.mono(13)).foregroundStyle(Theme.ink)
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { open.toggle() }
                    a.loadLeftovers(app)
                } label: {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(Theme.ink3)
                .accessibilityLabel(open ? "Hide leftovers" : "Show leftovers")
            }
            if open {
                if let left = app.leftovers {
                    if left.isEmpty {
                        Text("No leftovers in your Library.").font(Theme.sans(12)).foregroundStyle(Theme.ink3).padding(.leading, 66)
                    } else {
                        Text("Leftovers, matched by bundle ID \(app.bundleID). Tick the ones to remove too.")
                            .font(Theme.sans(11.5)).foregroundStyle(Theme.ink2).padding(.leading, 66)
                        ForEach(left, id: \.path) { ItemTick(item: a.leftoverItem($0, bundleID: app.bundleID, appName: app.name)) }
                    }
                } else {
                    ProgressView().controlSize(.small).padding(.leading, 66)
                }
            }
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func badge(_ s: String) -> some View {
        Text(s).font(Theme.sans(10.5, .medium)).foregroundStyle(Theme.ink2)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .overlay(Capsule().strokeBorder(Theme.line))
    }
}

/// A leftover line with its own tick, path and size.
private struct ItemTick: View {
    @Environment(AppModel.self) private var model
    let item: CleanItem

    var body: some View {
        let a = model.apps
        HStack(spacing: 8) {
            Toggle(isOn: tick(item.id, in: a)) { EmptyView() }
                .toggleStyle(.checkbox).labelsHidden().accessibilityLabel(item.path ?? item.title)
            VStack(alignment: .leading, spacing: 1) {
                Text(tilde(item.path ?? "", home: a.home)).font(Theme.mono(11.5)).foregroundStyle(Theme.ink)
                    .lineLimit(1).truncationMode(.middle)
                if !item.rebuild.isEmpty { Text(item.rebuild).font(Theme.sans(11)).foregroundStyle(.orange) }
            }
            Spacer()
            Text(Bytes.text(item.bytes)).font(Theme.mono(11.5)).foregroundStyle(Theme.ink2)
            if let p = item.path {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) } label: {
                    Image(systemName: "magnifyingglass").font(.system(size: 11))
                }
                .buttonStyle(.plain).foregroundStyle(Theme.ink3).help("Show in Finder").accessibilityLabel("Show in Finder")
            }
        }
        .padding(.leading, 66).padding(.vertical, 2)
    }
}

@MainActor private func tick(_ id: String, in a: AppsModel) -> Binding<Bool> {
    Binding(get: { a.selected.contains(id) }, set: { if $0 { a.selected.insert(id) } else { a.selected.remove(id) } })
}
