//! Sunburst and treemap geometry for the current zoom root, shared by every UI.
//!
//! Coordinates are relative to the zoom root and use f64, so deep folders keep their precision.
//! - Sunburst: `x0..x1` is the angular share of the zoom root (0..1); `depth` is the ring (1 = innermost).
//! - Treemap: `rx, ry, rw, rh` is a nested squarified rectangle inside the unit square, laid out
//!   for the given aspect ratio (width / height) so blocks come out close to square on screen.
//!
//! Items smaller than `min_fraction` of the zoom root are merged into one "smaller items" shape
//! per folder, which keeps the shape count in the low thousands.

use crate::tree::{NodeId, Tree};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum ShapeKind {
    Node = 0,
    /// Several small items of the folder `id`, merged.
    Smaller = 1,
    /// Free space on the volume (only at the whole-disk root).
    Free = 2,
    /// Used space the scan could not attribute to folders (macOS, snapshots, unreadable).
    Hidden = 3,
}

#[derive(Clone, Copy, Debug)]
pub struct Shape {
    pub id: NodeId,
    pub kind: ShapeKind,
    pub depth: u8,
    pub cat: u8,
    pub bytes: u64,
    pub x0: f64,
    pub x1: f64,
    pub rx: f64,
    pub ry: f64,
    pub rw: f64,
    pub rh: f64,
}

pub struct Request {
    pub root: NodeId,
    pub rings: u8,
    pub min_fraction: f64,
    pub aspect: f64,
    /// Extra root-level segments, used only for the whole-disk view.
    pub free: u64,
    pub hidden: u64,
}

struct Item {
    id: NodeId,
    kind: ShapeKind,
    bytes: u64,
    cat: u8,
}

pub fn layout(tree: &Tree, cats: &[u8], req: &Request) -> Vec<Shape> {
    let mut out = Vec::new();
    let total = tree.node(req.root).total + req.free + req.hidden;
    if total == 0 {
        return out;
    }
    let aspect = req.aspect.clamp(0.2, 5.0);
    let ctx = Ctx {
        tree,
        cats,
        req,
        total: total as f64,
    };
    let rect = Rect {
        x: 0.0,
        y: 0.0,
        w: aspect,
        h: 1.0,
    };
    ctx.place(req.root, 0, 0.0, 1.0, rect, true, aspect, &mut out);
    out
}

#[derive(Clone, Copy)]
struct Rect {
    x: f64,
    y: f64,
    w: f64,
    h: f64,
}

struct Ctx<'a> {
    tree: &'a Tree,
    cats: &'a [u8],
    req: &'a Request,
    total: f64,
}

impl Ctx<'_> {
    fn items(&self, id: NodeId, root: bool) -> Vec<Item> {
        let min = (self.req.min_fraction * self.total) as u64;
        let mut items: Vec<Item> = Vec::new();
        let mut small = 0u64;
        let mut small_cats = [0u64; crate::category::COUNT];
        for c in self.tree.children(id) {
            let bytes = self.tree.node(c).total;
            if bytes == 0 {
                continue;
            }
            let cat = self.cats.get(c as usize).copied().unwrap_or(7);
            if bytes < min.max(1) {
                small += bytes;
                small_cats[cat as usize % crate::category::COUNT] += bytes;
            } else {
                items.push(Item {
                    id: c,
                    kind: ShapeKind::Node,
                    bytes,
                    cat,
                });
            }
        }
        items.sort_by(|a, b| b.bytes.cmp(&a.bytes).then(a.id.cmp(&b.id)));
        if small > 0 {
            let cat = (0..small_cats.len())
                .max_by_key(|&k| small_cats[k])
                .unwrap_or(7) as u8;
            items.push(Item {
                id,
                kind: ShapeKind::Smaller,
                bytes: small,
                cat,
            });
        }
        if root {
            for (kind, bytes) in [
                (ShapeKind::Hidden, self.req.hidden),
                (ShapeKind::Free, self.req.free),
            ] {
                if bytes > 0 {
                    items.push(Item {
                        id,
                        kind,
                        bytes,
                        cat: crate::category::Category::System as u8,
                    });
                }
            }
        }
        items
    }

    #[allow(clippy::too_many_arguments)]
    fn place(
        &self,
        id: NodeId,
        depth: u8,
        x0: f64,
        x1: f64,
        rect: Rect,
        root: bool,
        aspect: f64,
        out: &mut Vec<Shape>,
    ) {
        if depth >= self.req.rings {
            return;
        }
        let items = self.items(id, root);
        let sum: u64 = items.iter().map(|i| i.bytes).sum();
        if sum == 0 {
            return;
        }
        // Treemap: inset the parent so nesting stays visible, with a header strip for its label.
        let inner = if root {
            rect
        } else {
            let pad = rect.w.min(rect.h) * 0.016;
            let top = if depth == 0 {
                0.0
            } else {
                (rect.h * 0.06).min(0.012)
            };
            Rect {
                x: rect.x + pad,
                y: rect.y + pad + top,
                w: (rect.w - 2.0 * pad).max(0.0),
                h: (rect.h - 2.0 * pad - top).max(0.0),
            }
        };
        let rects = squarify(
            &items.iter().map(|i| i.bytes as f64).collect::<Vec<_>>(),
            inner,
        );
        // Sunburst spans are proportional to the parent's own total, so the free and hidden
        // segments at the root share the circle with the folders.
        let parent_bytes = if root {
            self.total
        } else {
            self.tree.node(id).total as f64
        };
        let mut x = x0;
        for (it, r) in items.iter().zip(rects) {
            let w = (x1 - x0) * it.bytes as f64 / parent_bytes.max(sum as f64);
            out.push(Shape {
                id: it.id,
                kind: it.kind,
                depth: depth + 1,
                cat: it.cat,
                bytes: it.bytes,
                x0: x,
                x1: x + w,
                rx: r.x / aspect,
                ry: r.y,
                rw: r.w / aspect,
                rh: r.h,
            });
            if it.kind == ShapeKind::Node && self.tree.children(it.id).len() > 0 {
                self.place(it.id, depth + 1, x, x + w, r, false, aspect, out);
            }
            x += w;
        }
    }
}

