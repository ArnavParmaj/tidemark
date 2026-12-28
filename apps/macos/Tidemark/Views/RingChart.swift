import SwiftUI

/// The disk ring (sunburst) that morphs into a treemap. Drawn with Canvas; geometry from the engine.
struct RingChart: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var state = ChartState()
    @State private var hovered: Segment?
    @State private var hoverPoint: CGPoint = .zero
    @State private var paths: [(Path, Segment)] = []
    @State private var lensHidden = false
    @State private var rightClickMonitor: Any?

    var body: some View {
        // Read here so a change re-renders the Canvas even when no animation is running.
        let highlight = model.highlightedCategory
        GeometryReader { geo in
            TimelineView(.animation(paused: !state.animating)) { timeline in
                Canvas(rendersAsynchronously: false) { ctx, size in
                    if state.tick(timeline.date) == false {
                        DispatchQueue.main.async { if state.animating { state.animating = false } }
                    }
                    let drawn = draw(&ctx, size: size, highlight: highlight)
                    DispatchQueue.main.async { paths = drawn }
                }
            }
            .overlay { centerLabel(size: geo.size) }
            .overlay(alignment: .topLeading) { lens(in: geo.size) }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    if p != hoverPoint { lensHidden = false }
                    hoverPoint = p
                    let hit = hitTest(p)
                    if hit?.key != hovered?.key {
                        if hit != nil { Feedback.segmentHover() }
                        hovered = hit
                        state.setLift(hit?.kind == .node ? hit?.key : nil)
                    }
                case .ended:
                    hovered = nil
                    state.setLift(nil)
                }
            }
            .onTapGesture { p in tap(at: p, size: geo.size) }
            .contextMenu { if let h = hovered, h.kind == .node { NodeActions(id: h.id) } }
            .onAppear { aspectChanged(geo.size) }
            .onChange(of: geo.size) { _, s in aspectChanged(s) }
        }
        .onAppear {
            state.mode.jump(model.chartTreemap ? 1 : 0) // coming back from another screen starts with a new state
            sync()
        }
        .onChange(of: model.layoutVersion) { sync() }
        .onChange(of: model.chartTreemap) { _, t in state.setMode(t) }
        // A paused TimelineView keeps its last frame; wake it so the highlight is drawn.
        .onChange(of: model.highlightedCategory) { state.animating = true }
        .onAppear {
            // The context menu is an AppKit menu, so hide the hover card on the click that opens it.
            guard rightClickMonitor == nil else { return }
            rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown]) { e in
                lensHidden = true
                return e
            }
        }
        .onDisappear {
            if let m = rightClickMonitor { NSEvent.removeMonitor(m); rightClickMonitor = nil }
        }
        .onChange(of: reduceMotion, initial: true) { _, r in state.reduceMotion = r }
        .accessibilityHidden(true) // the ledger is the accessible list of the same items
    }

    private func sync() {
        state.apply(model.shapes, transition: model.transition, version: model.layoutVersion)
        hovered = nil
    }

    private func aspectChanged(_ size: CGSize) {
        guard size.height > 0 else { return }
        let a = (size.width - 44) / max(1, size.height - 68)
        if abs(a - model.chartAspect) > 0.05 {
            model.chartAspect = a
            if model.focus != nil, model.phase != .scanning { model.reload(.none) }
        }
    }

    // MARK: Geometry

    private struct Geo { var a0, a1, ri, ro, cx, cy, tx, ty, tw, th, rel: Double }

    private func radii(_ size: CGSize) -> (R: Double, r0: Double, cx: Double, cy: Double) {
        let R = min(size.width, size.height) * 0.40
        return (R, R * 0.33, size.width / 2, size.height / 2 + 6)
    }

    private func geometry(_ d: DrawSegment, _ size: CGSize) -> Geo {
        let (R, r0, cx, cy) = radii(size)
        let ring = (R - r0) / 4
        let span = max(1e-12, state.x1.value - state.x0.value)
        let k = 2 * Double.pi / span
        let lo = -Double.pi / 2, hi = 1.5 * Double.pi
        let a0 = min(hi, max(lo, (d.x0 - state.x0.value) * k - .pi / 2))
        let a1 = min(hi, max(lo, (d.x1 - state.x0.value) * k - .pi / 2))
        let rel = Double(d.seg.depth) - state.depth.value - 1
        let lv = state.lift[d.seg.key]?.value ?? 0
        let ri = r0 + rel * ring + 1
        let ro = r0 + (rel + 1) * ring - 1 + lv * 6
        let m = 22.0, mb = 46.0
        let sx = (size.width - 2 * m) / state.rw.value, sy = (size.height - m - mb) / state.rh.value
        var tx = m + (d.rx - state.rx.value) * sx, ty = m + (d.ry - state.ry.value) * sy
        var tw = d.rw * sx, th = d.rh * sy
        let g = min(1.2, tw * 0.1, th * 0.1)
        tx += g; ty += g; tw -= 2 * g; th -= 2 * g
        if lv > 0 { tx -= lv * 2; ty -= lv * 2; tw += lv * 4; th += lv * 4 }
        return Geo(a0: a0, a1: a1, ri: ri, ro: ro, cx: cx, cy: cy, tx: tx, ty: ty, tw: tw, th: th, rel: rel)
    }

    /// Wedge and rectangle as matched point lists (outer arc ↔ top edge, inner arc ↔ bottom edge).
    private func outline(_ g: Geo, _ t: Double) -> Path {
        let n = max(16, Int((g.a1 - g.a0) / 0.05)) // a wide arc needs more points to look round
        var p = Path()
        func pt(_ u: Double, _ r: Double, _ y: Double) -> CGPoint {
            let a = g.a0 + (g.a1 - g.a0) * u
            let sx = g.cx + cos(a) * r, sy = g.cy + sin(a) * r
            let qx = g.tx + g.tw * u
            return CGPoint(x: sx + (qx - sx) * t, y: sy + (y - sy) * t)
        }
        for i in 0...n { let u = Double(i) / Double(n); i == 0 ? p.move(to: pt(u, g.ro, g.ty)) : p.addLine(to: pt(u, g.ro, g.ty)) }
        for i in stride(from: n, through: 0, by: -1) { p.addLine(to: pt(Double(i) / Double(n), max(0, g.ri), g.ty + g.th)) }
        p.closeSubpath()
        return p
    }

    // MARK: Drawing

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, highlight: DiskCategory?) -> [(Path, Segment)] {
        guard size.width > 60, size.height > 60 else { return [] }
        let dark = scheme == .dark
        let t = state.mode.value
        let paper = Theme.paper
        let (R, r0, cx, cy) = radii(size)
        if t < 0.98 { drawBezel(&ctx, R: R, cx: cx, cy: cy, alpha: (1 - t) * state.bezel.value) }

        let vd = state.depth.target.rounded()
        let vx0 = state.x0.target, vx1 = state.x1.target
        var out: [(Path, Segment)] = []
        var labels: [(Segment, Geo)] = []
        let hoverSpan = hovered.map { ($0.depth, $0.x0, $0.x1) }
        // Lifted (hovered) segments draw last. In the treemap a parent must still sit under its children.
        let lift = { (i: Int) -> Double in
            let s = state.segments[i].seg
            return (t >= 0.5 ? Double(s.depth) * 10 : 0) + (state.lift[s.key]?.value ?? 0)
        }
        let order = state.segments.indices.sorted { lift($0) < lift($1) }
        for i in order {
            let d = state.segments[i]
            let rel = Double(d.seg.depth) - vd
            guard rel >= 1, rel <= 4, d.x1 > vx0 + 1e-12, d.x0 < vx1 - 1e-12 else { continue }
            let g = geometry(d, size)
            if t < 0.5 && g.a1 - g.a0 < 0.003 { continue }
            if t >= 0.5 && (g.tw < 1.5 || g.th < 1.5) { continue }
            let path = outline(g, t)
            var alpha = d.alpha
            if let (hd, h0, h1) = hoverSpan, !related(d.seg, hd, h0, h1) { alpha *= dark ? 0.35 : 0.4 }
            if let hc = highlight, d.seg.kind == .node || d.seg.kind == .smaller, d.seg.category != hc { alpha *= dark ? 0.22 : 0.28 }
            var c = ctx
            c.opacity = alpha
            switch d.seg.kind {
            case .free:
                drawHatch(&c, path: path, dark: dark)
            case .hidden:
                c.fill(path, with: .color(DiskCategory.system.color(dark: dark).opacity(model.phase == .scanning ? 0.25 : 0.55)))
                c.stroke(path, with: .color(paper), lineWidth: 1.25)
            default:
                let base = d.seg.category.color(dark: dark)
                let ringRel = max(0, g.rel)
                // Neighbours in the same category get slightly different tones, so they stay distinct.
                let vary = (Double(d.seg.id % 5) - 2) * 0.035
                let l = (t < 0.5 ? ringRel * (dark ? 0.07 : 0.1) : ringRel * 0.05 - (dark ? 0.1 : 0)) + vary
                let shading: GraphicsContext.Shading = t < 0.5
                    ? .radialGradient(
                        Gradient(stops: [
                            .init(color: base.shaded(l - 0.1), location: 0),
                            .init(color: base.shaded(l), location: 0.8),
                            .init(color: base.shaded(l + 0.16), location: 1),
                        ]), center: CGPoint(x: g.cx, y: g.cy), startRadius: max(0, g.ri), endRadius: max(1, g.ro))
                    : .linearGradient(
                        Gradient(stops: [
                            .init(color: base.shaded(l + 0.1), location: 0),
                            .init(color: base.shaded(l), location: 0.12),
                            .init(color: base.shaded(l - 0.08), location: 1),
                        ]), startPoint: CGPoint(x: 0, y: g.ty), endPoint: CGPoint(x: 0, y: g.ty + g.th))
                let lv = state.lift[d.seg.key]?.value ?? 0
                if lv > 0.02 {
                    c.drawLayer { l2 in
                        l2.addFilter(.shadow(color: .black.opacity(dark ? 0.6 : 0.3), radius: 8 * lv, y: 3 * lv))
                        l2.fill(path, with: shading)
                    }
                } else {
                    c.fill(path, with: shading)
                }
                c.stroke(path, with: .color(paper), lineWidth: 1.25)
            }
            if t > 0.85, g.tw > 80, g.th > 46, g.rel <= 0.5 { labels.append((d.seg, g)) }
            out.append((path, d.seg))
        }
        for (s, g) in labels { drawLabel(&ctx, s, g, alpha: (t - 0.85) / 0.15, dark: dark) }
        if t < 0.98 {
            // A recessed well in the middle, so the ring reads as raised around it.
            var c = ctx
            c.opacity = 1 - t
            let rr = r0 - 5
            let well = Path(ellipseIn: CGRect(x: cx - rr, y: cy - rr, width: rr * 2, height: rr * 2))
            c.fill(well, with: .color(paper))
            c.clip(to: well)
            c.fill(well, with: .radialGradient(
                Gradient(colors: [.clear, .black.opacity(dark ? 0.45 : 0.12)]),
                center: CGPoint(x: cx, y: cy - rr * 0.2), startRadius: rr * 0.7, endRadius: rr * 1.05))
        }
        return out
    }

    private func related(_ s: Segment, _ hd: Int, _ h0: Double, _ h1: Double) -> Bool {
        let eps = 1e-12
        if s.depth <= hd { return s.x0 <= h0 + eps && h1 <= s.x1 + eps }
        return h0 <= s.x0 + eps && s.x1 <= h1 + eps
    }

    private func drawHatch(_ c: inout GraphicsContext, path: Path, dark: Bool) {
        let ink = dark ? Color(white: 1).opacity(0.24) : Color.black.opacity(0.2)
        var h = c
        h.clip(to: path)
        let b = path.boundingRect
        var lines = Path()
        var x = b.minX - b.height
        while x < b.maxX {
            lines.move(to: CGPoint(x: x, y: b.maxY))
            lines.addLine(to: CGPoint(x: x + b.height, y: b.minY))
            x += 5
        }
        h.stroke(lines, with: .color(ink), lineWidth: 1)
        c.stroke(path, with: .color(ink.opacity(0.7)), lineWidth: 1)
    }

    private func drawBezel(_ ctx: inout GraphicsContext, R: Double, cx: Double, cy: Double, alpha: Double) {
        var c = ctx
        c.opacity = alpha
        let br = R + 14
        let ink = Theme.ink
        c.stroke(Path(ellipseIn: CGRect(x: cx - br, y: cy - br, width: br * 2, height: br * 2)), with: .color(ink.opacity(0.14)), lineWidth: 1)
        let total = model.atRoot && model.isWholeDisk ? model.capacityTotal : (model.focus?.bytes ?? 0)
        for i in 0..<100 {
            let a = -Double.pi / 2 + Double(i) / 100 * 2 * .pi
            let major = i % 25 == 0, mid = i % 5 == 0
            let len = major ? 9.0 : mid ? 5 : 2.5
            var tick = Path()
            tick.move(to: CGPoint(x: cx + cos(a) * br, y: cy + sin(a) * br))
            tick.addLine(to: CGPoint(x: cx + cos(a) * (br + len), y: cy + sin(a) * (br + len)))
            c.stroke(tick, with: .color(ink.opacity(major ? 0.55 : mid ? 0.3 : 0.16)), lineWidth: major ? 1.2 : 1)
            if major {
                let v = UInt64(Double(total) * Double(i) / 100)
                let label = i == 0 ? "0 / \(Bytes.text(total))" : Bytes.number(v)
                c.draw(Text(label).font(Theme.mono(9.5)).foregroundStyle(Theme.ink.opacity(0.55)),
                       at: CGPoint(x: cx + cos(a) * (br + 22), y: cy + sin(a) * (br + 22)))
            }
        }
    }

    private func drawLabel(_ ctx: inout GraphicsContext, _ s: Segment, _ g: Geo, alpha: Double, dark: Bool) {
        var c = ctx
        c.opacity = alpha
        let name = switch s.kind {
        case .free: "Free space"
        case .hidden: "macOS & hidden"
        case .smaller: "Smaller items"
        default: model.node(s.id)?.name ?? ""
        }
        let title = c.resolve(Text(name).font(Theme.sans(12, .semibold)).foregroundStyle(Theme.ink))
        let sub = c.resolve(Text(Bytes.text(s.bytes)).font(Theme.mono(11)).foregroundStyle(Theme.ink2))
        let w = min(g.tw - 14, max(title.measure(in: CGSize(width: 400, height: 20)).width, 44) + 18)
        let box = Path(roundedRect: CGRect(x: g.tx + 7, y: g.ty + 7, width: w, height: 38), cornerRadius: 6)
        c.fill(box, with: .color(Theme.paper.opacity(dark ? 0.82 : 0.9)))
        c.clip(to: box)
        c.draw(title, at: CGPoint(x: g.tx + 16, y: g.ty + 11), anchor: .topLeading)
        c.draw(sub, at: CGPoint(x: g.tx + 16, y: g.ty + 27), anchor: .topLeading)
    }

    // MARK: Interaction

    private func hitTest(_ p: CGPoint) -> Segment? {
        for (path, s) in paths.reversed() where path.contains(p) { return s }
        return nil
    }

    private func tap(at p: CGPoint, size: CGSize) {
        if let s = hitTest(p) {
            switch s.kind {
            case .node: model.zoom(into: s.id)
            case .smaller where s.id != model.focus?.id: model.zoom(into: s.id)
            default: break
            }
            return
        }
        let (_, r0, cx, cy) = radii(size)
        if !model.chartTreemap, hypot(p.x - cx, p.y - cy) < r0 { model.zoomOut() }
    }

    // MARK: Overlays

    @ViewBuilder private func centerLabel(size: CGSize) -> some View {
        let (_, r0, cx, cy) = radii(size)
        VStack(spacing: 1) {
            if model.phase == .scanning {
                Text("Found so far").font(Theme.sans(12, .medium)).foregroundStyle(Theme.ink2)
                bigNumber(model.stats.bytes)
                Text("\(model.stats.files.formatted()) files").font(Theme.mono(11)).foregroundStyle(Theme.ink3)
            } else if let f = model.focus {
                Text(model.atRoot ? "In use" : f.name).font(Theme.sans(12, .medium)).foregroundStyle(Theme.ink2).lineLimit(1)
                bigNumber(model.atRoot && model.isWholeDisk ? model.capacityUsed : f.bytes)
                Text(centerHint(f)).font(Theme.mono(11)).foregroundStyle(Theme.ink3).lineLimit(1)
            }
        }
        .frame(width: max(0, r0 * 1.5))
        .position(x: cx, y: cy)
        .opacity(model.chartTreemap ? 0 : 1)
        .animation(.easeOut(duration: 0.2), value: model.chartTreemap)
        .allowsHitTesting(false)
    }

    private func bigNumber(_ b: UInt64) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(Bytes.number(b)).font(Theme.mono(28, .medium)).tracking(-1.1).contentTransition(.numericText())
            Text(Bytes.unit(b)).font(Theme.mono(13)).foregroundStyle(Theme.ink2)
        }
        .foregroundStyle(Theme.ink)
    }

    private func centerHint(_ f: NodeInfo) -> String {
        if model.atRoot { return model.isWholeDisk ? "of \(Bytes.text(model.capacityTotal))" : "\(f.childCount) items" }
        let parent = model.focusChain.dropLast().last
        guard let p = parent, p.bytes > 0 else { return "" }
        return String(format: "%.1f%% of %@", Double(f.bytes) / Double(p.bytes) * 100, p.name)
    }

    @ViewBuilder private func lens(in size: CGSize) -> some View {
        if let h = hovered, model.phase != .scanning, !lensHidden {
            LensCard(segment: h)
                .fixedSize()
                .offset(x: hoverPoint.x + 250 > size.width ? hoverPoint.x - 250 : hoverPoint.x + 18,
                        y: hoverPoint.y + 190 > size.height ? hoverPoint.y - 196 : hoverPoint.y + 18)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }
}

