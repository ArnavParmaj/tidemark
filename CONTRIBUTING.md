# Contributing to Tidemark

Thanks for helping! Tidemark is meant to be friendly to first-time contributors. If anything here is unclear, open an issue and ask; that is a contribution too.

## Ways to help

- **Report a bug** or a wrong size: use the Bug report template.
- **Suggest a cleanup rule** for a tool or app that wastes space: use the Cleanup rule template, or add the rule yourself (see below).
- **Improve the docs**, explanations or translations.
- **Work on the code**: look for issues labelled `good first issue` or `help wanted`.

Please open an issue before starting a large change, so we can agree on the approach first.

## Project layout

```
core/      Rust engine (scanner, rules, cleanup planner, layout)
rules/     Cleanup rules (TOML) with test fixtures
apps/      Native apps (macos/ now, windows/ later)
docs/      Research, spec, architecture, roadmap
```

## Building from source

1. Install Rust with [rustup](https://rustup.rs). The exact version is pinned in `rust-toolchain.toml` and installed automatically.
2. Build and test the engine:
   ```bash
   cd core
   cargo test
   ```
3. Try the developer CLI on any folder (it only reads, never changes anything):
   ```bash
   cargo run --release -p tidemark-dev -- scan ~/Downloads --depth 2 --du
   ```
   `--du` compares the total with macOS's `du -x` command.
4. Build the Mac app (Xcode 16 or later, Apple silicon):
   ```bash
   brew install xcodegen
   cd apps/macos
   xcodegen generate
   open Tidemark.xcodeproj
   ```
   Xcode builds the Rust engine itself (`scripts/build-xcframework.sh`). Builds are unsigned by default. To keep Full Disk Access across rebuilds, sign with a stable certificate: create `apps/macos/Config/Local.xcconfig` (it is gitignored) with `CODE_SIGN_IDENTITY = <your certificate's SHA-1>`.

## Adding a cleanup rule

Rules live in `rules/*.toml`. Each rule must:

1. Have a unique `id` (`area.thing`, for example `xcode.derived-data`).
2. Pick the lowest honest risk `tier` (1 safe cache, 2 rebuildable developer data, 3 user data, 4 apps).
3. Explain in plain language **what it is** (`explain`) and **how to get it back** (`rebuild`).
4. Prefer the tool's own clean command when one exists (for example `uv cache clean`).
5. Include a fixture under `rules/fixtures/<id>/` showing what must match and what must not.
   Then check it on a real Mac (read-only; nothing is changed): `cargo run --release -p tidemark-dev -- rules ../rules` from `core/`.
6. Cite where the path comes from (official docs, the tool's source or a reproducible test) in the PR.

**Write rules yourself.** Do not copy rule lists or code from other cleaners (many are GPL or have other licenses that are incompatible with MIT). Reading them for ideas is fine.

`cargo test` (run in CI) parses every rule strictly (unknown fields fail), runs a safety lint (allowed roots only, no broad wildcards, tier 1 only for caches, commands only from the allowlist) and checks each rule against its fixture.

## Safety rules for all code

- Nothing may be removed unless the user selected it and confirmed it.
- Default to the Trash. Record every action in the undo log before taking it.
- Never read file contents during a scan, never follow symlinks, never cross volumes.
- Tests must never touch the real home folder; use the temp-directory fixtures.

## Pull requests

- Keep each PR focused on one thing.
- Run the checks locally (`cargo fmt`, `cargo clippy`, `cargo test`, and the Xcode tests once they exist).
- Fill in the PR template, including how you tested.
- Be kind in reviews. See the [Code of Conduct](CODE_OF_CONDUCT.md).

By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE).
