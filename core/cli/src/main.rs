//! Developer CLI for the Tidemark engine. Not shipped to users.
//!
//! tidemark-dev scan <path> [--depth N] [--top N] [--threads N] [--du] [--layout]
//! tidemark-dev rules <rules-dir>   (lists what each rule matches in your home folder; read-only)

use std::process::{Command, ExitCode};
use std::sync::Arc;
use std::time::Duration;
use tidemark_engine::{NodeId, ROOT, Scan, Tree, flags};

fn human(b: u64) -> String {
    const U: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut v = b as f64;
    let mut i = 0;
    while v >= 1000.0 && i < U.len() - 1 {
        v /= 1000.0;
        i += 1;
    }
    if i == 0 {
        format!("{b} B")
    } else {
        format!("{v:.1} {}", U[i])
    }
}

fn print_tree(t: &Tree, id: NodeId, depth: usize, max_depth: usize, top: usize) {
    let mut kids: Vec<NodeId> = t.children(id).collect();
    kids.sort_by_key(|&c| std::cmp::Reverse(t.node(c).total));
    let shown = kids.len().min(top);
    for &c in &kids[..shown] {
        let n = t.node(c);
        let mut tag = String::new();
        if n.flags & flags::MOUNT_SKIPPED != 0 {
            tag.push_str("  [other volume, skipped]");
        }
        if n.flags & flags::UNREADABLE != 0 {
            tag.push_str("  [not readable]");
        }
        println!(
            "{:>10}  {}{}{}",
            human(n.total),
            "  ".repeat(depth),
            t.name(c).to_string_lossy(),
            tag
        );
        if depth + 1 < max_depth {
            print_tree(t, c, depth + 1, max_depth, top);
        }
    }
    if kids.len() > shown {
        let rest: u64 = kids[shown..].iter().map(|&c| t.node(c).total).sum();
        println!(
            "{:>10}  {}… {} more",
            human(rest),
            "  ".repeat(depth),
            kids.len() - shown
        );
    }
}

fn arg<T: std::str::FromStr>(args: &[String], flag: &str, default: T) -> T {
    args.iter()
        .position(|a| a == flag)
        .and_then(|i| args.get(i + 1))
        .and_then(|v| v.parse().ok())
        .unwrap_or(default)
}

