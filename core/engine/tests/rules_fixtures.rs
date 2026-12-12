//! Every rule in `rules/` must pass the safety lint and match exactly what its fixture expects.

use serde::Deserialize;
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use tidemark_engine::Scan;
use tidemark_engine::rules::{Disk, builtin, builtin_files, lint, load_dir, matches};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Expect {
    #[serde(rename = "match")]
    matched: Vec<String>,
    no_match: Vec<String>,
}

fn repo() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .canonicalize()
        .unwrap()
}

#[test]
fn rules_pass_lint() {
    let rules = load_dir(&repo().join("rules")).unwrap();
    assert!(!rules.is_empty());
    let errors = lint(&rules);
    assert!(
        errors.is_empty(),
        "rule lint failed:\n{}",
        errors.join("\n")
    );
}

#[test]
fn rules_match_their_fixtures() {
    let rules = load_dir(&repo().join("rules")).unwrap();
    for r in &rules {
        let fix = repo().join("rules/fixtures").join(&r.id);
        let expect: Expect = toml::from_str(
            &std::fs::read_to_string(fix.join("expect.toml")).unwrap_or_else(|_| {
                panic!("{}: missing rules/fixtures/{}/expect.toml", r.id, r.id)
            }),
        )
        .unwrap();
        assert!(
            !expect.matched.is_empty(),
            "{}: fixture must show at least one match",
            r.id
        );
        assert!(
            !expect.no_match.is_empty(),
            "{}: fixture must show at least one non-match",
            r.id
        );
        for p in expect.matched.iter().chain(&expect.no_match) {
            assert!(
                fix.join(p).symlink_metadata().is_ok(),
                "{}: fixture path {p} does not exist",
                r.id
            );
        }
        // Match on a real scan of the fixture, as the app does on the disk scan.
        let report = Scan::new().run(&fix).unwrap();
        let (home, root) = (fix.join("home"), fix.join("root"));
        let disk = Disk {
            tree: &report.tree,
            home: &home,
            root: &root,
        };
        let got: BTreeSet<String> = matches(r, &disk)
            .iter()
            .map(|(p, _)| p.strip_prefix(&fix).unwrap().to_string_lossy().into_owned())
            .collect();
        let want: BTreeSet<String> = expect.matched.iter().cloned().collect();
        assert_eq!(got, want, "{}: matches differ from expect.toml", r.id);
    }
}

#[test]
fn every_rules_file_is_built_in() {
    let mut files: Vec<String> = std::fs::read_dir(repo().join("rules"))
        .unwrap()
        .filter_map(|e| e.ok()?.file_name().into_string().ok())
        .filter(|n| n.ends_with(".toml"))
        .collect();
    files.sort();
    assert_eq!(
        files,
        builtin_files(),
        "add new rules files to BUILTIN in rules.rs"
    );
    let ids =
        |v: Vec<tidemark_engine::rules::Rule>| v.into_iter().map(|r| r.id).collect::<Vec<_>>();
    assert_eq!(
        ids(builtin()),
        ids(load_dir(&repo().join("rules")).unwrap())
    );
}

#[test]
fn nested_findings_are_listed_once() {
    // A venv inside node_modules: both rules match, only the outer item is offered.
    let home = tempfile::tempdir().unwrap();
    let h = home.path().canonicalize().unwrap();
    let app = h.join("Projects/app");
    std::fs::create_dir_all(app.join("node_modules/pkg/.venv")).unwrap();
    std::fs::write(app.join("package.json"), "{}").unwrap();
    std::fs::write(app.join("node_modules/pkg/.venv/pyvenv.cfg"), "x").unwrap();
    let report = Scan::new().run(&h).unwrap();
    let disk = Disk {
        tree: &report.tree,
        home: &h,
        root: Path::new("/nonexistent"),
    };
    let rules = builtin();
    let found = tidemark_engine::cleanup::findings(&rules, &disk);
    let paths: Vec<_> = found
        .iter()
        .map(|f| f.path.strip_prefix(&h).unwrap().to_path_buf())
        .collect();
    assert_eq!(paths, [PathBuf::from("Projects/app/node_modules")]);
    assert_eq!(rules[found[0].rule].id, "node.modules");
    assert!(found[0].bytes > 0);
}
