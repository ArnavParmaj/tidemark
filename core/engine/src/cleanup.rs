//! Clean-up: what the rules found in a scan, a plan of exactly what will change, the guards
//! checked right before each action, and running a tool's own clean command. Moving items to the
//! Trash happens in the app (it gets the item's new Trash path back for undo).

use std::fs;
use std::io::Read;
use std::os::unix::fs::MetadataExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use crate::rules::{ALLOWED_COMMANDS, Disk, Method, Rule, expand_braces, matches};
use crate::tree::NodeId;

#[derive(Debug, Clone)]
pub struct Finding {
    /// Index into the rules the findings were made from.
    pub rule: usize,
    pub path: PathBuf,
    pub node: NodeId,
    pub bytes: u64,
}

/// Everything the rules match in the scan, largest first. An item inside another item is left
/// out, so nothing is counted or removed twice.
pub fn findings(rules: &[Rule], disk: &Disk) -> Vec<Finding> {
    let mut all: Vec<Finding> = rules
        .iter()
        .enumerate()
        .flat_map(|(i, r)| {
            matches(r, disk)
                .into_iter()
                .map(move |(path, node)| Finding {
                    rule: i,
                    path,
                    node,
                    bytes: disk.tree.node(node).total,
                })
        })
        .collect();
    // Path order is per component, so everything inside an item follows it directly.
    all.sort_by(|a, b| a.path.cmp(&b.path));
    let mut out: Vec<Finding> = Vec::new();
    for f in all {
        if out.last().is_some_and(|o| f.path.starts_with(&o.path)) {
            continue;
        }
        out.push(f);
    }
    out.sort_by(|a, b| b.bytes.cmp(&a.bytes).then(a.path.cmp(&b.path)));
    out
}

/// One item the user ticked and confirmed, with what it looked like when the plan was made.
#[derive(Debug, Clone)]
pub struct PlanItem {
    pub rule_id: String,
    pub path: PathBuf,
    pub bytes: u64,
    pub method: Method,
    pub requires_not_running: Vec<String>,
    /// The rule's folder the item must stay inside.
    pub root: PathBuf,
    dev: u64,
    ino: u64,
    mtime: i64,
}

/// Records the item's identity now, so `check` can refuse it if it changes before acting.
pub fn plan(rule: &Rule, path: &Path, bytes: u64, home: &Path) -> Result<PlanItem, String> {
    let root = rule_root(rule, path, home).ok_or("It is outside the rule's folders.")?;
    plan_in(
        &rule.id,
        path,
        bytes,
        root,
        rule.method.clone(),
        rule.requires_not_running.clone(),
    )
}

/// Like [`plan`] for items no rule describes (apps and their leftovers): `root` is the folder
/// the item must stay inside, such as `/Applications` or `~/Library/Caches`.
pub fn plan_in(
    id: &str,
    path: &Path,
    bytes: u64,
    root: PathBuf,
    method: Method,
    requires_not_running: Vec<String>,
) -> Result<PlanItem, String> {
    let m = fs::symlink_metadata(path).map_err(|_| "It no longer exists.".to_string())?;
    if m.file_type().is_symlink() {
        return Err("It is a link to somewhere else; Tidemark never follows links.".into());
    }
    if !path.starts_with(&root) || path == root {
        return Err("It is outside the folder it was found in.".into());
    }
    Ok(PlanItem {
        rule_id: id.to_string(),
        path: path.to_path_buf(),
        bytes,
        method,
        requires_not_running,
        root,
        dev: m.dev(),
        ino: m.ino(),
        mtime: m.mtime(),
    })
}

/// The folder a rule may act inside: home for `find` rules, else the fixed part of the pattern
/// the item matched (its parent folder when the pattern has no wildcard).
fn rule_root(rule: &Rule, path: &Path, home: &Path) -> Option<PathBuf> {
    if rule.find.is_some() {
        return path.starts_with(home).then(|| home.to_path_buf());
    }
    rule.paths
        .iter()
        .flat_map(|p| expand_braces(p))
        .find_map(|e| {
            let (base, rest) = match e.strip_prefix("~/") {
                Some(r) => (home.to_path_buf(), r.to_string()),
                None => (PathBuf::from("/"), e.trim_start_matches('/').to_string()),
            };
            let segs: Vec<&str> = rest.split('/').collect();
            let fixed = segs
                .iter()
                .position(|s| s.contains('*'))
                .unwrap_or(segs.len() - 1);
            let root = segs[..fixed].iter().fold(base, |p, s| p.join(s));
            (path.starts_with(&root) && path != root).then_some(root)
        })
}

