//! Cleanup rules: TOML data in `rules/`, parsed into typed structs, checked by a safety lint,
//! and matched against the disk. Parsing with `deny_unknown_fields` is the schema: a typo fails.

use serde::Deserialize;
use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Rule {
    pub id: String,
    pub name: String,
    pub category: RuleCategory,
    pub tier: u8,
    /// Globs starting with `~/` or `/Applications/`. `*` matches within one folder name;
    /// `{a,b}` lists alternatives. Use either `paths` or `find`.
    #[serde(default)]
    pub paths: Vec<String>,
    pub find: Option<Find>,
    pub method: Method,
    /// Bundle IDs that must not be running when this rule acts.
    #[serde(default)]
    pub requires_not_running: Vec<String>,
    /// What it is, in plain language.
    pub explain: String,
    /// How to get it back. Required from tier 2 up.
    pub rebuild: Option<String>,
    pub docs: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum RuleCategory {
    Caches,
    Developer,
    Projects,
    Apps,
    Data,
}

/// Folders found anywhere under the user's own folders. Skipped: `~/Library`, `~/Applications`,
/// hidden folders directly in `~` (tool and editor data such as `~/.vscode/extensions`, `~/.nvm`)
/// app bundles and any folder holding a `.tidemark-ignore` file (Tidemark's own test fixtures
/// use one). Nested matches inside a matched folder are never listed separately.
#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Find {
    /// Folder names to look for.
    pub dir_names: Vec<String>,
    /// At least one must exist next to the folder (relative paths from its parent).
    #[serde(default)]
    pub sibling: Vec<String>,
    /// Must exist inside the folder.
    pub inside: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(untagged)]
pub enum Method {
    Simple(Simple),
    Command(Command),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Simple {
    Trash,
}

/// A tool's own clean command: fixed arguments, run without a shell.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Command {
    pub command: Vec<String>,
    /// Used when the tool is not installed.
    pub fallback: Option<Simple>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct File {
    rule: Vec<Rule>,
}

/// Parses one rules file.
pub fn parse(toml_text: &str) -> Result<Vec<Rule>, String> {
    toml::from_str::<File>(toml_text)
        .map(|f| f.rule)
        .map_err(|e| e.to_string())
}

/// Loads every `*.toml` file in `dir` (not recursive), sorted by file name.
pub fn load_dir(dir: &Path) -> Result<Vec<Rule>, String> {
    let mut files: Vec<PathBuf> = fs::read_dir(dir)
        .map_err(|e| format!("{}: {e}", dir.display()))?
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.extension().is_some_and(|x| x == "toml"))
        .collect();
    files.sort();
    let mut rules = Vec::new();
    for f in files {
        let text = fs::read_to_string(&f).map_err(|e| format!("{}: {e}", f.display()))?;
        rules.extend(parse(&text).map_err(|e| format!("{}: {e}", f.display()))?);
    }
    Ok(rules)
}

// MARK: Safety lint

/// Executables a rule may run. Never a shell.
pub const ALLOWED_COMMANDS: &[&str] = &[
    "uv", "pip", "pip3", "npm", "bun", "pnpm", "yarn", "brew", "pod", "xcrun", "docker", "ollama",
];

/// Folders too broad to target, or to put a wildcard right under (relative to `~`).
const BROAD: &[&str] = &[
    "Library/Caches",
    "Library/Application Support",
    "Library/Containers",
    "Library/Group Containers",
    "Library/Preferences",
    "Library/Developer",
    "Library/Mobile Documents",
];

