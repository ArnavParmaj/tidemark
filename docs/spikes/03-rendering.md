# Spike 3: SwiftUI Canvas vs Metal-backed drawing

**Verdict: pass. Plain SwiftUI `Canvas` is enough. No custom Metal renderer is needed for the MVP.**

Code: [`spikes/render/main.swift`](../../spikes/render/main.swift). A 1400×900 window with a `TimelineView(.animation)` + `Canvas`. It draws N rounded rectangles; every rectangle moves and resizes every frame (a stand-in for zoom and morph interpolation), with per-item colors. Machine: Apple M4 MacBook Pro, built-in 120 Hz ProMotion display, Swift 6.4 `-O`.

## Results (4 s per run, after 1 s warm-up)
| Shapes | `Canvas` fps | `Canvas` draw ms (avg / worst) | `.drawingGroup()` fps | `.drawingGroup()` draw ms (avg / worst) |
|---|---|---|---|---|
| 2,000 | 120 | 0.94 / 1.97 | 120 | 0.98 / 2.00 |
| 5,000 | 120 | 1.60 / 3.79 | 120 | 1.50 / 2.95 |
| 10,000 | 120 | 1.52 / 2.50 | 120 | 1.52 / 2.87 |
| 20,000 | 120 | 3.08 / 3.39 | 120 | 3.06 / 5.69 |
| 50,000 | 59 | 7.70 / 13.37 | 60 | 7.58 / 7.89 |

"Draw ms" is the CPU time spent inside the `Canvas` closure; fps is how often the closure ran per second.

## Conclusions
- The target from architecture.md §8 (5,000 animated shapes at 120 Hz) is met with **about 5× headroom**. 20,000 shapes still hold 120 fps.
- `.drawingGroup()` (Metal-backed rasterization) makes no measurable difference at these sizes, so leave it off and keep the simpler path.
- **Cap the visible shapes at about 10,000** (merge small items into "smaller items"). That leaves room for labels, hover effects and an older Mac (M1, 60 Hz).
- Combined with spike 2: Rust sends packed layout buffers once per zoom (0.04 ms for 5,000 items), and Swift interpolates and draws (about 1.5 ms per frame).

## Gotcha found
A SwiftUI `App`/`WindowGroup` started from a bare executable created **no window** (0 frames). An explicit AppKit `NSWindow` + `NSHostingView` inside a minimal `.app` bundle worked. The real app is a proper Xcode app target, so this only affects quick prototypes.

## Not covered
- 60 Hz displays and older Macs (M1/M2): the numbers suggest plenty of margin, but they were not measured.
- Text labels inside shapes. Text is much more expensive than filled paths, so labels should be limited to the largest blocks.
- GPU time was not measured separately. The fps results show it was not the bottleneck.
