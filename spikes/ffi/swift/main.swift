// Spike 2 Swift side: Rust progress callbacks -> AsyncStream -> main actor, cancel, async fn, bulk records.
import Foundation

enum Event: Sendable { case progress(UInt64, UInt64, String), done(UInt64, UInt64, Bool) }

final class StreamListener: ScanListener, @unchecked Sendable {
    let cont: AsyncStream<Event>.Continuation
    init(_ c: AsyncStream<Event>.Continuation) { cont = c }
    func onProgress(files: UInt64, bytes: UInt64, current: String) { cont.yield(.progress(files, bytes, current)) }
    func onDone(files: UInt64, bytes: UInt64, cancelled: Bool) { cont.yield(.done(files, bytes, cancelled)); cont.finish() }
}

@MainActor func run(path: String, cancelAfter: Double?) async {
    let (stream, cont) = AsyncStream<Event>.makeStream()
    let scan = Scan()
    let t0 = Date()
    scan.start(path: path, listener: StreamListener(cont))
    if let s = cancelAfter {
        Task { try? await Task.sleep(for: .seconds(s)); scan.cancel() }
    }
    var updates = 0
    for await e in stream {  // resumes on the main actor
        switch e {
        case .progress: updates += 1
        case let .done(f, b, c):
            print(String(format: "scan %@: files=%llu GB=%.2f cancelled=%@ ui_updates=%d in %.2fs main=%@",
                         path, f, Double(b) / 1e9, c ? "yes" : "no", updates, Date().timeIntervalSince(t0),
                         (pthread_main_np() == 1) ? "yes" : "no"))
        }
    }
}

@MainActor func main() async {
    let home = NSHomeDirectory()
    await run(path: home + "/Library", cancelAfter: nil)
    await run(path: home, cancelAfter: 0.5)

    do { print("async allocated_size(/bin/ls) =", try await allocatedSize(path: "/bin/ls")) } catch { print("err", error) }
    do { _ = try await allocatedSize(path: "/nope") } catch { print("async error bridged:", error) }

    for n: UInt32 in [5_000, 50_000] {
        let t = Date()
        var rects: [Rect] = []
        for _ in 0..<60 { rects = layout(n: n, width: 1600, height: 1000) }
        print(String(format: "layout n=%u: %.3f ms per call (avg of 60), last id=%u", n,
                     Date().timeIntervalSince(t) * 1000 / 60, rects.last!.id))
    }
    for n: UInt32 in [5_000, 50_000] {
        let t = Date()
        var count = 0
        for _ in 0..<60 {
            let d = layoutPacked(n: n, width: 1600, height: 1000)
            count = d.withUnsafeBytes { $0.bindMemory(to: Float.self).count / 4 }
        }
        print(String(format: "layout_packed n=%u: %.3f ms per call, rects=%d", n, Date().timeIntervalSince(t) * 1000 / 60, count))
    }
}
await main()