/// Every problem in `rules`, one line each. Empty means all rules pass.
pub fn lint(rules: &[Rule]) -> Vec<String> {
    let mut errors = Vec::new();
    let mut ids = HashSet::new();
    for r in rules {
        let mut err = |m: String| errors.push(format!("{}: {m}", r.id));
        if !valid_id(&r.id) {
            err("id must look like `area.name` (lowercase letters, digits, - and .)".into());
        }
        if !ids.insert(r.id.as_str()) {
            err("duplicate id".into());
        }
        if !(1..=4).contains(&r.tier) {
            err(format!("tier {} is not 1 to 4", r.tier));
        }
        if r.explain.trim().is_empty() {
            err("explain is empty".into());
        }
        if r.tier >= 2 && r.rebuild.as_deref().is_none_or(|s| s.trim().is_empty()) {
            err("tier 2 and up must say how to get it back (rebuild)".into());
        }
        match (r.paths.is_empty(), &r.find) {
            (true, None) => err("needs paths or find".into()),
            (false, Some(_)) => err("use paths or find, not both".into()),
            _ => {}
        }
        for p in &r.paths {
            for e in expand_braces(p) {
                if let Err(m) = check_path(&e) {
                    err(format!("{p}: {m}"));
                } else if r.tier == 1 && !e.split('/').any(|s| s.to_lowercase().contains("cache")) {
                    err(format!("{p}: tier 1 may only target cache folders"));
                }
            }
        }
        if let Some(f) = &r.find {
            if r.tier == 1 {
                err("tier 1 may not use find".into());
            }
            if f.dir_names.is_empty() {
                err("find.dir_names is empty".into());
            }
            let named = f.dir_names.iter().map(|v| ("dir_names", v));
            let markers = f.sibling.iter().map(|v| ("sibling", v));
            for (what, v) in named
                .chain(markers)
                .chain(f.inside.iter().map(|v| ("inside", v)))
            {
                if v.is_empty()
                    || v.contains('*')
                    || v.starts_with('/')
                    || v.split('/').any(|s| s == ".." || s.is_empty())
                    || (what == "dir_names" && v.contains('/'))
                {
                    err(format!("find.{what} `{v}` must be a plain relative name"));
                }
            }
        }
        if let Method::Command(c) = &r.method {
            match c.command.first() {
                None => err("command is empty".into()),
                Some(exe) if !ALLOWED_COMMANDS.contains(&exe.as_str()) => {
                    err(format!("command `{exe}` is not on the allowlist"))
                }
                _ => {}
            }
        }
    }
    errors
}

fn valid_id(id: &str) -> bool {
    let ok = |s: &str| {
        !s.is_empty()
            && s.chars()
                .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
    };
    let mut parts = id.split('.');
    parts.clone().count() >= 2 && parts.all(ok)
}

/// One brace-expanded pattern: allowed root, no `..`, and no wildcard or target that is too broad.
fn check_path(p: &str) -> Result<(), String> {
    let rest = if let Some(r) = p.strip_prefix("~/") {
        r
    } else if let Some(r) = p.strip_prefix("/Applications/") {
        r
    } else {
        return Err("must start with ~/ or /Applications/".into());
    };
    let segs: Vec<&str> = rest.split('/').collect();
    if segs.iter().any(|s| s.is_empty() || *s == "." || *s == "..") {
        return Err("empty, . or .. folder name".into());
    }
    if p.contains("**") || p.contains('?') || p.contains('[') {
        return Err("only * and {a,b} are supported".into());
    }
    let literal = segs.iter().take_while(|s| !s.contains('*')).count();
    if p.starts_with("~/") {
        if literal < 2 {
            return Err("too broad: needs at least two fixed folders under ~".into());
        }
        let prefix = segs[..literal].join("/");
        if literal < segs.len() && BROAD.contains(&prefix.as_str()) {
            return Err(format!("too broad: wildcard directly under ~/{prefix}"));
        }
        if literal == segs.len() && BROAD.contains(&prefix.as_str()) {
            return Err(format!("too broad: targets ~/{prefix} itself"));
        }
    } else if literal < 1 {
        return Err("too broad: wildcard directly under /Applications".into());
    }
    Ok(())
}

/// `a{b,c}d{e,f}` → `abde`, `abdf`, `acde`, `acdf`. No nesting.
pub fn expand_braces(p: &str) -> Vec<String> {
    let (Some(open), Some(close)) = (p.find('{'), p.find('}')) else {
        return vec![p.to_string()];
    };
    if close < open {
        return vec![p.to_string()];
    }
    let (head, alts, tail) = (&p[..open], &p[open + 1..close], &p[close + 1..]);
    alts.split(',')
        .flat_map(|a| expand_braces(&format!("{head}{a}{tail}")))
        .collect()
}

