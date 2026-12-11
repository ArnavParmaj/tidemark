//! Built-in path map (M2): which category each node belongs to. The M3 rules refine it.
//!
//! A few well-known folders are mapped; everything below a mapped folder inherits its category.
//! Container folders such as `/`, `/Users` and the home folder are "mixed": they take the
//! category holding most of their bytes, which is only computed for those few containers.

use crate::tree::{NodeId, ROOT, Tree};
use std::collections::HashMap;
use std::path::Path;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Category {
    Apps = 0,
    Developer = 1,
    Media = 2,
    Documents = 3,
    Caches = 4,
    ICloud = 5,
    System = 6,
    Other = 7,
}
pub const COUNT: usize = 8;

const UNSET: u8 = 255;
const MIXED: u8 = 254;

enum Rule {
    Is(Category),
    Mixed,
}

/// Prefix macOS adds to paths on the Data volume; users know them without it.
const DATA_VOLUME: &str = "/System/Volumes/Data";

/// The path as users see it: `/System/Volumes/Data/Users/x` becomes `/Users/x`.
pub fn user_facing(p: &Path) -> String {
    let s = p.to_string_lossy();
    match s.strip_prefix(DATA_VOLUME) {
        Some("") => "/".into(),
        Some(rest) if rest.starts_with('/') => rest.into(),
        _ => s.into_owned(),
    }
}

/// Developer tool folders that live directly in the home folder.
const DEV_DOTDIRS: &[&str] = &[
    ".cargo",
    ".rustup",
    ".npm",
    ".pnpm-store",
    ".yarn",
    ".bun",
    ".deno",
    ".gradle",
    ".m2",
    ".android",
    ".cache",
    ".ollama",
    ".docker",
    ".pub-cache",
    ".conda",
    ".pyenv",
    ".nvm",
    ".cocoapods",
    ".swiftpm",
    ".expo",
    ".vscode",
    ".cursor",
];

fn rule(path: &str) -> Option<Rule> {
    use Category::*;
    use Rule::*;
    let parts: Vec<&str> = path.split('/').filter(|s| !s.is_empty()).collect();
    Some(match parts.as_slice() {
        [] | ["Users"] | ["Users", _] | ["Library"] | ["private"] | ["private", "var"] => Mixed,
        ["Users", _, home @ ..] => return home_rule(home),
        ["Applications"] => Is(Apps),
        ["Library", "Caches"] | ["private", "var", "folders"] => Is(Caches),
        ["Library", "Developer"] | ["opt"] | ["usr"] => Is(Developer),
        ["Library", _] | ["private", ..] | ["System"] | ["cores"] => Is(System),
        _ => return None,
    })
}

fn home_rule(rest: &[&str]) -> Option<Rule> {
    use Category::*;
    use Rule::*;
    Some(match rest {
        ["Library"] => Mixed,
        ["Applications"] => Is(Apps),
        ["Library", "Caches"] => Is(Caches),
        ["Library", "Developer"] => Is(Developer),
        ["Library", "Mobile Documents"] => Is(ICloud),
        ["Library", "Mail"] => Is(Documents),
        ["Library", "Messages"] | ["Movies"] | ["Music"] | ["Pictures"] => Is(Media),
        ["Library", "Logs"] => Is(System),
        ["Documents"] | ["Desktop"] | ["Downloads"] => Is(Documents),
        [d] if DEV_DOTDIRS.contains(d) => Is(Developer),
        _ => return None,
    })
}

pub struct Categories {
    /// Category of every node (mixed containers get their largest category).
    pub of: Vec<u8>,
    /// Bytes per category under the root.
    pub totals: [u64; COUNT],
}

