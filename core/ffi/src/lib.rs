//! UniFFI surface of the engine for the Swift app. Kept thin: no logic lives here.
//! Large data (layouts, listings) will cross as packed bytes; see docs/spikes/02-uniffi-bridge.md.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tidemark_engine::apps;
use tidemark_engine::category::{Categories, categorize, user_facing};
use tidemark_engine::cleanup::{self, PlanItem};
use tidemark_engine::files::{self, DupProgress};
use tidemark_engine::history::{self, Action};
use tidemark_engine::layout::{Request, layout};
use tidemark_engine::rules::{self, Disk, Method, Rule, Simple};
use tidemark_engine::simulators;
use tidemark_engine::tools::{self, Tool};
use tidemark_engine::{Kind, NodeId, ROOT, Report, Scan, Tree};

uniffi::setup_scaffolding!();

#[derive(uniffi::Record)]
pub struct Progress {
    pub files: u64,
    pub dirs: u64,
    pub bytes: u64,
    pub current_path: String,
}

#[derive(uniffi::Record)]
pub struct ScanSummary {
    pub total_bytes: u64,
    pub files: u64,
    pub dirs: u64,
    pub unreadable_dirs: u64,
    pub skipped_mounts: u64,
    pub elapsed_ms: u64,
    pub cancelled: bool,
}

/// Receives events on a background thread; the Swift side forwards them to the main actor.
#[uniffi::export(with_foreign)]
pub trait ScanListener: Send + Sync {
    fn on_progress(&self, progress: Progress);
    fn on_finished(&self, summary: ScanSummary);
    fn on_failed(&self, message: String);
}

/// One file or folder, for lists and the details card.
#[derive(uniffi::Record)]
pub struct NodeInfo {
    pub id: u32,
    pub parent: u32,
    pub name: String,
    pub bytes: u64,
    pub category: u8,
    pub is_dir: bool,
    pub child_count: u32,
    pub mtime: i64,
    pub flags: u8,
}

/// Bytes per packed layout shape: see [`Scanner::layout`].
pub const SHAPE_BYTES: u32 = 64;

#[uniffi::export]
pub fn shape_stride() -> u32 {
    SHAPE_BYTES
}

struct Done {
    report: Report,
    cats: Categories,
}

/// Something a cleanup rule found in the last finished scan.
#[derive(uniffi::Record)]
pub struct Finding {
    /// Pass back to `prepare` and `check`.
    pub id: u32,
    pub rule_id: String,
    pub rule_name: String,
    /// caches, developer, projects, apps or data.
    pub category: String,
    pub tier: u8,
    pub path: String,
    pub bytes: u64,
    pub explain: String,
    pub rebuild: String,
    /// The tool's own clean command; empty means move to the Trash.
    pub command: Vec<String>,
    /// Move to the Trash when the command's tool is not installed.
    pub fallback_trash: bool,
    /// Bundle IDs of apps that must be quit first.
    pub requires_not_running: Vec<String>,
}

#[derive(uniffi::Record)]
pub struct Simulator {
    pub rule_id: String,
    pub name: String,
    pub bytes: u64,
    pub last_used: Option<String>,
    pub command: Vec<String>,
    pub explain: String,
    pub rebuild: String,
    /// Runtimes only: simulators that use it, offered as optional leftovers.
    pub leftovers: Vec<SimulatorLeftover>,
}

#[derive(uniffi::Record)]
pub struct SimulatorLeftover {
    pub name: String,
    pub bytes: u64,
    pub command: Vec<String>,
}

#[derive(uniffi::Record)]
pub struct Prepared {
    pub id: u32,
    /// Why this item can't be planned, if it can't.
    pub error: Option<String>,
}

#[derive(uniffi::Record)]
pub struct CommandOutcome {
    pub ok: bool,
    /// False if the tool is not installed (fall back to the Trash where the rule allows).
    pub tool_found: bool,
    pub tool: String,
    pub output: String,
}

#[derive(Default)]
struct Cleanup {
    rules: Vec<Rule>,
    found: Vec<cleanup::Finding>,
    home: PathBuf,
    plans: HashMap<u32, PlanItem>,
}