// MARK: Matching

/// Where `~` and `/` point. Tests use a fixture folder for both.
pub struct Roots<'a> {
    pub home: &'a Path,
    pub root: &'a Path,
}

/// Existing items the rule targets, sorted. Never follows symlinks: a symlink is not matched
/// and not descended into (fail closed).
pub fn matches(rule: &Rule, roots: &Roots) -> Vec<PathBuf> {
    let mut out = Vec::new();
    for p in &rule.paths {
        for e in expand_braces(p) {
            let (base, rest) = match e.strip_prefix("~/") {
                Some(r) => (roots.home.to_path_buf(), r.to_string()),
                None => (
                    roots.root.to_path_buf(),
                    e.trim_start_matches('/').to_string(),
                ),
            };
            glob(&base, &rest.split('/').collect::<Vec<_>>(), &mut out);
        }
    }
    if let Some(f) = &rule.find {
        find(roots.home, f, true, &mut out);
    }
    out.sort();
    out.dedup();
    out
}

fn is_symlink(p: &Path) -> bool {
    fs::symlink_metadata(p)
        .map(|m| m.file_type().is_symlink())
        .unwrap_or(true)
}

fn real_dir(p: &Path) -> bool {
    fs::symlink_metadata(p).is_ok_and(|m| m.is_dir())
}

fn glob(dir: &Path, segs: &[&str], out: &mut Vec<PathBuf>) {
    let Some((seg, rest)) = segs.split_first() else {
        return;
    };
    let candidates: Vec<PathBuf> = if seg.contains('*') {
        let Ok(entries) = fs::read_dir(dir) else {
            return;
        };
        entries
            .filter_map(|e| e.ok())
            .filter(|e| wildcard(seg, &e.file_name().to_string_lossy()))
            .map(|e| e.path())
            .collect()
    } else {
        vec![dir.join(seg)]
    };
    for c in candidates {
        if is_symlink(&c) {
            continue;
        }
        if rest.is_empty() {
            out.push(c);
        } else if real_dir(&c) {
            glob(&c, rest, out);
        }
    }
}

/// `*` matches any run of characters within one name. Hidden names need a pattern starting with `.`.
fn wildcard(pattern: &str, name: &str) -> bool {
    if name.starts_with('.') && !pattern.starts_with('.') {
        return false;
    }
    let parts: Vec<&str> = pattern.split('*').collect();
    let (first, last) = (parts[0], parts[parts.len() - 1]);
    if !name.starts_with(first) || name.len() < first.len() + last.len() || !name.ends_with(last) {
        return false;
    }
    let mut at = first.len();
    let end = name.len() - last.len();
    for mid in &parts[1..parts.len() - 1] {
        match name[at..end].find(mid) {
            Some(i) => at += i + mid.len(),
            None => return false,
        }
    }
    true
}