pub fn categorize(tree: &Tree) -> Categories {
    let n = tree.len();
    let mut of = vec![UNSET; n];
    // 1. Apply the path map from the root down, only through mixed containers.
    let mut stack = vec![(ROOT, user_facing(tree.root_path()))];
    while let Some((id, path)) = stack.pop() {
        match rule(&path) {
            Some(Rule::Is(c)) => of[id as usize] = c as u8,
            Some(Rule::Mixed) => {
                of[id as usize] = MIXED;
                for c in tree.children(id) {
                    let name = tree.name(c).to_string_lossy();
                    let child = if path.ends_with('/') {
                        format!("{path}{name}")
                    } else {
                        format!("{path}/{name}")
                    };
                    stack.push((c, child));
                }
            }
            None => {}
        }
    }
    // 2. Inherit downwards (children always come after their parent).
    if of[0] == UNSET {
        of[0] = Category::Other as u8;
    }
    for i in 1..n {
        if of[i] == UNSET {
            let p = of[tree.node(i as NodeId).parent as usize];
            of[i] = if p == MIXED { Category::Other as u8 } else { p };
        }
    }
    // 3. Byte mix for the mixed containers only, children before parents.
    let mut mix: HashMap<NodeId, [u64; COUNT]> = HashMap::new();
    for i in (1..n).rev() {
        let parent = tree.node(i as NodeId).parent;
        if of[parent as usize] != MIXED {
            continue;
        }
        let add = if of[i] == MIXED {
            mix.get(&(i as NodeId)).copied().unwrap_or_default()
        } else {
            let mut a = [0; COUNT];
            a[of[i] as usize] = tree.node(i as NodeId).total;
            a
        };
        let m = mix.entry(parent).or_default();
        for k in 0..COUNT {
            m[k] += add[k];
        }
    }
    let totals = if of[0] == MIXED {
        mix.get(&ROOT).copied().unwrap_or_default()
    } else {
        let mut t = [0; COUNT];
        t[of[0] as usize] = tree.node(ROOT).total;
        t
    };
    for (id, m) in mix {
        let best = (0..COUNT).max_by_key(|&k| m[k]).unwrap_or(7);
        of[id as usize] = best as u8;
    }
    for c in of.iter_mut() {
        if *c == MIXED {
            *c = Category::Other as u8; // an empty container
        }
    }
    Categories { of, totals }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tree::{Entry, Kind};

    fn dir(name: &str, alloc: u64) -> Entry<'_> {
        Entry {
            name: name.as_bytes(),
            kind: Kind::Dir,
            flags: 0,
            alloc,
            mtime: 0,
        }
    }

    #[test]
    fn maps_known_folders_and_resolves_containers() {
        let mut t = Tree::new("/System/Volumes/Data".into(), 0, 0);
        let first = t.push_children(ROOT, &[dir("Users", 0), dir("Applications", 50)]);
        let users = first;
        let me = t.push_children(users, &[dir("me", 0)]);
        let h = t.push_children(
            me,
            &[dir("Movies", 0), dir(".cargo", 30), dir("Projects", 5)],
        );
        t.push_children(h, &[dir("clip.mov", 100)]);
        t.compute_totals();
        let c = categorize(&t);
        let cat = |id: NodeId| c.of[id as usize];
        assert_eq!(cat(first + 1), Category::Apps as u8);
        assert_eq!(cat(h), Category::Media as u8);
        assert_eq!(
            cat(h + 3),
            Category::Media as u8,
            "inherited by the file inside Movies"
        );
        assert_eq!(cat(h + 1), Category::Developer as u8);
        assert_eq!(cat(h + 2), Category::Other as u8, "unmapped folder in home");
        assert_eq!(
            cat(me),
            Category::Media as u8,
            "home takes its largest category"
        );
        assert_eq!(c.totals[Category::Media as usize], 100);
        assert_eq!(c.totals[Category::Apps as usize], 50);
        assert_eq!(c.totals.iter().sum::<u64>(), t.node(ROOT).total);
        assert_eq!(user_facing(&t.path(h)), "/Users/me/Movies");
    }
}
