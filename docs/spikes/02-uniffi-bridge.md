# Spike 2: UniFFI bridge (Rust → Swift)

**Verdict: pass**, with one design rule: hot data crosses the bridge as packed bytes, not as lists of records.

Code: [`spikes/ffi`](../../spikes/ffi) (Rust lib + a Swift 6 command-line harness). UniFFI 0.33.0, Swift 6.4, Xcode 27.1, library mode (`uniffi-bindgen generate --library`).

## What was tested
| Feature | Result |
|---|---|
| **Callback interface** (`#[uniffi::export(with_foreign)] trait ScanListener`) called from a Rust worker thread | Works. The Swift listener forwards into an `AsyncStream`; a `@MainActor` loop consumes it. |
| **Swift 6 strict concurrency** (`-swift-version 6`) | Compiles with **zero warnings** in the generated bindings and our code. The listener needs `@unchecked Sendable` (it only holds a continuation, which is thread-safe). |
| **Cancellation** (shared `AtomicBool` set from Swift) | Scan stopped 0.52 s after a cancel requested at 0.50 s. |
| **`async fn` export** | Bridged to Swift `async throws`. |
| **Error enum** (`uniffi::Error`) | Arrives as a typed Swift error (`NotFound(path:)`). |
| **Bulk results** | See below. |

## Bulk data cost (Apple M4, release builds, average of 60 calls)
| Payload | `Vec<Rect>` (UniFFI records) | `Vec<u8>` packed f32s (Swift `Data`) |
|---|---|---|
| 5,000 rectangles | 4.04 ms | **0.04 ms** |
| 50,000 rectangles | 40.7 ms | **0.39 ms** |

Records are serialized field by field, about 0.8 µs each. At 120 Hz a frame has 8.3 ms, so passing 5,000 records every frame is not workable, while packed bytes are about 100× cheaper.

**Design rules for M1/M2:**
1. Layout geometry and other large arrays cross as packed little-endian buffers (`Vec<u8>` → `Data`), read in Swift with `withUnsafeBytes`. Records are for small, typed data (settings, single items, errors).
2. Layout is computed in Rust **once per zoom or resize**, not per frame. Swift interpolates between two layouts during an animation.
3. Progress events should come from a timer in Rust (about every 100 ms) instead of being checked after each directory entry. The naive test walker sent only 152 updates in 108 s, because slow directories blocked the check. The real scanner (spike 1) should publish shared counters that a ticker thread reads.

## Not covered
- Packaging as an XCFramework inside an Xcode app project (an M1/M2 task; the command-line link step here is the same static library).
- Memory ownership of very large buffers (for example a full node tree) across the bridge. Planned approach: the tree stays in Rust, and Swift queries slices of it.