/// Squarified treemap (Bruls, Huizing, van Wijk). Returns one rectangle per value, in order.
fn squarify(values: &[f64], rect: Rect) -> Vec<Rect> {
    let total: f64 = values.iter().sum();
    let mut out = Vec::with_capacity(values.len());
    if total <= 0.0 || rect.w <= 0.0 || rect.h <= 0.0 {
        return values
            .iter()
            .map(|_| Rect {
                w: 0.0,
                h: 0.0,
                ..rect
            })
            .collect();
    }
    let scale = rect.w * rect.h / total;
    let areas: Vec<f64> = values.iter().map(|v| v * scale).collect();
    let mut r = rect;
    let mut i = 0;
    while i < areas.len() {
        let side = r.w.min(r.h);
        let mut j = i + 1;
        while j < areas.len() && worst(&areas[i..=j], side) <= worst(&areas[i..j], side) {
            j += 1;
        }
        let row = &areas[i..j];
        let s: f64 = row.iter().sum();
        if r.w >= r.h {
            let cw = if r.h > 0.0 { s / r.h } else { 0.0 };
            let mut y = r.y;
            for a in row {
                let ch = if cw > 0.0 { a / cw } else { 0.0 };
                out.push(Rect {
                    x: r.x,
                    y,
                    w: cw,
                    h: ch,
                });
                y += ch;
            }
            r = Rect {
                x: r.x + cw,
                w: (r.w - cw).max(0.0),
                ..r
            };
        } else {
            let ch = if r.w > 0.0 { s / r.w } else { 0.0 };
            let mut x = r.x;
            for a in row {
                let cw = if ch > 0.0 { a / ch } else { 0.0 };
                out.push(Rect {
                    x,
                    y: r.y,
                    w: cw,
                    h: ch,
                });
                x += cw;
            }
            r = Rect {
                y: r.y + ch,
                h: (r.h - ch).max(0.0),
                ..r
            };
        }
        i = j;
    }
    out
}

