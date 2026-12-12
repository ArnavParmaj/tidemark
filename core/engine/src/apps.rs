//! App uninstaller matching: an app's leftovers in `~/Library` by exact bundle ID, leftovers of
//! apps that are gone (orphans), sizes, and which apps Homebrew installed. Reading apps'
//! `Info.plist` and Spotlight dates happens in the app; this module only matches paths.

use serde::Deserialize;
use std::collections::HashSet;
use std::fs;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

/// Folders in `~/Library` whose entries are named exactly by bundle ID.
const BY_ID: &[&str] = &[
    "Caches",
    "Containers",
    "HTTPStorages",
    "WebKit",
    "Application Scripts",
    "Logs",
    "Application Support",
];

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Leftover {
    pub path: PathBuf,
    /// Where it lives, for the UI: "Caches", "Preferences", …
    pub kind: String,
    /// Matched by app name, not bundle ID: it may be shared with another app.
    pub maybe_shared: bool,
}

/// Every leftover of the app with `bundle_id`, by exact identifiers only. `app_name` (the
/// bundle's name, e.g. "Cork") also matches `Application Support/<name>`, flagged as maybe shared.
/// Links are never offered: they could point anywhere.
pub fn leftovers(home: &Path, bundle_id: &str, app_name: Option<&str>) -> Vec<Leftover> {
    if !looks_like_id(bundle_id) {
        return Vec::new();
    }
    let lib = home.join("Library");
    let mut out = Vec::new();
    let mut add = |path: PathBuf, kind: &str, maybe_shared: bool| {
        if fs::symlink_metadata(&path).is_ok_and(|m| !m.file_type().is_symlink()) {
            out.push(Leftover {
                path,
                kind: kind.into(),
                maybe_shared,
            });
        }
    };
    for dir in BY_ID {
        add(lib.join(dir).join(bundle_id), dir, false);
    }
    add(
        lib.join("Saved Application State")
            .join(format!("{bundle_id}.savedState")),
        "Saved Application State",
        false,
    );
    add(
        lib.join("Preferences").join(format!("{bundle_id}.plist")),
        "Preferences",
        false,
    );
    add(
        lib.join("LaunchAgents").join(format!("{bundle_id}.plist")),
        "LaunchAgents",
        false,
    );
    // Group containers are named "<team or group>.<id>"; only an exact ".<id>" suffix counts.
    let suffix = format!(".{bundle_id}");
    if let Ok(entries) = fs::read_dir(lib.join("Group Containers")) {
        let mut names: Vec<String> = entries
            .filter_map(|e| e.ok()?.file_name().into_string().ok())
            .filter(|n| n.ends_with(&suffix))
            .collect();
        names.sort();
        for n in names {
            add(
                lib.join("Group Containers").join(n),
                "Group Containers",
                false,
            );
        }
    }
    let name = app_name.filter(|n| {
        !n.is_empty() && !n.contains('/') && *n != "." && *n != ".." && *n != bundle_id
    });
    if let Some(name) = name {
        add(
            lib.join("Application Support").join(name),
            "Application Support",
            true,
        );
    }
    out
}

/// Reverse-DNS shape: letters, digits, `-` and `_` in at least three dot-separated parts.
fn looks_like_id(s: &str) -> bool {
    let parts: Vec<&str> = s.split('.').collect();
    parts.len() >= 3
        && parts.iter().all(|p| {
            !p.is_empty()
                && p.chars()
                    .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
        })
}

/// Bundle IDs in `~/Library` that belong to no installed app, with their leftovers. `installed`
/// must hold every app on the Mac and every bundle nested in one (extensions, helpers, XPC
/// services), lowercased: their data uses their own IDs. Apple's IDs are never offered, nor are
/// group containers (named by group, not by app).
pub fn orphans(home: &Path, installed: &HashSet<String>) -> Vec<(String, Vec<Leftover>)> {
    let lib = home.join("Library");
    let mut ids: HashSet<String> = HashSet::new();
    let mut collect = |dir: &str, strip: &str| {
        if let Ok(entries) = fs::read_dir(lib.join(dir)) {
            for e in entries.filter_map(|e| e.ok()) {
                if let Some(id) = e.file_name().to_str().and_then(|n| n.strip_suffix(strip)) {
                    ids.insert(id.to_string());
                }
            }
        }
    };
    for dir in BY_ID {
        collect(dir, "");
    }
    collect("Saved Application State", ".savedState");
    collect("Preferences", ".plist");
    let mut out: Vec<(String, Vec<Leftover>)> = ids
        .into_iter()
        .filter(|id| looks_like_id(id))
        .filter(|id| {
            let l = id.to_lowercase();
            !l.starts_with("com.apple.")
                && !l.starts_with("io.github.arnavparmaj.tidemark")
                && !installed.contains(&l)
        })
        .map(|id| {
            let found = leftovers(home, &id, None)
                .into_iter()
                .filter(|l| l.kind != "Group Containers" && l.kind != "LaunchAgents")
                .collect();
            (id, found)
        })
        .filter(|(_, l): &(String, Vec<Leftover>)| !l.is_empty())
        .collect();
    out.sort_by(|a, b| a.0.cmp(&b.0));
    out
}

/// Bytes allocated on disk by `path` and everything in it. Never follows links or leaves the
/// item's volume; unreadable parts count as zero.
pub fn alloc_size(path: &Path) -> u64 {
    fn walk(p: &Path, dev: u64, seen: &mut HashSet<(u64, u64)>) -> u64 {
        let Ok(m) = fs::symlink_metadata(p) else {
            return 0;
        };
        if m.dev() != dev || (m.nlink() > 1 && !m.is_dir() && !seen.insert((m.dev(), m.ino()))) {
            return 0;
        }
        let own = m.blocks() * 512;
        if !m.is_dir() {
            return own;
        }
        own + fs::read_dir(p)
            .map(|es| {
                es.filter_map(|e| e.ok())
                    .map(|e| walk(&e.path(), dev, seen))
                    .sum()
            })
            .unwrap_or(0)
    }
    fs::symlink_metadata(path).map_or(0, |m| walk(path, m.dev(), &mut HashSet::new()))
}

