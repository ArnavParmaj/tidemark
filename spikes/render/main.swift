// Spike 3: can SwiftUI Canvas animate N rounded rects at 120 Hz? Modes: canvas | dg (drawingGroup, Metal-backed).
// Usage: render <mode> <n> <seconds>. Prints frames/s and draw-closure CPU ms, then quits.
import SwiftUI
import QuartzCore

let args = CommandLine.arguments
let mode = args.count > 1 ? args[1] : "canvas"
let count = args.count > 2 ? Int(args[2])! : 5000
let seconds = args.count > 3 ? Double(args[3])! : 4

final class Stats: @unchecked Sendable {
    var frames = 0, drawTime = 0.0, worst = 0.0, start = CACurrentMediaTime()
}
let stats = Stats()

struct Shapes: View {
    let cols = Int(Double(count).squareRoot().rounded(.up))
    var body: some View {
        TimelineView(.animation) { tl in
            Canvas { ctx, size in
                let t0 = CACurrentMediaTime()
                let t = tl.date.timeIntervalSinceReferenceDate
                let cw = size.width / Double(cols), ch = size.height / Double(cols)
                for i in 0..<count {
                    // morph: each cell breathes and drifts, like zoom/morph interpolation
                    let k = 0.5 + 0.5 * sin(t * 2 + Double(i) * 0.01)
                    let x = Double(i % cols) * cw, y = Double(i / cols) * ch
                    let r = CGRect(x: x + cw * 0.1 * k, y: y + ch * 0.1 * k, width: cw * (0.9 - 0.2 * k), height: ch * (0.9 - 0.2 * k))
                    ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(Color(hue: Double(i % 7) / 7, saturation: 0.6, brightness: 0.9)))
                }
                let dt = (CACurrentMediaTime() - t0) * 1000
                stats.frames += 1; stats.drawTime += dt; stats.worst = max(stats.worst, dt)
            }
        }
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    func applicationDidFinishLaunching(_ n: Notification) {
        let root: AnyView = mode == "dg" ? AnyView(Shapes().drawingGroup()) : AnyView(Shapes())
        window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1400, height: 900),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: root.frame(width: 1400, height: 900))
        window.title = "Tidemark render spike (closes itself)"
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { stats.frames = 0; stats.drawTime = 0; stats.worst = 0; stats.start = CACurrentMediaTime() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1 + seconds) {
            let el = CACurrentMediaTime() - stats.start
            print(String(format: "mode=%@ n=%d fps=%.1f draw_ms_avg=%.2f draw_ms_worst=%.2f visible=%@", mode, count,
                         Double(stats.frames) / el, stats.drawTime / Double(max(stats.frames, 1)), stats.worst,
                         self.window.occlusionState.contains(.visible) ? "yes" : "no"))
            exit(0)
        }
    }
}

@main enum Main {
    static func main() {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            let d = Delegate()
            app.delegate = d
            app.setActivationPolicy(.regular)
            app.run()
        }
    }
}