fn worst(row: &[f64], side: f64) -> f64 {
    let s: f64 = row.iter().sum();
    let (mut mx, mut mn) = (0f64, f64::INFINITY);
    for &a in row {
        mx = mx.max(a);
        mn = mn.min(a);
    }
    if s <= 0.0 || mn <= 0.0 {
        return f64::INFINITY;
    }
    (side * side * mx / (s * s)).max(s * s / (side * side * mn))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tree::{Entry, Kind, ROOT};

    /// Builds a random tree with a small linear congruential generator (no extra dependencies).
    fn random_tree(seed: u64) -> Tree {
        let mut s = seed;
        let mut rnd = move |n: u64| {
            s = s
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            (s >> 33) % n
        };
        let mut t = Tree::new("/r".into(), 0, 0);
        let mut dirs = vec![(ROOT, 0u8)];
        let names: Vec<String> = (0..40).map(|i| format!("n{i}")).collect();
        while let Some((id, depth)) = dirs.pop() {
            let k = 1 + rnd(8) as usize;
            let entries: Vec<Entry> = (0..k)
                .map(|i| {
                    let is_dir = depth < 4 && rnd(3) == 0;
                    Entry {
                        name: names[i].as_bytes(),
                        kind: if is_dir { Kind::Dir } else { Kind::File },
                        flags: 0,
                        alloc: if is_dir {
                            0
                        } else {
                            {
                                let bits = 4 + rnd(20);
                                1 + rnd(1 << bits)
                            }
                        },
                        mtime: 0,
                    }
                })
                .collect();
            let kinds: Vec<Kind> = entries.iter().map(|e| e.kind).collect();
            let first = t.push_children(id, &entries);
            for (i, k) in kinds.into_iter().enumerate() {
                if k == Kind::Dir {
                    dirs.push((first + i as NodeId, depth + 1));
                }
            }
        }
        t.compute_totals();
        t
    }

    fn check(shapes: &[Shape], tree: &Tree, req: &Request) {
        let eps = 1e-9;
        let total = (tree.node(req.root).total + req.free + req.hidden) as f64;
        let ring1: f64 = shapes
            .iter()
            .filter(|s| s.depth == 1)
            .map(|s| s.x1 - s.x0)
            .sum();
        assert!(
            (ring1 - 1.0).abs() < 1e-9,
            "first ring covers the circle: {ring1}"
        );
        let area1: f64 = shapes
            .iter()
            .filter(|s| s.depth == 1)
            .map(|s| s.rw * s.rh)
            .sum();
        assert!(
            (area1 - 1.0).abs() < 1e-6,
            "first level fills the square: {area1}"
        );
        for s in shapes {
            assert!(s.x0 >= -eps && s.x1 <= 1.0 + eps && s.x0 <= s.x1 + eps);
            assert!(
                s.rx >= -eps
                    && s.ry >= -eps
                    && s.rx + s.rw <= 1.0 + 1e-6
                    && s.ry + s.rh <= 1.0 + 1e-6
            );
            let share = (s.x1 - s.x0) * total;
            if s.depth == 1 {
                assert!(
                    (share - s.bytes as f64).abs() <= 1e-6 * total,
                    "span is proportional to bytes"
                );
            }
        }
        // Siblings never overlap, and children stay inside their parent.
        for (i, a) in shapes.iter().enumerate() {
            for b in &shapes[i + 1..] {
                if a.depth == b.depth {
                    let ox = (a.rx + a.rw).min(b.rx + b.rw) - a.rx.max(b.rx);
                    let oy = (a.ry + a.rh).min(b.ry + b.rh) - a.ry.max(b.ry);
                    assert!(ox <= 1e-9 || oy <= 1e-9, "treemap overlap");
                    assert!(a.x1 <= b.x0 + eps || b.x1 <= a.x0 + eps, "sunburst overlap");
                }
            }
        }
    }

    #[test]
    fn layout_invariants_hold_on_random_trees() {
        for seed in 1..60 {
            let t = random_tree(seed);
            let cats = vec![7u8; t.len()];
            for (free, hidden) in [(0, 0), (t.node(ROOT).total / 2, t.node(ROOT).total / 5)] {
                let req = Request {
                    root: ROOT,
                    rings: 4,
                    min_fraction: 0.002,
                    aspect: 1.6,
                    free,
                    hidden,
                };
                let shapes = layout(&t, &cats, &req);
                check(&shapes, &t, &req);
            }
        }
    }

    #[test]
    fn merges_small_items_and_marks_extras() {
        let mut t = Tree::new("/r".into(), 0, 0);
        let e = |n: &'static str, a| Entry {
            name: n.as_bytes(),
            kind: Kind::File,
            flags: 0,
            alloc: a,
            mtime: 0,
        };
        t.push_children(ROOT, &[e("big", 1000), e("a", 1), e("b", 1)]);
        t.compute_totals();
        let req = Request {
            root: ROOT,
            rings: 4,
            min_fraction: 0.01,
            aspect: 1.0,
            free: 500,
            hidden: 100,
        };
        let s = layout(&t, &[7; 4], &req);
        let kinds: Vec<ShapeKind> = s.iter().map(|s| s.kind).collect();
        assert_eq!(
            kinds,
            [
                ShapeKind::Node,
                ShapeKind::Smaller,
                ShapeKind::Hidden,
                ShapeKind::Free
            ]
        );
        assert_eq!(s[1].bytes, 2);
    }
}