/// The guards, right before acting. `running` holds the bundle IDs of apps open now.
pub fn check(item: &PlanItem, running: &[String]) -> Result<(), String> {
    if let Some(app) = item
        .requires_not_running
        .iter()
        .find(|id| running.contains(id))
    {
        return Err(format!("Quit {app} first."));
    }
    let m = fs::symlink_metadata(&item.path).map_err(|_| "It no longer exists.".to_string())?;
    if m.file_type().is_symlink() {
        return Err("It is now a link to somewhere else.".into());
    }
    // shortcut: "has not grown" is judged by the item's own modification time, not by measuring
    // it again; measure again if rescans of a single folder become cheap.
    if (m.dev(), m.ino(), m.mtime()) != (item.dev, item.ino, item.mtime) {
        return Err("It changed since the scan. Scan again first.".into());
    }
    let root = item
        .root
        .canonicalize()
        .map_err(|_| "Its folder is gone.".to_string())?;
    let real = match (item.path.parent(), item.path.file_name()) {
        (Some(parent), Some(name)) => parent.canonicalize().map(|p| p.join(name)),
        _ => return Err("It is not a removable item.".into()),
    }
    .map_err(|_| "Its folder is gone.".to_string())?;
    if !real.starts_with(&root) || real == root {
        return Err("It is no longer inside the rule's folder.".into());
    }
    if fs::metadata(&root).map(|r| r.dev()).ok() != Some(m.dev()) {
        return Err("It is on another disk.".into());
    }
    Ok(())
}

// MARK: Commands

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CommandResult {
    pub ok: bool,
    /// The executable that ran, or `None` if the tool is not installed.
    pub tool: Option<PathBuf>,
    /// Combined output, trimmed, or why it did not run.
    pub output: String,
}

/// Where command line tools live. An app opened from Finder only gets `/usr/bin:/bin` on its
/// PATH, so tools are looked up here instead.
fn tool_dirs(home: &Path) -> Vec<PathBuf> {
    // shortcut: tools installed through nvm, asdf or similar version managers are not found;
    // their rules fall back to the Trash. Add their folders if people ask.
    let mut dirs: Vec<PathBuf> = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        .iter()
        .map(PathBuf::from)
        .collect();
    dirs.extend(
        [".local/bin", ".cargo/bin", ".bun/bin"]
            .iter()
            .map(|d| home.join(d)),
    );
    dirs
}

pub fn find_tool(name: &str, home: &Path) -> Option<PathBuf> {
    tool_dirs(home)
        .into_iter()
        .map(|d| d.join(name))
        .find(|p| fs::metadata(p).is_ok_and(|m| m.is_file() && m.mode() & 0o111 != 0))
}

/// Runs a rule's or a simulator's clean command: only allowlisted tools, no shell, no input,
/// killed after `timeout`.
pub fn run_command(cmd: &[String], home: &Path, timeout: Duration) -> CommandResult {
    let Some(name) = cmd.first() else {
        return CommandResult {
            ok: false,
            tool: None,
            output: "Empty command.".into(),
        };
    };
    if !ALLOWED_COMMANDS.contains(&name.as_str()) {
        return CommandResult {
            ok: false,
            tool: None,
            output: format!("`{name}` is not allowed."),
        };
    }
    let Some(exe) = find_tool(name, home) else {
        return CommandResult {
            ok: false,
            tool: None,
            output: format!("`{name}` is not installed."),
        };
    };
    // The tool's own folder goes first: npm is a script that runs `node` from it.
    let dir = exe.parent().unwrap_or(Path::new("/usr/bin"));
    let path_env = format!("{}:/usr/bin:/bin:/usr/sbin:/sbin", dir.display());
    let (ok, output) = run_exe(&exe, &cmd[1..], &path_env, timeout);
    CommandResult {
        ok,
        tool: Some(exe),
        output,
    }
}

