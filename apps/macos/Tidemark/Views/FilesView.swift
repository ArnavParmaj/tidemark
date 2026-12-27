import QuickLook
import SwiftUI

/// Large, old and duplicate files. Each file is ticked by hand, and Quick Look is one click away.
struct FilesView: View {
    @Environment(AppModel.self) private var model
    @State private var preview: URL?

    var body: some View {
        @Bindable var f = model.files
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Your Files").font(Theme.sans(28, .semibold)).tracking(-1)
                    Text("Big, forgotten and duplicate files \(f.root.isEmpty ? "on this Mac" : "in " + tilde(f.root, home: f.home)). Look before you remove: these are yours, not caches.")
                        .font(Theme.sans(14)).foregroundStyle(Theme.ink2).padding(.top, 6).padding(.bottom, 14)
                    Picker("", selection: $f.tab) { ForEach(FilesModel.Tab.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 540).padding(.bottom, 14)
                    if f.tab == .backups {
                        BackupsList()
                    } else if f.tab == .attachments {
                        AttachmentsList(preview: $preview)
                    } else if model.phase != .done {
                        Text("Scan first: the lists come from the last scan.").font(Theme.sans(13)).foregroundStyle(Theme.ink2)
                    } else {
                        switch f.tab {
                        case .large: largeList(f)
                        case .old: oldList(f)
                        case .duplicates: dupList(f)
                        case .backups, .attachments: EmptyView()
                        }
                    }
                }
                .padding(.horizontal, 32).padding(.vertical, 28)
                .frame(maxWidth: 780, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            switch f.tab {
            case .backups: EmptyView()
            case .attachments:
                let a = model.attachments
                footer(count: a.selected.count, bytes: a.selectedBytes) { a.review() }
            default:
                footer(count: f.selected.count, bytes: f.selectedBytes, blocked: f.allCopiesTicked) { f.review() }
            }
        }
        .quickLookPreview($preview)
        .onAppear { if model.phase == .done { f.appear() } }
        .onChange(of: model.phase) { if model.phase == .done { f.appear() } }
    }