fn find(dir: &Path, f: &Find, top: bool, out: &mut Vec<PathBuf>) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for e in entries.filter_map(|e| e.ok()) {
        let p = e.path();
        let name = e.file_name();
        let name = name.to_string_lossy();
        let skip_top =
            top && (name == "Library" || name == "Applications" || name.starts_with('.'));
        if !real_dir(&p)
            || skip_top
            || name.ends_with(".app")
            || p.join(".tidemark-ignore").exists()
        {
            continue;
        }
        let hit = f.dir_names.iter().any(|n| e.file_name() == n.as_str())
            && (f.sibling.is_empty() || f.sibling.iter().any(|s| dir.join(s).exists()))
            && f.inside.as_ref().is_none_or(|s| p.join(s).exists());
        if hit {
            out.push(p);
        } else {
            find(&p, f, false, out);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rule(extra: &str) -> Vec<Rule> {
        parse(&format!(
            "[[rule]]\nid = \"t.x\"\nname = \"X\"\ncategory = \"caches\"\nexplain = \"e\"\nrebuild = \"r\"\n{extra}"
        ))
        .unwrap()
    }

    #[test]
    fn unknown_field_is_rejected() {
        assert!(parse("[[rule]]\nid = \"a.b\"\nname = \"n\"\ncategory = \"caches\"\ntier = 1\npaths = [\"~/.cache/x\"]\nmethod = \"trash\"\nexplain = \"e\"\npaht = 1").is_err());
    }

    #[test]
    fn methods_parse() {
        assert_eq!(
            rule("tier = 1\npaths = [\"~/.cache/uv\"]\nmethod = \"trash\"")[0].method,
            Method::Simple(Simple::Trash)
        );
        let r = rule(
            "tier = 1\npaths = [\"~/.cache/uv\"]\nmethod = { command = [\"uv\", \"cache\", \"clean\"], fallback = \"trash\" }",
        );
        assert!(lint(&r).is_empty(), "{:?}", lint(&r));
        assert!(parse("[[rule]]\nid = \"a.b\"\nname = \"n\"\ncategory = \"caches\"\ntier = 1\npaths = [\"~/.cache/x\"]\nmethod = \"delete\"\nexplain = \"e\"").is_err());
    }

    #[test]
    fn lint_catches_unsafe_rules() {
        let bad = |extra: &str, needle: &str| {
            let e = lint(&rule(extra)).join("\n");
            assert!(
                e.contains(needle),
                "expected `{needle}` for {extra}, got: {e}"
            );
        };
        bad(
            "tier = 2\npaths = [\"/etc/hosts\"]\nmethod = \"trash\"",
            "must start with",
        );
        bad(
            "tier = 2\npaths = [\"~/Library/*\"]\nmethod = \"trash\"",
            "too broad",
        );
        bad(
            "tier = 2\npaths = [\"~/Library/Caches/*\"]\nmethod = \"trash\"",
            "too broad",
        );
        bad(
            "tier = 2\npaths = [\"~/Library/Application Support\"]\nmethod = \"trash\"",
            "too broad",
        );
        bad(
            "tier = 2\npaths = [\"~/*\"]\nmethod = \"trash\"",
            "too broad",
        );
        bad(
            "tier = 2\npaths = [\"/Applications/*\"]\nmethod = \"trash\"",
            "too broad",
        );
        bad("tier = 2\npaths = [\"~/a/../b\"]\nmethod = \"trash\"", "..");
        bad(
            "tier = 2\npaths = [\"~/a/**/b\"]\nmethod = \"trash\"",
            "only *",
        );
        bad(
            "tier = 1\npaths = [\"~/Documents/old\"]\nmethod = \"trash\"",
            "cache folders",
        );
        bad(
            "tier = 1\npaths = [\"~/.cache/x\"]\nmethod = { command = [\"sh\", \"-c\", \"rm -rf ~\"] }",
            "allowlist",
        );
        bad("tier = 2\nmethod = \"trash\"", "needs paths or find");
        bad(
            "tier = 5\npaths = [\"~/.cache/x\"]\nmethod = \"trash\"",
            "tier 5",
        );
        bad(
            "tier = 2\nfind = { dir_names = [\"../x\"] }\nmethod = \"trash\"",
            "plain relative",
        );
        let mut r = rule("tier = 2\npaths = [\"~/.cache/x\"]\nmethod = \"trash\"");
        r[0].rebuild = None;
        assert!(lint(&r).join("").contains("rebuild"));
        r.push(r[0].clone());
        assert!(lint(&r).join("").contains("duplicate"));
    }

    #[test]
    fn braces_and_wildcards() {
        assert_eq!(
            expand_braces("~/{a,b} X/{c,d}"),
            ["~/a X/c", "~/a X/d", "~/b X/c", "~/b X/d"]
        );
        assert!(wildcard("*.avd", "Pixel.avd"));
        assert!(!wildcard("*.avd", "Pixel.ini"));
        assert!(wildcard("*", "anything"));
        assert!(!wildcard("*", ".hidden"));
        assert!(wildcard("a*b*c", "aXXbYYc"));
        assert!(!wildcard("a*b*c", "ac"));
    }
}