#[derive(uniffi::Object)]
pub struct Scanner {
    scan: Mutex<Arc<Scan>>,
    done: Mutex<Option<Done>>,
    cleanup: Mutex<Cleanup>,
}

/// Something Docker or Ollama keeps, with the exact command that removes it.
#[derive(uniffi::Record)]
pub struct ToolItem {
    pub rule_id: String,
    /// The kind's name, for the group the item belongs to.
    pub kind: String,
    pub name: String,
    pub bytes: u64,
    pub tier: u8,
    pub command: Vec<String>,
    pub explain: String,
    pub rebuild: String,
}

#[derive(uniffi::Record)]
pub struct ToolReport {
    pub installed: bool,
    /// Why nothing is listed, when the tool could not be asked.
    pub note: Option<String>,
    pub items: Vec<ToolItem>,
}

fn report(name: &str, tool: Tool) -> ToolReport {
    let (installed, note, items) = match tool {
        Tool::NotInstalled => (false, None, vec![]),
        Tool::NotRunning => (
            true,
            Some(format!("Open {name} to see what it holds.")),
            vec![],
        ),
        Tool::Unusable(why) => (true, Some(why), vec![]),
        Tool::Items(items) => (true, None, items),
    };
    ToolReport {
        installed,
        note,
        items: items
            .into_iter()
            .map(|i| ToolItem {
                rule_id: i.kind.rule_id.into(),
                kind: i.kind.title.into(),
                name: i.name,
                bytes: i.bytes,
                tier: i.kind.tier,
                command: i.command,
                explain: i.kind.explain.into(),
                rebuild: i.kind.rebuild.into(),
            })
            .collect(),
    }
}

/// What Docker holds that nothing uses. Never starts Docker.
#[uniffi::export]
pub fn docker_items(home: String) -> ToolReport {
    report("Docker", tools::docker(home.as_ref()))
}

/// Ollama's models. Never starts Ollama.
#[uniffi::export]
pub fn ollama_models(home: String) -> ToolReport {
    report("Ollama", tools::ollama(home.as_ref()))
}

/// Simulator runtimes and unavailable simulators on this Mac, from `xcrun simctl`.
#[uniffi::export]
pub fn simulators() -> Vec<Simulator> {
    simulators::find()
        .into_iter()
        .map(|s| {
            let (explain, rebuild) = if s.rule_id == simulators::RUNTIME_ID {
                (simulators::RUNTIME_EXPLAIN, simulators::RUNTIME_REBUILD)
            } else {
                (
                    simulators::UNAVAILABLE_EXPLAIN,
                    simulators::UNAVAILABLE_REBUILD,
                )
            };
            Simulator {
                rule_id: s.rule_id.into(),
                name: s.name,
                bytes: s.bytes,
                last_used: s.last_used,
                command: s.command,
                explain: explain.into(),
                rebuild: rebuild.into(),
                leftovers: s
                    .simulators
                    .into_iter()
                    .map(|l| SimulatorLeftover {
                        name: l.name,
                        bytes: l.bytes,
                        command: l.command,
                    })
                    .collect(),
            }
        })
        .collect()
}

#[derive(uniffi::Record)]
pub struct HistoryEntry {
    /// Pass to `history_restore`.
    pub index: u32,
    /// True for a put-back, false for a clean-up.
    pub restore: bool,
    pub time: i64,
    pub rule_id: String,
    pub name: String,
    pub path: String,
    pub trash_path: String,
    pub bytes: u64,
    pub command: String,
    pub error: String,
    /// Moved with the administrator prompt; putting it back needs it too.
    pub admin: bool,
    /// Still in the Trash and not put back yet.
    pub restorable: bool,
}

/// Records one clean-up action in the undo log in `dir`; call it right after each item.
#[uniffi::export]
#[allow(clippy::too_many_arguments)]
pub fn history_add(
    dir: String,
    time: i64,
    rule_id: String,
    name: String,
    path: String,
    trash_path: String,
    bytes: u64,
    command: String,
    error: String,
    admin: bool,
) -> Option<String> {
    let e = history::Entry {
        action: Action::Clean,
        time,
        rule_id,
        name,
        path,
        trash_ino: history::ino(&trash_path),
        trash_path,
        bytes,
        command,
        error,
        admin,
    };
    history::append(dir.as_ref(), &e)
        .err()
        .map(|e| e.to_string())
}