    private func footer(count: Int, bytes: UInt64, blocked: Bool = false, review: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                if blocked {
                    Text("Leave at least one copy of each file unticked.").font(Theme.sans(13)).foregroundStyle(.orange)
                } else {
                    Text(count == 0 ? "Tick what you want to remove." : "\(count) selected · \(Bytes.text(bytes))")
                        .font(Theme.sans(13)).foregroundStyle(Theme.ink2)
                }
                Spacer()
                Button("Review…", action: review).buttonStyle(InkButton()).disabled(count == 0 || blocked)
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
        }
    }

    @ViewBuilder private func largeList(_ f: FilesModel) -> some View {
        @Bindable var f = f
        Picker("At least", selection: $f.largeMB) {
            ForEach([100, 250, 500, 1000, 5000] as [UInt64], id: \.self) { Text(Bytes.text($0 * 1_000_000)).tag($0) }
        }
        .frame(width: 180).padding(.bottom, 10)
        if let files = f.large {
            if files.isEmpty { empty("No files this big.") }
            ForEach(files, id: \.path) { row($0, f, detail: "Changed \(FileRow.date($0.mtime))") }
        } else { ProgressView().controlSize(.small) }
    }

    @ViewBuilder private func oldList(_ f: FilesModel) -> some View {
        @Bindable var f = f
        HStack(spacing: 16) {
            Picker("Not opened in", selection: $f.oldMonths) {
                ForEach([6, 12, 24, 36], id: \.self) { Text("\($0) months").tag($0) }
            }
            .frame(width: 210)
            Picker("At least", selection: $f.oldMB) {
                ForEach([10, 50, 100, 500] as [UInt64], id: \.self) { Text(Bytes.text($0 * 1_000_000)).tag($0) }
            }
            .frame(width: 160)
        }
        .padding(.bottom, 10)
        if let files = f.old {
            if files.isEmpty { empty("Nothing that old and that big.") }
            ForEach(files) { o in
                row(o.file, f, detail: o.lastOpened.map { "Last opened \($0.formatted(.relative(presentation: .named)))" } ?? "Last opened: unknown")
            }
        } else { ProgressView().controlSize(.small) }
    }

    @ViewBuilder private func dupList(_ f: FilesModel) -> some View {
        @Bindable var f = f
        HStack(spacing: 12) {
            Picker("At least", selection: $f.dupMB) {
                ForEach([1, 10, 100] as [UInt64], id: \.self) { Text(Bytes.text($0 * 1_000_000)).tag($0) }
            }
            .frame(width: 160)
            if let s = f.dupStatus {
                ProgressView(value: Double(s.done), total: Double(max(s.total, 1))).frame(width: 160)
                Text("\(Bytes.text(s.done)) of \(Bytes.text(s.total)) compared").font(Theme.mono(11)).foregroundStyle(Theme.ink2)
                Button("Stop") { f.cancelDuplicates() }.buttonStyle(PlainPill())
            } else {
                Button(f.duplicates == nil ? "Find Duplicates" : "Search Again") { f.findDuplicates() }.buttonStyle(PlainPill())
            }
        }
        .padding(.bottom, 6)
        Text("Compares the content of files of the same size. Hard links and APFS clones share their space, so they never count. iCloud files not on this Mac are skipped.")
            .font(Theme.sans(12)).foregroundStyle(Theme.ink3).padding(.bottom, 10)
        if let groups = f.duplicates {
            if groups.isEmpty { empty("No duplicates found.") }
            ForEach(groups, id: \.first?.path) { g in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(g.count) copies · frees up to \(Bytes.text(g.dropFirst().reduce(0) { $0 + $1.bytes }))")
                        .font(Theme.sans(12, .semibold)).foregroundStyle(Theme.ink2).padding(.top, 10)
                    ForEach(g, id: \.path) { row($0, f, detail: "Changed \(FileRow.date($0.mtime))") }
                }
            }
        }
    }

    private func row(_ file: YourFile, _ f: FilesModel, detail: String) -> some View {
        @Bindable var f = f
        return FileRow(file: file, detail: detail, ticked: $f.selected.contains("file:" + file.path), preview: $preview)
    }

    private func empty(_ s: String) -> some View { Text(s).font(Theme.sans(12.5)).foregroundStyle(Theme.ink3) }
}

/// One of the user's files: tick (if it can be removed), name, folder, size, Quick Look, Finder.
struct FileRow: View {
    @Environment(AppModel.self) private var model
    let file: YourFile
    let detail: String
    var ticked: Binding<Bool>?
    @Binding var preview: URL?

    var body: some View {
        let url = URL(fileURLWithPath: file.path)
        HStack(spacing: 10) {
            if let ticked {
                Toggle(isOn: ticked) { EmptyView() }
                    .toggleStyle(.checkbox).labelsHidden().accessibilityLabel("Remove \(url.lastPathComponent)")
            }
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.path)).resizable().frame(width: 24, height: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent).font(Theme.sans(13, .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(tilde((file.path as NSString).deletingLastPathComponent, home: model.cleanup.home) + " · " + detail)
                    .font(Theme.sans(11)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(Bytes.text(file.bytes)).font(Theme.mono(12.5)).foregroundStyle(Theme.ink)
            Button { preview = url } label: { Image(systemName: "eye").font(.system(size: 12)) }
                .buttonStyle(.plain).foregroundStyle(Theme.ink3).help("Quick Look").accessibilityLabel("Quick Look")
            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "magnifyingglass").font(.system(size: 11)) }
                .buttonStyle(.plain).foregroundStyle(Theme.ink3).help("Show in Finder").accessibilityLabel("Show in Finder")
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    static func date(_ t: Int64) -> String { Date(timeIntervalSince1970: TimeInterval(t)).formatted(date: .abbreviated, time: .omitted) }
}
