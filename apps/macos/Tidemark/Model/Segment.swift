import Foundation

/// One sunburst/treemap segment from the engine's packed layout (see `Scanner.layout` in core/ffi).
struct Segment: Sendable {
    enum Kind: UInt8, Sendable { case node = 0, smaller = 1, free = 2, hidden = 3 }

    var id: UInt32
    var kind: Kind
    var depth: Int
    var category: DiskCategory
    var bytes: UInt64
    var x0: Double, x1: Double
    var rx: Double, ry: Double, rw: Double, rh: Double

    /// Stable identity across layouts (a folder and its "smaller items" share an id).
    var key: UInt64 { UInt64(id) << 8 | UInt64(kind.rawValue) }

    static func decode(_ data: Data) -> [Segment] {
        let stride = Int(shapeStride())
        guard stride == 64 else { return [] }
        var out: [Segment] = []
        out.reserveCapacity(data.count / stride)
        data.withUnsafeBytes { raw in
            var o = 0
            func u32() -> UInt32 { defer { o += 4 }; return raw.loadUnaligned(fromByteOffset: o, as: UInt32.self).littleEndian }
            func u64() -> UInt64 { defer { o += 8 }; return raw.loadUnaligned(fromByteOffset: o, as: UInt64.self).littleEndian }
            func f64() -> Double { Double(bitPattern: u64()) }
            while o + stride <= raw.count {
                let id = u32()
                let kind = Kind(rawValue: raw[o]) ?? .node
                let depth = Int(raw[o + 1])
                let cat = DiskCategory(raw[o + 2])
                o += 4
                let bytes = u64()
                out.append(Segment(
                    id: id, kind: kind, depth: depth, category: cat, bytes: bytes,
                    x0: f64(), x1: f64(), rx: f64(), ry: f64(), rw: f64(), rh: f64()))
            }
        }
        return out
    }
}