/// The undo log, newest first.
#[uniffi::export]
pub fn history_entries(dir: String) -> Vec<HistoryEntry> {
    let log = history::read(dir.as_ref());
    let ok = history::restorable(&log);
    let mut out: Vec<HistoryEntry> = log
        .into_iter()
        .enumerate()
        .map(|(i, e)| HistoryEntry {
            index: i as u32,
            restore: e.action == Action::Restore,
            time: e.time,
            rule_id: e.rule_id,
            name: e.name,
            path: e.path,
            trash_path: e.trash_path,
            bytes: e.bytes,
            command: e.command,
            error: e.error,
            admin: e.admin,
            restorable: ok.contains(&i),
        })
        .collect();
    out.reverse();
    out
}

/// Puts a trashed item back where it was; `None` on success, else why not. Never overwrites.
#[uniffi::export]
pub fn history_restore(dir: String, index: u32, now: i64) -> Option<String> {
    history::restore_entry(dir.as_ref(), index as usize, now).err()
}

/// Logs a put-back the app did itself (admin items); `error` is why it failed, if it did.
#[uniffi::export]
pub fn history_record_restore(
    dir: String,
    index: u32,
    now: i64,
    error: Option<String>,
) -> Option<String> {
    history::log_restore(dir.as_ref(), index as usize, now, error.map_or(Ok(()), Err)).err()
}

#[uniffi::export]
pub fn history_clear(dir: String) -> Option<String> {
    history::clear(dir.as_ref()).err().map(|e| e.to_string())
}

#[derive(uniffi::Record)]
pub struct AppLeftover {
    pub path: String,
    /// "Caches", "Preferences", …
    pub kind: String,
    /// Matched by app name, not bundle ID: may be shared with another app.
    pub maybe_shared: bool,
    pub bytes: u64,
}

#[derive(uniffi::Record)]
pub struct Orphan {
    pub bundle_id: String,
    pub leftovers: Vec<AppLeftover>,
}

#[derive(uniffi::Record)]
pub struct BrewCask {
    pub app_path: String,
    pub token: String,
}

fn leftover_info(l: apps::Leftover) -> AppLeftover {
    AppLeftover {
        bytes: apps::alloc_size(&l.path),
        path: l.path.display().to_string(),
        kind: l.kind,
        maybe_shared: l.maybe_shared,
    }
}

/// An app's leftovers in `home`'s Library by exact bundle ID, with sizes. Blocks: call off the main thread.
#[uniffi::export]
pub fn app_leftovers(home: String, bundle_id: String, app_name: String) -> Vec<AppLeftover> {
    apps::leftovers(home.as_ref(), &bundle_id, Some(&app_name))
        .into_iter()
        .map(leftover_info)
        .collect()
}

/// Leftovers of apps that are gone. `installed` holds the bundle IDs of every app on the Mac and
/// every bundle inside one. Blocks: call off the main thread.
#[uniffi::export]
pub fn app_orphans(home: String, installed: Vec<String>) -> Vec<Orphan> {
    let installed = installed.into_iter().map(|s| s.to_lowercase()).collect();
    apps::orphans(home.as_ref(), &installed)
        .into_iter()
        .map(|(bundle_id, l)| Orphan {
            bundle_id,
            leftovers: l.into_iter().map(leftover_info).collect(),
        })
        .collect()
}

/// Bytes allocated by a file or folder and everything in it. Blocks.
#[uniffi::export]
pub fn alloc_size(path: String) -> u64 {
    apps::alloc_size(path.as_ref())
}

/// Apps Homebrew installed, by exact path. Blocks (runs `brew info`).
#[uniffi::export]
pub fn brew_casks(home: String) -> Vec<BrewCask> {
    apps::find_brew_casks(home.as_ref())
        .into_iter()
        .map(|(p, token)| BrewCask {
            app_path: p.display().to_string(),
            token,
        })
        .collect()
}