/// Read-only: scans the home folder, then lists what every rule finds in that scan.
fn rules(dir: &str) -> ExitCode {
    use tidemark_engine::cleanup::findings;
    use tidemark_engine::rules::{Disk, lint, load_dir};
    let rules = match load_dir(std::path::Path::new(dir)) {
        Ok(r) => r,
        Err(e) => {
            eprintln!("{e}");
            return ExitCode::FAILURE;
        }
    };
    for e in lint(&rules) {
        eprintln!("lint: {e}");
    }
    let home = std::path::PathBuf::from(std::env::var("HOME").expect("HOME"));
    let report = match Scan::new().run(&home) {
        Ok(r) => r,
        Err(e) => {
            eprintln!("scan failed: {e}");
            return ExitCode::FAILURE;
        }
    };
    let disk = Disk {
        tree: &report.tree,
        home: &home,
        root: std::path::Path::new("/"),
    };
    let found = findings(&rules, &disk);
    for (i, r) in rules.iter().enumerate() {
        let mine: Vec<_> = found.iter().filter(|f| f.rule == i).collect();
        let bytes: u64 = mine.iter().map(|f| f.bytes).sum();
        println!(
            "{:>10}  {:>4} items  tier {}  {}",
            human(bytes),
            mine.len(),
            r.tier,
            r.id
        );
        for f in mine.iter().take(3) {
            println!("{:>30}{}", "", f.path.display());
        }
    }
    for s in tidemark_engine::simulators::find() {
        println!(
            "{:>10}  tier {}  {}  {}  (simulators: {}, last used {})",
            human(s.bytes),
            tidemark_engine::simulators::TIER,
            s.rule_id,
            s.name,
            s.devices,
            s.last_used.as_deref().unwrap_or("unknown")
        );
    }
    ExitCode::SUCCESS
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().collect();
    if args.get(1).map(String::as_str) == Some("rules") && args.len() == 3 {
        return rules(&args[2]);
    }
    if args.get(1).map(String::as_str) != Some("scan") || args.len() < 3 {
        eprintln!(
            "usage: tidemark-dev scan <path> [--depth N] [--top N] [--threads N] [--du] [--layout]"
        );
        return ExitCode::from(2);
    }
    let root = args[2].clone();
    let scan = Arc::new(Scan::with_threads(arg(&args, "--threads", 0)));

    let ticker = {
        let scan = scan.clone();
        std::thread::spawn(move || {
            loop {
                std::thread::sleep(Duration::from_millis(250));
                if Arc::strong_count(&scan) == 1 {
                    break;
                }
                let p = scan.progress();
                eprint!(
                    "\r\x1b[K{} files, {} …{}",
                    p.files,
                    human(p.bytes),
                    tail(&p.current.to_string_lossy(), 60)
                );
            }
            eprint!("\r\x1b[K");
        })
    };
    let result = scan.run(root.as_ref());
    drop(scan);
    ticker.join().ok();

    let r = match result {
        Ok(r) => r,
        Err(e) => {
            eprintln!("scan failed: {e}");
            return ExitCode::FAILURE;
        }
    };
    let t = &r.tree;
    print_tree(
        t,
        ROOT,
        0,
        arg(&args, "--depth", 2),
        arg(&args, "--top", 10),
    );
    println!();
    println!(
        "total      {} ({} bytes allocated)",
        human(t.node(ROOT).total),
        t.node(ROOT).total
    );
    println!(
        "items      {} files, {} folders, {} tree nodes",
        r.files,
        r.dirs,
        t.len()
    );
    println!("time       {:.2} s", r.elapsed.as_secs_f64());
    println!("memory     {} for the tree", human(t.heap_bytes() as u64));
    println!(
        "unreadable {} folders (grant Full Disk Access to see them)",
        r.unreadable.len()
    );
    if args.iter().any(|a| a == "--layout") {
        let t0 = std::time::Instant::now();
        let cats = tidemark_engine::category::categorize(t);
        let t1 = t0.elapsed();
        let req = tidemark_engine::layout::Request {
            root: ROOT,
            rings: 4,
            min_fraction: 0.002,
            aspect: 1.4,
            free: 0,
            hidden: 0,
        };
        let shapes = tidemark_engine::layout::layout(t, &cats.of, &req);
        let names = [
            "apps",
            "developer",
            "media",
            "documents",
            "caches",
            "icloud",
            "system",
            "other",
        ];
        let mix: Vec<String> = cats
            .totals
            .iter()
            .zip(names)
            .filter(|(b, _)| **b > 0)
            .map(|(b, n)| format!("{n} {}", human(*b)))
            .collect();
        println!(
            "categories {} ({:.1} ms)",
            mix.join(", "),
            t1.as_secs_f64() * 1e3
        );
        println!(
            "layout     {} shapes in {:.1} ms",
            shapes.len(),
            (t0.elapsed() - t1).as_secs_f64() * 1e3
        );
    }
    println!("skipped    {} mount points", r.skipped_mounts.len());
    for s in &r.skipped_mounts {
        println!("           {} ({})", s.path.display(), s.reason);
    }

    if args.iter().any(|a| a == "--du") {
        // du -x counts the same thing in 512-byte blocks: allocated size, hard links once, no other volumes.
        let out = Command::new("du")
            .args(["-x", "-s"])
            .arg(t.root_path())
            .env("BLOCKSIZE", "512")
            .output();
        match out {
            Ok(o) => {
                let s = String::from_utf8_lossy(&o.stdout);
                let du: u64 = s
                    .split_whitespace()
                    .next()
                    .and_then(|v| v.parse().ok())
                    .unwrap_or(0)
                    * 512;
                let ours = t.node(ROOT).total;
                let diff = ours as f64 - du as f64;
                println!(
                    "du -x      {} ({} bytes), difference {:+.4}%",
                    human(du),
                    du,
                    diff / du.max(1) as f64 * 100.0
                );
            }
            Err(e) => eprintln!("could not run du: {e}"),
        }
    }
    ExitCode::SUCCESS
}

fn tail(s: &str, n: usize) -> &str {
    let mut i = s.len().saturating_sub(n);
    while !s.is_char_boundary(i) {
        i += 1;
    }
    &s[i..]
}
