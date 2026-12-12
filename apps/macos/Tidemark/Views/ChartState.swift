import Foundation
import Observation

/// Interruptible spring: retargeting keeps the current value and velocity.
/// `response` is roughly the settle time in seconds; damping 1 means no overshoot.
struct Spring {
    var value: Double
    var target: Double
    var velocity = 0.0
    private let k: Double
    private let c: Double

    init(_ v: Double, response: Double = 0.38, damping: Double = 1) {
        value = v
        target = v
        k = pow(2 * .pi / response, 2)
        c = 4 * .pi * damping / response
    }

    mutating func to(_ t: Double, instant: Bool = false) {
        target = t
        if instant { jump(t) }
    }

    mutating func jump(_ v: Double) {
        value = v
        target = v
        velocity = 0
    }

    mutating func step(_ dt: Double) {
        let n = max(1, Int(ceil(dt * 240)))
        let h = dt / Double(n)
        for _ in 0..<n {
            velocity += (-k * (value - target) - c * velocity) * h
            value += velocity * h
        }
        if abs(value - target) < 1e-5 && abs(velocity) < 1e-4 { jump(target) }
    }

    var moving: Bool { value != target || velocity != 0 }
}

/// A segment as drawn: its geometry eases toward the engine's latest numbers.
struct DrawSegment {
    var seg: Segment
    var x0, x1, rx, ry, rw, rh: Double
    var alpha: Double

    init(_ s: Segment, alpha: Double = 1) {
        seg = s
        (x0, x1, rx, ry, rw, rh) = (s.x0, s.x1, s.rx, s.ry, s.rw, s.rh)
        self.alpha = alpha
    }
}

/// Animation state of the chart. Only `animating` is observed; everything else changes every frame.
@MainActor @Observable
final class ChartState {
    var animating = false

    @ObservationIgnored var segments: [DrawSegment] = []
    @ObservationIgnored private var pending: [Segment]?
    @ObservationIgnored var x0 = Spring(0)
    @ObservationIgnored var x1 = Spring(1)
    @ObservationIgnored var depth = Spring(0)
    @ObservationIgnored var rx = Spring(0)
    @ObservationIgnored var ry = Spring(0)
    @ObservationIgnored var rw = Spring(1)
    @ObservationIgnored var rh = Spring(1)
    @ObservationIgnored var mode = Spring(0, response: 0.7)
    @ObservationIgnored var bezel = Spring(1, response: 0.9)
    @ObservationIgnored var lift: [UInt64: Spring] = [:]
    @ObservationIgnored var liftedKey: UInt64?
    @ObservationIgnored private var lastTick: Date?
    @ObservationIgnored private var liveEase = false
    @ObservationIgnored var reduceMotion = false
    @ObservationIgnored private var appliedVersion = -1

    func apply(_ shapes: [Segment], transition: ChartTransition, version: Int) {
        guard version != appliedVersion else { return }
        appliedVersion = version
        let instant = reduceMotion
        switch transition {
        case .zoomIn(let child) where !instant:
            guard let c = segments.first(where: { $0.seg.id == child && $0.seg.kind == .node }) else {
                return replace(shapes)
            }
            // Fly the viewport onto the child, then swap in its own, finer layout.
            x0.to(c.x0); x1.to(c.x1); depth.to(Double(c.seg.depth))
            rx.to(c.rx); ry.to(c.ry); rw.to(c.rw); rh.to(c.rh)
            bezel.jump(0); bezel.to(1)
            pending = shapes
        case .zoomOut(let from) where !instant:
            let old = Set(segments.map(\.seg.key))
            replace(shapes, fadeNew: old)
            guard let f = shapes.first(where: { $0.id == from && $0.kind == .node }) else { break }
            // Start framed on the folder we came from, then open out along the same path.
            x0.jump(f.x0); x1.jump(f.x1); depth.jump(Double(f.depth))
            rx.jump(f.rx); ry.jump(f.ry); rw.jump(f.rw); rh.jump(f.rh)
            x0.to(0); x1.to(1); depth.to(0); rx.to(0); ry.to(0); rw.to(1); rh.to(1)
            bezel.jump(0); bezel.to(1)
        case .live where !instant && !segments.isEmpty:
            var byKey: [UInt64: DrawSegment] = [:]
            for s in segments { byKey[s.seg.key] = s }
            segments = shapes.map { s in
                if var d = byKey[s.key] { d.seg = s; return d }
                var d = DrawSegment(s)
                d.x1 = d.x0 // new folders grow from their start angle
                return d
            }
            liveEase = true
        default:
            replace(shapes)
        }
        animating = true
    }

    private func replace(_ shapes: [Segment], fadeNew old: Set<UInt64> = []) {
        pending = nil
        segments = shapes.map { DrawSegment($0, alpha: old.isEmpty || old.contains($0.key) ? 1 : 0) }
        for v in [\ChartState.x0, \.depth, \.rx, \.ry] { self[keyPath: v].jump(0) }
        for v in [\ChartState.x1, \.rw, \.rh] { self[keyPath: v].jump(1) }
    }

    func setMode(_ treemap: Bool) {
        mode.to(treemap ? 1 : 0, instant: reduceMotion)
        animating = true
    }

    func setLift(_ key: UInt64?) {
        guard key != liftedKey else { return }
        if let k = liftedKey { lift[k]?.to(0, instant: reduceMotion) }
        liftedKey = key
        if let key {
            if lift[key] == nil { lift[key] = Spring(0, response: 0.28, damping: 0.86) }
            lift[key]?.to(1, instant: reduceMotion)
        }
        animating = true
    }

    /// Advances every spring to `now`. Returns false once everything has settled.
    func tick(_ now: Date) -> Bool {
        let dt = min(1.0 / 30, lastTick.map { now.timeIntervalSince($0) } ?? 1.0 / 60)
        lastTick = now
        var moving = false
        for kp in [\ChartState.x0, \.x1, \.depth, \.rx, \.ry, \.rw, \.rh, \.mode, \.bezel] {
            self[keyPath: kp].step(dt)
            moving = moving || self[keyPath: kp].moving
        }
        for k in Array(lift.keys) {
            lift[k]!.step(dt)
            if lift[k]!.moving { moving = true } else if lift[k]!.value == 0 { lift[k] = nil }
        }
        if let next = pending, !x0.moving || (abs(x0.value - x0.target) < 1e-3 && abs(x1.value - x1.target) < 1e-3) {
            let old = Set(segments.map(\.seg.key))
            replace(next, fadeNew: old)
            moving = true
        }
        if liveEase {
            let a = 1 - exp(-dt * 10)
            var still = true
            for i in segments.indices {
                var d = segments[i]
                let s = d.seg
                d.x0 += (s.x0 - d.x0) * a; d.x1 += (s.x1 - d.x1) * a
                d.rx += (s.rx - d.rx) * a; d.ry += (s.ry - d.ry) * a
                d.rw += (s.rw - d.rw) * a; d.rh += (s.rh - d.rh) * a
                if abs(s.x1 - d.x1) > 1e-5 || abs(s.x0 - d.x0) > 1e-5 { still = false }
                segments[i] = d
            }
            if still { liveEase = false } else { moving = true }
        }
        for i in segments.indices where segments[i].alpha < 1 {
            segments[i].alpha = min(1, segments[i].alpha + dt * 4)
            moving = true
        }
        if !moving { lastTick = nil }
        return moving
    }
}