/// One of the user's own files (large, old or a duplicate copy).
#[derive(uniffi::Record)]
pub struct YourFile {
    pub path: String,
    /// Bytes on disk, freed when it is removed.
    pub bytes: u64,
    pub mtime: i64,
    /// Last access time, 0 when unknown (only filled for old files).
    pub accessed: i64,
    /// File number, to check a kept copy is still the same file.
    pub ino: u64,
}

#[derive(uniffi::Record)]
pub struct DupStatus {
    pub done: u64,
    pub total: u64,
}

/// A running duplicate search: progress and cancel from any thread.
#[derive(uniffi::Object, Default)]
pub struct DupSearch(DupProgress);

#[uniffi::export]
impl DupSearch {
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    pub fn cancel(&self) {
        self.0
            .cancel
            .store(true, std::sync::atomic::Ordering::Relaxed);
    }

    pub fn status(&self) -> DupStatus {
        use std::sync::atomic::Ordering::Relaxed;
        DupStatus {
            done: self.0.done.load(Relaxed),
            total: self.0.total.load(Relaxed),
        }
    }
}

/// Review plans for items no rule describes: apps and their leftovers.
#[derive(uniffi::Object, Default)]
pub struct Uninstaller {
    plans: Mutex<HashMap<u32, PlanItem>>,
}

#[uniffi::export]
impl Uninstaller {
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    /// Records what the item at `path` looks like now. `root` is the folder it must stay in;
    /// `bundle_id` is the app that must not be running. `None` means ready, else why not.
    pub fn prepare(
        &self,
        id: u32,
        path: String,
        root: String,
        bundle_id: String,
        bytes: u64,
    ) -> Option<String> {
        let method = Method::Simple(Simple::Trash);
        match cleanup::plan_in(
            &bundle_id,
            path.as_ref(),
            bytes,
            root.into(),
            method,
            vec![bundle_id.clone()],
        ) {
            Ok(p) => {
                self.plans.lock().unwrap().insert(id, p);
                None
            }
            Err(e) => Some(e),
        }
    }

    /// The guards, right before acting: `None` means go ahead.
    pub fn check(&self, id: u32, running: Vec<String>) -> Option<String> {
        match self.plans.lock().unwrap().get(&id) {
            Some(p) => cleanup::check(p, &running).err(),
            None => Some("Not reviewed.".into()),
        }
    }
}

/// Runs a finding's or simulator's clean command (allowlisted tools only, no shell, 10 min limit).
/// Blocks: call it off the main thread.
#[uniffi::export]
pub fn run_command(command: Vec<String>, home: String) -> CommandOutcome {
    let r = cleanup::run_command(&command, home.as_ref(), Duration::from_secs(600));
    CommandOutcome {
        ok: r.ok,
        tool_found: r.tool.is_some(),
        tool: r.tool.map(|t| t.display().to_string()).unwrap_or_default(),
        output: r.output,
    }
}

impl Scanner {
    /// Runs `f` on the tree of the scan in progress (with running totals), else on the last result.
    fn read<R>(&self, f: impl FnOnce(&Tree, &Categories) -> R) -> Option<R> {
        let scan = self.scan.lock().unwrap().clone();
        let mut f = Some(f);
        if let Some(r) = scan.with_live_tree(|t| (f.take().unwrap())(t, &categorize(t))) {
            return Some(r);
        }
        let done = self.done.lock().unwrap();
        let d = done.as_ref()?;
        Some((f.take().unwrap())(&d.report.tree, &d.cats))
    }

    /// Runs `f` on the user's own files in the last finished scan (see `files::candidates`).
    fn your_files<R>(&self, home: &str, f: impl FnOnce(&Disk, Vec<NodeId>) -> R) -> Option<R> {
        let done = self.done.lock().unwrap();
        let d = done.as_ref()?;
        let home = PathBuf::from(home);
        let disk = Disk {
            tree: &d.report.tree,
            home: &home,
            root: "/".as_ref(),
        };
        let ids = files::candidates(&disk);
        Some(f(&disk, ids))
    }