/// Apps Homebrew installed: (app path, cask token), from `brew info --cask --json=v2
/// --installed`. Only `app` artifacts with an exact target path count; casks without an app
/// (command line tools, installer packages) are left out.
pub fn brew_casks(json: &str) -> Vec<(PathBuf, String)> {
    #[derive(Deserialize)]
    struct Info {
        casks: Vec<Cask>,
    }
    #[derive(Deserialize)]
    struct Cask {
        token: String,
        #[serde(default)]
        artifacts: Vec<serde_json::Value>,
    }
    let Ok(info) = serde_json::from_str::<Info>(json) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for c in info.casks {
        for a in &c.artifacts {
            if a.get("app").is_some()
                && let Some(t) = a
                    .get("target")
                    .and_then(|t| t.as_str())
                    .filter(|t| t.starts_with('/'))
            {
                out.push((PathBuf::from(t), c.token.clone()));
            }
        }
    }
    out
}

/// Runs `brew info` for the installed casks; empty if Homebrew isn't installed.
pub fn find_brew_casks(home: &Path) -> Vec<(PathBuf, String)> {
    let Some(brew) = crate::cleanup::find_tool("brew", home) else {
        return Vec::new();
    };
    std::process::Command::new(brew)
        .args(["info", "--cask", "--json=v2", "--installed"])
        .env("HOMEBREW_NO_AUTO_UPDATE", "1")
        .stdin(std::process::Stdio::null())
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| brew_casks(&String::from_utf8_lossy(&o.stdout)))
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn touch(p: &Path) {
        fs::create_dir_all(p.parent().unwrap()).unwrap();
        fs::write(p, vec![0u8; 5000]).unwrap();
    }

    fn home() -> tempfile::TempDir {
        let t = tempfile::tempdir().unwrap();
        let l = t.path().join("Library");
        for p in [
            "Caches/com.example.app/x",
            "Containers/com.example.app/Data/x",
            "Containers/com.example.app.share-ext/Data/x",
            "Application Support/com.example.app/x",
            "Application Support/Example/x",
            "Application Support/com.example.apple/x",
            "Saved Application State/com.example.app.savedState/x",
            "Group Containers/ABCDE12345.com.example.app/x",
            "Group Containers/group.com.example.app.shared/x",
            "Caches/com.apple.Safari/x",
            "Caches/com.gone.tool/x",
            "Containers/com.gone.tool/Data/x",
            "Caches/not-an-id/x",
        ] {
            touch(&l.join(p));
        }
        touch(&l.join("Preferences/com.example.app.plist"));
        touch(&l.join("Preferences/com.gone.tool.plist"));
        touch(&l.join("Preferences/.GlobalPreferences.plist"));
        fs::create_dir_all(l.join("Logs")).unwrap();
        std::os::unix::fs::symlink(t.path(), l.join("Logs/com.example.app")).unwrap();
        t
    }

    #[test]
    fn leftovers_by_exact_id() {
        let t = home();
        let got: Vec<String> = leftovers(t.path(), "com.example.app", Some("Example"))
            .iter()
            .map(|l| {
                let rel = l
                    .path
                    .strip_prefix(t.path().join("Library"))
                    .unwrap()
                    .display()
                    .to_string();
                if l.maybe_shared {
                    format!("{rel} (shared?)")
                } else {
                    rel
                }
            })
            .collect();
        assert_eq!(
            got,
            [
                "Caches/com.example.app",
                "Containers/com.example.app",
                "Application Support/com.example.app",
                "Saved Application State/com.example.app.savedState",
                "Preferences/com.example.app.plist",
                "Group Containers/ABCDE12345.com.example.app",
                "Application Support/Example (shared?)",
            ]
        );
        // Not: the extension's container, a similar ID, another group, the link in Logs.
        assert!(leftovers(t.path(), "../etc", None).is_empty());
    }

    #[test]
    fn orphans_skip_installed_extensions_and_apple() {
        let t = home();
        let installed: HashSet<String> = ["com.example.app", "com.example.app.share-ext"]
            .map(String::from)
            .into();
        let got: Vec<(String, usize)> = orphans(t.path(), &installed)
            .into_iter()
            .map(|(id, l)| (id, l.len()))
            .collect();
        // com.example.apple has only Application Support; com.gone.tool has three leftovers.
        assert_eq!(
            got,
            [("com.example.apple".into(), 1), ("com.gone.tool".into(), 3)]
        );
    }

    #[test]
    fn sizes_and_brew() {
        let t = home();
        let c = t.path().join("Library/Containers/com.example.app");
        assert!(alloc_size(&c) >= 5000);
        assert_eq!(alloc_size(&t.path().join("nope")), 0);
        let json = r#"{"formulae":[],"casks":[
            {"token":"cork","artifacts":[{"uninstall":[]},{"app":["Cork.app"],"target":"/Applications/Cork.app"}]},
            {"token":"claude-code","artifacts":[{"binary":["claude"]}]},
            {"token":"odd","artifacts":[{"app":["X.app"],"target":"relative/X.app"}]}]}"#;
        assert_eq!(
            brew_casks(json),
            [(PathBuf::from("/Applications/Cork.app"), "cork".to_string())]
        );
        assert!(brew_casks("not json").is_empty());
    }
}