fn run_exe(exe: &Path, args: &[String], path_env: &str, timeout: Duration) -> (bool, String) {
    let mut child = match Command::new(exe)
        .args(args)
        .env("PATH", path_env)
        // brew updates itself before most commands: a clean-up must not change the install.
        .env("HOMEBREW_NO_AUTO_UPDATE", "1")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        // Own process group, so a timeout also stops programs the tool started (they hold the pipes).
        .process_group(0)
        .spawn()
    {
        Ok(c) => c,
        Err(e) => return (false, format!("Could not start {}: {e}", exe.display())),
    };
    // Read both pipes on their own threads so a chatty tool can't block on a full pipe.
    let drain = |r: Option<Box<dyn Read + Send>>| {
        std::thread::spawn(move || {
            let mut s = String::new();
            if let Some(mut r) = r {
                let _ = r.read_to_string(&mut s);
            }
            s
        })
    };
    let out = drain(
        child
            .stdout
            .take()
            .map(|r| Box::new(r) as Box<dyn Read + Send>),
    );
    let err = drain(
        child
            .stderr
            .take()
            .map(|r| Box::new(r) as Box<dyn Read + Send>),
    );
    let start = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(s)) => break Some(s),
            Ok(None) if start.elapsed() < timeout => std::thread::sleep(Duration::from_millis(50)),
            _ => {
                // The group id is the child's pid (process_group(0) above).
                unsafe { libc::kill(-(child.id() as libc::pid_t), libc::SIGKILL) };
                let _ = child.wait();
                break None;
            }
        }
    };
    let text = format!(
        "{}{}",
        out.join().unwrap_or_default(),
        err.join().unwrap_or_default()
    );
    let text = text.trim().to_string();
    match status {
        Some(s) => (s.success(), text),
        None => (
            false,
            format!(
                "Stopped after {} s without finishing. {text}",
                timeout.as_secs()
            )
            .trim()
            .to_string(),
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rules::parse;

    fn rule(extra: &str) -> Rule {
        parse(&format!(
            "[[rule]]\nid = \"t.x\"\nname = \"X\"\ncategory = \"caches\"\ntier = 2\nexplain = \"e\"\nrebuild = \"r\"\nmethod = \"trash\"\n{extra}"
        ))
        .unwrap()
        .remove(0)
    }

    #[test]
    fn plan_then_check() {
        let home = tempfile::tempdir().unwrap();
        let h = home.path();
        let r = rule("paths = [\"~/.cache/x\", \"~/Library/Junk/*\"]");
        fs::create_dir_all(h.join(".cache/x/inner")).unwrap();
        fs::create_dir_all(h.join("Library/Junk/a")).unwrap();

        let item = plan(&r, &h.join(".cache/x"), 1, h).unwrap();
        assert_eq!(item.root, h.join(".cache"));
        assert_eq!(check(&item, &[]), Ok(()));
        let item = plan(&r, &h.join("Library/Junk/a"), 1, h).unwrap();
        assert_eq!(item.root, h.join("Library/Junk"));
        assert_eq!(check(&item, &[]), Ok(()));
        // Not something the rule covers.
        assert!(plan(&r, &h.join("Library"), 1, h).is_err());

        // Changed after the plan: replaced by another folder of the same name.
        fs::remove_dir_all(h.join("Library/Junk/a")).unwrap();
        fs::create_dir_all(h.join("Library/Junk/b")).unwrap();
        fs::rename(h.join("Library/Junk/b"), h.join("Library/Junk/a")).unwrap();
        assert!(check(&item, &[]).unwrap_err().contains("changed"));
        // Gone.
        fs::remove_dir_all(h.join("Library/Junk/a")).unwrap();
        assert!(check(&item, &[]).unwrap_err().contains("no longer exists"));
    }

    #[test]
    fn swapped_for_a_link_or_app_running() {
        let home = tempfile::tempdir().unwrap();
        let h = home.path();
        let r = rule("paths = [\"~/.cache/x\"]\nrequires_not_running = [\"com.example.App\"]");
        fs::create_dir_all(h.join(".cache/x")).unwrap();
        fs::create_dir_all(h.join("Documents")).unwrap();
        let item = plan(&r, &h.join(".cache/x"), 1, h).unwrap();
        assert!(
            check(&item, &["com.example.App".into()])
                .unwrap_err()
                .contains("Quit")
        );
        fs::remove_dir(h.join(".cache/x")).unwrap();
        std::os::unix::fs::symlink(h.join("Documents"), h.join(".cache/x")).unwrap();
        assert!(check(&item, &[]).unwrap_err().contains("link"));
        assert!(
            plan(&r, &h.join(".cache/x"), 1, h)
                .unwrap_err()
                .contains("link")
        );
    }

    #[test]
    fn commands() {
        let p = "/usr/bin:/bin";
        assert!(run_exe(Path::new("/usr/bin/true"), &[], p, Duration::from_secs(5)).0);
        assert!(!run_exe(Path::new("/usr/bin/false"), &[], p, Duration::from_secs(5)).0);
        let (ok, out) = run_exe(
            Path::new("/bin/echo"),
            &["hi".into()],
            p,
            Duration::from_secs(5),
        );
        assert!(ok && out == "hi");
        let t = Instant::now();
        let (ok, out) = run_exe(
            Path::new("/bin/sleep"),
            &["5".into()],
            p,
            Duration::from_millis(300),
        );
        assert!(!ok && out.starts_with("Stopped") && t.elapsed() < Duration::from_secs(3));
        // A program the tool started holds the pipes open: it must be stopped too.
        let t = Instant::now();
        let (ok, out) = run_exe(
            Path::new("/bin/sh"),
            &["-c".into(), "sleep 30 & sleep 30".into()],
            p,
            Duration::from_millis(300),
        );
        assert!(!ok && out.starts_with("Stopped") && t.elapsed() < Duration::from_secs(5));
        // Never a shell or anything off the allowlist.
        let home = Path::new("/nonexistent");
        let r = run_command(
            &["sh".into(), "-c".into(), "true".into()],
            home,
            Duration::from_secs(1),
        );
        assert!(!r.ok && r.tool.is_none() && r.output.contains("not allowed"));
        let r = run_command(&[], home, Duration::from_secs(1));
        assert!(!r.ok);
    }
}