    fn info(tree: &Tree, cats: &Categories, id: NodeId) -> NodeInfo {
        let n = tree.node(id);
        NodeInfo {
            id,
            parent: n.parent,
            name: if id == ROOT {
                user_facing(tree.root_path())
            } else {
                tree.name(id).to_string_lossy().into_owned()
            },
            bytes: n.total,
            category: cats.of[id as usize],
            is_dir: n.kind == Kind::Dir,
            child_count: tree.children(id).len() as u32,
            mtime: n.mtime,
            flags: n.flags,
        }
    }
}

#[uniffi::export]
impl Scanner {
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(Scanner {
            scan: Mutex::new(Arc::new(Scan::new())),
            done: Mutex::new(None),
            cleanup: Mutex::new(Cleanup::default()),
        })
    }

    /// Starts scanning `path` on background threads and returns immediately.
    /// Progress arrives about every 100 ms, then exactly one `on_finished` or `on_failed`.
    pub fn start(self: Arc<Self>, path: String, listener: Arc<dyn ScanListener>) {
        let scan = Arc::new(Scan::new());
        *self.scan.lock().unwrap() = scan.clone();
        let running = Arc::new(());
        let ticker = {
            let (scan, listener, running) =
                (scan.clone(), listener.clone(), Arc::downgrade(&running));
            // Progress comes from a timer, never from the walk itself (spike 2 finding).
            std::thread::spawn(move || {
                while running.strong_count() > 0 {
                    std::thread::sleep(Duration::from_millis(100));
                    let p = scan.progress();
                    listener.on_progress(Progress {
                        files: p.files,
                        dirs: p.dirs,
                        bytes: p.bytes,
                        current_path: p.current.to_string_lossy().into_owned(),
                    });
                }
            })
        };
        std::thread::spawn(move || {
            let result = scan.run(path.as_ref());
            drop(running);
            ticker.join().ok();
            match result {
                Ok(r) => {
                    let summary = ScanSummary {
                        total_bytes: r.tree.node(ROOT).total,
                        files: r.files,
                        dirs: r.dirs,
                        unreadable_dirs: r.unreadable.len() as u64,
                        skipped_mounts: r.skipped_mounts.len() as u64,
                        elapsed_ms: r.elapsed.as_millis() as u64,
                        cancelled: r.cancelled,
                    };
                    let cats = categorize(&r.tree);
                    *self.done.lock().unwrap() = Some(Done { report: r, cats });
                    listener.on_finished(summary);
                }
                Err(e) => listener.on_failed(e.to_string()),
            }
        });
    }

    pub fn cancel(&self) {
        self.scan.lock().unwrap().cancel();
    }

    /// Sunburst and treemap shapes below `root`, packed little-endian, `shape_stride()` bytes each:
    /// id u32, kind u8 (0 node, 1 smaller items, 2 free, 3 hidden), depth u8, category u8, pad u8,
    /// bytes u64, then f64 x0, x1, rx, ry, rw, rh. Works during a scan (running totals) and after.
    /// `free` and `hidden` add root-level segments for the whole-disk view.
    pub fn layout(
        &self,
        root: u32,
        rings: u8,
        min_fraction: f64,
        aspect: f64,
        free: u64,
        hidden: u64,
    ) -> Vec<u8> {
        self.read(|tree, cats| {
            if root as usize >= tree.len() {
                return Vec::new();
            }
            let req = Request {
                root,
                rings,
                min_fraction,
                aspect,
                free,
                hidden,
            };
            let shapes = layout(tree, &cats.of, &req);
            let mut out = Vec::with_capacity(shapes.len() * SHAPE_BYTES as usize);
            for s in shapes {
                out.extend_from_slice(&s.id.to_le_bytes());
                out.extend_from_slice(&[s.kind as u8, s.depth, s.cat, 0]);
                out.extend_from_slice(&s.bytes.to_le_bytes());
                for v in [s.x0, s.x1, s.rx, s.ry, s.rw, s.rh] {
                    out.extend_from_slice(&v.to_le_bytes());
                }
            }
            out
        })
        .unwrap_or_default()
    }

    /// Details of one node, or `None` if there is no tree yet.
    pub fn node(&self, id: u32) -> Option<NodeInfo> {
        self.read(|t, c| ((id as usize) < t.len()).then(|| Self::info(t, c, id)))
            .flatten()
    }

    /// Children of a folder, largest first, at most `limit`.
    pub fn children(&self, id: u32, limit: u32) -> Vec<NodeInfo> {
        self.read(|t, c| {
            if id as usize >= t.len() {
                return Vec::new();
            }
            let mut kids: Vec<NodeId> = t.children(id).collect();
            kids.sort_by_key(|&k| std::cmp::Reverse(t.node(k).total));
            kids.truncate(limit as usize);
            kids.into_iter().map(|k| Self::info(t, c, k)).collect()
        })
        .unwrap_or_default()
    }

    /// The path as users see it (without the `/System/Volumes/Data` prefix).
    pub fn path(&self, id: u32) -> String {
        self.read(|t, _| {
            if (id as usize) < t.len() {
                user_facing(&t.path(id))
            } else {
                String::new()
            }
        })
        .unwrap_or_default()
    }

    /// Bytes per category (Apps, Developer, Media, Documents, Caches, iCloud, System, Other).
    pub fn category_totals(&self) -> Vec<u64> {
        self.read(|_, c| c.totals.to_vec()).unwrap_or_default()
    }

    /// What the built-in rules find in the last finished scan, largest first. `home` is the
    /// user's home folder (a throwaway folder when testing).
    pub fn findings(&self, home: String) -> Vec<Finding> {
        let home = PathBuf::from(home);
        let rules = rules::builtin();
        let found = {
            let done = self.done.lock().unwrap();
            let Some(d) = done.as_ref() else {
                return Vec::new();
            };
            let disk = Disk {
                tree: &d.report.tree,
                home: &home,
                root: "/".as_ref(),
            };
            cleanup::findings(&rules, &disk)
        };
        let out = found
            .iter()
            .enumerate()
            .map(|(i, f)| {
                let r = &rules[f.rule];
                let (command, fallback_trash) = match &r.method {
                    Method::Simple(Simple::Trash) => (Vec::new(), true),
                    Method::Command(c) => (c.command.clone(), c.fallback == Some(Simple::Trash)),
                };
                Finding {
                    id: i as u32,
                    rule_id: r.id.clone(),
                    rule_name: r.name.clone(),
                    category: format!("{:?}", r.category).to_lowercase(),
                    tier: r.tier,
                    path: f.path.display().to_string(),
                    bytes: f.bytes,
                    explain: r.explain.clone(),
                    rebuild: r.rebuild.clone().unwrap_or_default(),
                    command,
                    fallback_trash,
                    requires_not_running: r.requires_not_running.clone(),
                }
            })
            .collect();
        *self.cleanup.lock().unwrap() = Cleanup {
            rules,
            found,
            home,
            plans: HashMap::new(),
        };
        out
    }

    /// The folder your-files items must stay inside: the home folder when the scan covers it,
    /// else the scanned folder.
    pub fn files_root(&self, home: String) -> String {
        let done = self.done.lock().unwrap();
        let Some(d) = done.as_ref() else {
            return home;
        };
        let disk = Disk {
            tree: &d.report.tree,
            home: home.as_ref(),
            root: "/".as_ref(),
        };
        if disk.node(home.as_ref()).is_some() {
            home
        } else {
            user_facing(d.report.tree.root_path())
        }
    }

    /// Files allocating at least `min_bytes`, largest first.
    pub fn large_files(&self, home: String, min_bytes: u64) -> Vec<YourFile> {
        self.your_files(&home, |disk, ids| {
            files::large(disk.tree, &ids, min_bytes)
                .into_iter()
                .map(|id| your_file(disk, id, false))
                .collect()
        })
        .unwrap_or_default()
    }

    /// Files of at least `min_bytes` not changed since `before`, with their access time. The
    /// app checks Spotlight's last-used date and drops the ones opened since.
    pub fn old_files(&self, home: String, min_bytes: u64, before: i64) -> Vec<YourFile> {
        self.your_files(&home, |disk, ids| {
            files::unchanged_since(disk.tree, &ids, min_bytes, before)
                .into_iter()
                .map(|id| your_file(disk, id, true))
                .collect()
        })
        .unwrap_or_default()
    }

    /// Groups of identical files of at least `min_bytes`, biggest savings first. Reads the
    /// files: blocks for a long time, so call it off the main thread. Empty when cancelled.
    pub fn duplicates(
        &self,
        home: String,
        min_bytes: u64,
        search: Arc<DupSearch>,
    ) -> Vec<Vec<YourFile>> {
        let Some(paths) = self.your_files(&home, |disk, ids| {
            let tree = disk.tree;
            ids.into_iter()
                .filter(|&id| tree.node(id).alloc >= min_bytes)
                .map(|id| disk.path(id))
                .collect::<Vec<_>>()
        }) else {
            return Vec::new();
        };
        files::duplicates(paths, min_bytes, &search.0)
            .unwrap_or_default()
            .into_iter()
            .map(|g| {
                g.into_iter()
                    .map(|c| YourFile {
                        path: c.path.display().to_string(),
                        bytes: c.alloc,
                        mtime: c.mtime,
                        accessed: 0,
                        ino: c.ino,
                    })
                    .collect()
            })
            .collect()
    }

    /// Records what each item looks like now, for the review screen. Errors say why an item
    /// can't be cleaned.
    pub fn prepare(&self, ids: Vec<u32>) -> Vec<Prepared> {
        let mut c = self.cleanup.lock().unwrap();
        ids.into_iter()
            .map(|id| {
                let result = c
                    .found
                    .get(id as usize)
                    .ok_or("Scan again.".to_string())
                    .and_then(|f| cleanup::plan(&c.rules[f.rule], &f.path, f.bytes, &c.home));
                match result {
                    Ok(p) => {
                        c.plans.insert(id, p);
                        Prepared { id, error: None }
                    }
                    Err(e) => Prepared { id, error: Some(e) },
                }
            })
            .collect()
    }

    /// The guards, right before acting on a prepared item: `None` means go ahead.
    /// `running` holds the bundle IDs of apps open now.
    pub fn check(&self, id: u32, running: Vec<String>) -> Option<String> {
        let c = self.cleanup.lock().unwrap();
        match c.plans.get(&id) {
            Some(p) => cleanup::check(p, &running).err(),
            None => Some("Not reviewed.".into()),
        }
    }
}

