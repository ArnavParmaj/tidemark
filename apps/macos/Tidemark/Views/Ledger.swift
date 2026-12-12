import SwiftUI

/// The list next to the ring: hairlines and numbers, no cards. It is also the accessible
/// version of the chart (VoiceOver reads name, size and category; Return opens a folder).
struct Ledger: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var selection: UInt32?

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 14)
            if model.phase == .scanning {
                scanStats.padding(.horizontal, 20).padding(.bottom, 14)
            }
            if model.atRoot && model.phase == .done {
                Picker("", selection: $model.ledgerTab) {
                    Text("Folders").tag(AppModel.LedgerTab.folders)
                    Text("Categories").tag(AppModel.LedgerTab.categories)
                }
                .pickerStyle(.segmented).labelsHidden()
                .padding(.horizontal, 20).padding(.bottom, 8)
            }
            Divider()
            rows
            Divider()
            WhyDifferent().padding(.horizontal, 20)
        }
        .frame(width: Theme.ledgerWidth)
        .background(Theme.paper)
        .onChange(of: model.focus?.id) { selection = nil }
        .onChange(of: model.ledgerTab) { model.highlightedCategory = nil }
    }

    // MARK: Header

    @ViewBuilder private var header: some View {
        if model.phase == .scanning {
            eyebrow("Scanning \(model.isWholeDisk ? "Macintosh HD" : model.target.path)", "")
            big(model.stats.bytes, suffix: "found")
            Text("Reading folders. Nothing is changed.").font(Theme.sans(12)).foregroundStyle(Theme.ink2)
        } else if let f = model.focus {
            if model.atRoot && model.isWholeDisk {
                eyebrow("Macintosh HD · free", "")
                big(model.capacityFree, suffix: "free")
                (Text(Bytes.text(model.capacityUsed)).font(Theme.mono(12, .medium)).foregroundColor(Theme.ink)
                    + Text(" used of \(Bytes.text(model.capacityTotal))").font(Theme.sans(12)).foregroundColor(Theme.ink2))
                CapacityBar().padding(.top, 14)
            } else {
                eyebrow(model.atRoot ? "Folder" : (model.focusChain.dropLast().last.map { "In \($0.name)" } ?? ""), "\(f.childCount.formatted()) items")
                big(f.bytes, suffix: nil)
                Text(f.name).font(Theme.sans(12, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
            }
        } else {
            eyebrow("Macintosh HD", "")
            big(model.capacityFree, suffix: "free")
        }
    }

    private func eyebrow(_ left: String, _ right: String) -> some View {
        HStack {
            Text(left.uppercased()).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(right.uppercased())
        }
        .font(Theme.sans(10.5, .semibold)).tracking(0.8).foregroundStyle(Theme.ink3)
    }

    private func big(_ b: UInt64, suffix: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(Bytes.number(b)).font(Theme.mono(40, .medium)).tracking(-2).contentTransition(.numericText())
            Text([Bytes.unit(b), suffix].compactMap { $0 }.joined(separator: " ")).font(Theme.mono(14)).foregroundStyle(Theme.ink2)
        }
        .foregroundStyle(Theme.ink)
        .padding(.top, 6).padding(.bottom, 2)
        .animation(.snappy, value: b)
    }

    private var scanStats: some View {
        HStack(spacing: 10) {
            stat("Files", model.stats.files.formatted())
            stat("Folders", model.stats.dirs.formatted())
            stat("Time", String(format: "%.1f s", model.stats.elapsed))
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Divider()
            Text(label.uppercased()).font(Theme.sans(10.5, .semibold)).tracking(0.6).foregroundStyle(Theme.ink3).padding(.top, 6)
            Text(value).font(Theme.mono(15)).foregroundStyle(Theme.ink).contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Rows

    @ViewBuilder private var rows: some View {
        if model.phase == .scanning {
            VStack(spacing: 0) { ForEach(0..<9, id: \.self) { i in SkeletonRow(width: 0.5 + Double((i * 37) % 40) / 100) } }
                .padding(.horizontal, 12)
            Spacer()
        } else if model.atRoot && model.ledgerTab == .categories {
            let max = model.categoryTotals.max() ?? 1
            List {
                ForEach(DiskCategory.allCases.sorted { total($0) > total($1) }) { c in
                    LedgerRow(name: c.name, bytes: total(c), share: Double(total(c)) / Double(Swift.max(1, max)), color: c.color(dark: scheme == .dark), free: false)
                        .accessibilityLabel("\(c.name), \(Bytes.text(total(c)))")
                        .onHover { inside in
                            if inside { model.highlightedCategory = c }
                            else if model.highlightedCategory == c { model.highlightedCategory = nil }
                        }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
        } else {
            let kids = model.children.filter { $0.bytes > 0 }
            let max = kids.first?.bytes ?? 1
            List(selection: $selection) {
                ForEach(kids, id: \.id) { n in
                    LedgerRow(name: n.name, bytes: n.bytes, share: Double(n.bytes) / Double(Swift.max(1, max)),
                              color: DiskCategory(n.category).color(dark: scheme == .dark), free: false,
                              note: n.isDir ? nil : "file", locked: n.flags & 4 != 0, selected: selection == n.id)
                        .tag(n.id)
                        .contextMenu { NodeActions(id: n.id) }
                        .accessibilityLabel("\(n.name), \(Bytes.text(n.bytes)), \(DiskCategory(n.category).name)\(n.isDir ? ", folder" : "")")
                        .accessibilityAction(named: "Open") { model.zoom(into: n.id) }
                }
                if model.atRoot && model.isWholeDisk && model.focus != nil {
                    if model.hiddenBytes > 0 {
                        LedgerRow(name: "macOS & hidden", bytes: model.hiddenBytes, share: 0, color: DiskCategory.system.color(dark: scheme == .dark).opacity(0.55), free: false)
                    }
                    LedgerRow(name: "Free space", bytes: model.capacityFree, share: 0, color: .clear, free: true)
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: UInt32.self) { ids in
                if let id = ids.first { NodeActions(id: id) }
            } primaryAction: { ids in
                if let id = ids.first { model.zoom(into: id) }
            }
            .onKeyPress(.return) {
                guard let id = selection else { return .ignored }
                model.zoom(into: id)
                return .handled
            }
        }
    }

    private func total(_ c: DiskCategory) -> UInt64 {
        c.rawValue < model.categoryTotals.count ? model.categoryTotals[c.rawValue] : 0
    }
}

struct LedgerRow: View {
    let name: String
    let bytes: UInt64
    let share: Double
    let color: Color
    let free: Bool
    var note: String? = nil
    var locked = false
    /// Selected rows sit on the accent fill, so their text turns white.
    var selected = false

    var body: some View {
        let ink: Color = selected ? .white : Theme.ink
        let ink2: Color = selected ? .white.opacity(0.85) : Theme.ink2
        let ink3: Color = selected ? .white.opacity(0.7) : Theme.ink3
        VStack(spacing: 5) {
            HStack(spacing: 11) {
                Group {
                    if free { Hatch().frame(width: 8, height: 8).overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Theme.line)) }
                    else { RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8) }
                }
                HStack(spacing: 6) {
                    Text(name).font(Theme.sans(13)).foregroundStyle(ink).lineLimit(1).truncationMode(.middle)
                    if let note { Text(note).font(Theme.sans(11)).foregroundStyle(ink3) }
                    if locked { Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(ink3).help("Needs Full Disk Access") }
                }
                Spacer(minLength: 8)
                Text(Bytes.text(bytes)).font(Theme.mono(12)).foregroundStyle(ink2)
            }
            if share > 0 {
                GeometryReader { g in
                    Capsule().fill(selected ? .white.opacity(0.25) : Theme.line2)
                        .overlay(alignment: .leading) { Capsule().fill(selected ? .white : color).frame(width: g.size.width * share) }
                }
                .frame(height: 2).padding(.leading, 19)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine) // one VoiceOver stop per row
        .listRowSeparator(.visible)
        .listRowSeparatorTint(Theme.line2)
    }
}

struct SkeletonRow: View {
    let width: Double
    @State private var phase = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 11) {
            RoundedRectangle(cornerRadius: 2).fill(Theme.line).frame(width: 8, height: 8)
            GeometryReader { g in RoundedRectangle(cornerRadius: 3).fill(Theme.line).frame(width: g.size.width * width) }.frame(height: 10)
            RoundedRectangle(cornerRadius: 3).fill(Theme.line).frame(width: 52, height: 10)
        }
        .padding(.vertical, 12).padding(.horizontal, 8)
        .opacity(phase ? 0.45 : 1)
        .onAppear { if !reduceMotion { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { phase = true } } }
        .overlay(alignment: .bottom) { Divider().opacity(0.5) }
        .accessibilityHidden(true)
    }
}

/// The capacity strip: categories, then "macOS & hidden", then hatched free space.
struct CapacityBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var shown = false

    var body: some View {
        let total = Double(max(1, model.capacityTotal))
        let cats = DiskCategory.allCases.sorted { value($0) > value($1) }
        VStack(spacing: 4) {
            GeometryReader { g in
                HStack(spacing: 1) {
                    ForEach(cats) { c in
                        Rectangle().fill(c.color(dark: scheme == .dark)).frame(width: max(0, g.size.width * Double(value(c)) / total * (shown ? 1 : 0)))
                    }
                    Rectangle().fill(DiskCategory.system.color(dark: scheme == .dark).opacity(0.5))
                        .frame(width: max(0, g.size.width * Double(model.hiddenBytes) / total * (shown ? 1 : 0)))
                    Hatch().overlay(Rectangle().strokeBorder(Theme.line))
                }
            }
            .frame(height: 8).clipShape(RoundedRectangle(cornerRadius: 2))
            HStack {
                ForEach(0..<5) { i in
                    if i > 0 { Spacer() }
                    Text(i == 4 ? Bytes.text(model.capacityTotal) : Bytes.number(UInt64(total * Double(i) / 4)))
                }
            }
            .font(Theme.mono(9.5)).foregroundStyle(Theme.ink3)
        }
        .onAppear { withAnimation(.spring(response: 0.9, dampingFraction: 1)) { shown = true } }
        .accessibilityElement()
        .accessibilityLabel("\(Bytes.text(model.capacityUsed)) used of \(Bytes.text(model.capacityTotal))")
    }

    private func value(_ c: DiskCategory) -> UInt64 {
        c.rawValue < model.categoryTotals.count ? model.categoryTotals[c.rawValue] : 0
    }
}

struct Hatch: View {
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            var x = -size.height
            while x < size.width {
                p.move(to: CGPoint(x: x, y: size.height))
                p.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 4
            }
            ctx.stroke(p, with: .color(.primary.opacity(0.18)), lineWidth: 1)
        }
    }
}

struct WhyDifferent: View {
    @State private var open = false
    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            Text("Tidemark counts the space files really take on disk. APFS clones and hard links are counted once, and iCloud files kept only online count as zero. Space used by macOS itself, Time Machine snapshots and folders Tidemark can't read shows up as \"macOS & hidden\".")
                .font(Theme.sans(12)).foregroundStyle(Theme.ink2).lineSpacing(3)
                .padding(.bottom, 12).padding(.top, 4)
        } label: {
            Text("Why Finder shows a different number").font(Theme.sans(12, .medium)).foregroundStyle(Theme.ink2)
        }
        .padding(.vertical, 10)
    }
}
