//! Every rule in `rules/` must pass the safety lint and match exactly what its fixture expects.

use serde::Deserialize;
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use tidemark_engine::rules::{Roots, lint, load_dir, matches};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Expect {
    #[serde(rename = "match")]
    matched: Vec<String>,
    no_match: Vec<String>,
}

fn repo() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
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
        let (home, root) = (fix.join("home"), fix.join("root"));
        let got: BTreeSet<String> = matches(
            r,
            &Roots {
                home: &home,
                root: &root,
            },
        )
        .iter()
        .map(|p| p.strip_prefix(&fix).unwrap().to_string_lossy().into_owned())
        .collect();
        let want: BTreeSet<String> = expect.matched.iter().cloned().collect();
        assert_eq!(got, want, "{}: matches differ from expect.toml", r.id);
    }
}