fn your_file(disk: &Disk, id: NodeId, with_access: bool) -> YourFile {
    use std::os::unix::fs::MetadataExt;
    let path = disk.path(id);
    let m = std::fs::symlink_metadata(&path).ok();
    let n = disk.tree.node(id);
    YourFile {
        path: path.display().to_string(),
        bytes: n.alloc,
        mtime: n.mtime,
        accessed: if with_access {
            files::accessed(&path).unwrap_or(0)
        } else {
            0
        },
        ino: m.map_or(0, |m| m.ino()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;

    struct Collect(Mutex<mpsc::Sender<String>>);
    impl ScanListener for Collect {
        fn on_progress(&self, _: Progress) {}
        fn on_finished(&self, s: ScanSummary) {
            self.0
                .lock()
                .unwrap()
                .send(format!("finished files={}", s.files))
                .unwrap();
        }
        fn on_failed(&self, m: String) {
            self.0.lock().unwrap().send(format!("failed {m}")).unwrap();
        }
    }

    #[test]
    fn start_reports_exactly_one_outcome() {
        let dir = std::env::temp_dir().join(format!("tidemark-ffi-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("f"), b"x").unwrap();
        for (path, want) in [
            (dir.to_string_lossy().into_owned(), "finished files=1"),
            ("/nope/missing".into(), "failed"),
        ] {
            let (tx, rx) = mpsc::channel();
            Scanner::new().start(path, Arc::new(Collect(Mutex::new(tx))));
            let got = rx.recv_timeout(Duration::from_secs(10)).unwrap();
            assert!(got.starts_with(want), "{got}");
            assert!(
                rx.recv_timeout(Duration::from_millis(300)).is_err(),
                "only one outcome"
            );
        }
        std::fs::remove_dir_all(dir).ok();
    }
}