/// The floating glass details card.
struct LensCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let segment: Segment

    var body: some View {
        let info = segment.kind == .node ? model.node(segment.id) : nil
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 2).fill(swatch).frame(width: 8, height: 8)
                Text(title(info)).font(Theme.sans(13, .semibold)).lineLimit(1)
            }
            Text(Bytes.text(segment.bytes)).font(Theme.mono(22)).tracking(-0.9).padding(.top, 4).padding(.bottom, 8)
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                ForEach(rows(info), id: \.0) { row in
                    GridRow {
                        Text(row.0).foregroundStyle(Theme.ink3)
                        Text(row.1).font(Theme.mono(11.5)).foregroundStyle(Theme.ink2).gridColumnAlignment(.trailing)
                    }
                }
            }
            .font(Theme.sans(11.5))
            .padding(.top, 8)
            if let note = note(info) {
                Text(note).font(Theme.sans(10.5)).foregroundStyle(Theme.ink3).padding(.top, 8)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(width: 232, alignment: .leading)
        .glassCard(cornerRadius: 11)
    }

    private var swatch: Color {
        switch segment.kind {
        case .free: .secondary.opacity(0.3)
        case .hidden: DiskCategory.system.color(dark: scheme == .dark)
        default: segment.category.color(dark: scheme == .dark)
        }
    }

    private func title(_ info: NodeInfo?) -> String {
        switch segment.kind {
        case .free: "Free space"
        case .hidden: "macOS & hidden"
        case .smaller: "Smaller items"
        case .node: info?.name ?? ""
        }
    }

    private func rows(_ info: NodeInfo?) -> [(String, String)] {
        switch segment.kind {
        case .free, .hidden:
            let total = max(1, model.capacityTotal)
            return [("Of the disk", String(format: "%.1f%%", Double(segment.bytes) / Double(total) * 100))]
        case .smaller:
            return [("Category", segment.category.name)]
        case .node:
            guard let info else { return [] }
            var r: [(String, String)] = []
            if let parent = model.node(info.parent), info.id != 0, parent.bytes > 0 {
                r.append(("Share of \(parent.name)", String(format: "%.1f%%", Double(info.bytes) / Double(parent.bytes) * 100)))
            }
            r.append(("Category", DiskCategory(info.category).name))
            r.append(("Modified", Date(timeIntervalSince1970: TimeInterval(info.mtime)).formatted(.relative(presentation: .named))))
            if info.isDir { r.append(("Items", info.childCount.formatted())) }
            return r
        }
    }

    private func note(_ info: NodeInfo?) -> String? {
        switch segment.kind {
        case .hidden: "macOS itself, snapshots, other volumes and folders Tidemark can't read."
        case .free: "Includes space macOS can free up on its own, like Finder."
        case .smaller: "Many small items, grouped. Click to open the folder."
        case .node:
            if let info, info.flags & 4 != 0 { "Locked: needs Full Disk Access." }
            else { info?.isDir == true ? "Click to open · right-click for actions" : "Right-click for actions" }
        }
    }
}

/// Right-click actions. Nothing is deleted in M2.
struct NodeActions: View {
    @Environment(AppModel.self) private var model
    let id: UInt32

    var body: some View {
        Button("Reveal in Finder") { model.reveal(id) }
        Button("Quick Look") { model.quickLook(id) }
        Divider()
        Button("Copy Path") { model.copyPath(id) }
    }
}

extension View {
    /// Floating glass: Liquid Glass on macOS 26, a material before that.
    @ViewBuilder func glassCard(cornerRadius: CGFloat) -> some View {
        #if compiler(>=6.2) // Liquid Glass needs the macOS 26 SDK
        if #available(macOS 26, *) {
            self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            materialCard(cornerRadius)
        }
        #else
        materialCard(cornerRadius)
        #endif
    }

    private func materialCard(_ cornerRadius: CGFloat) -> some View {
        Group {
            self.background(.regularMaterial, in: .rect(cornerRadius: cornerRadius))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Theme.line))
                .shadow(color: .black.opacity(0.18), radius: 14, y: 8)
        }
    }
}
