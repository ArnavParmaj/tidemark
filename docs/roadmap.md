# Roadmap

The order is fixed; there are no dates (**Decided**). Each milestone ends with something you can run and test. Milestones map to GitHub milestones once the repository exists.

## M0: Spikes (prove the risky parts)
From [architecture.md §14](architecture.md):
- [x] `getattrlistbulk` walker vs `du -x`: speed, the private size cost, dataless iCloud files not downloading
- [x] UniFFI async/callback streaming into a SwiftUI test app
- [x] SwiftUI Canvas vs Metal with 5,000 animated shapes
- [x] Sparkle 2 update over an ad-hoc signed app (macOS 14 → 27)
- [x] Full Disk Access probe reliability on macOS 14, 15, 26, 27
- [x] First launch of a downloaded ad-hoc signed app (DMG and tap) on macOS 14 and 27: "Open Anyway" or "is damaged"?

Exit: a short write-up per spike in `docs/spikes/`; adjust the architecture where a spike fails.

**Done.** Outcomes: scanner 6.6× faster than `du` and within 0.01%; packed buffers across UniFFI; Canvas is enough; Sparkle works; signing switched to a self-signed certificate so Full Disk Access survives updates. Not covered: macOS 14/15/26 (no test machines), the Homebrew tap, a self-signed → self-signed Sparkle update.

## M1: Engine skeleton and scanner
- [x] Rust workspace (`core/engine`, `core/ffi`, `core/cli`), CI on every PR
- [x] Scanner: device and mount guards, hard links, the arena tree, cancellation, progress
- [x] Filesystem fixture tests (hard links, clones, sparse files, symlinks, a mounted disk image, permission denied)
- [x] Dev CLI: `tidemark-dev scan <path>` prints a size tree matching `du -x -k`
- [x] Choose the bundle ID: `io.github.arnavparmaj.tidemark`

**Done.** Home folder (1.43 M files) in 6.6 s; totals match `du -x` exactly on static folders; tree uses about 88 bytes per item. A thin UniFFI `Scanner` (start, progress, cancel) is ready for M2.

## M2: Mac app shell and visualizer
- [x] Xcode project, XCFramework build script, Swift 6 strict concurrency
- [x] Onboarding: Full Disk Access flow, reduced mode (the unsigned-app guide moved to the README, DMG and release notes in 0.1; see design.md)
- [x] Overview with the category breakdown (Swift Charts)
- [x] Treemap and sunburst (layout in Rust, Canvas rendering), zoom, morph, hover, Reduce Motion, VoiceOver list

## M3: Rules and safe cleanup
- [x] TOML rule loader, schema, safety lint, fixtures in CI
- [x] Initial rules: caches (tier 1), Xcode/simulators, Android, project folders (tier 2)
- [x] Plan → review screen → guards → Trash/commands → result summary
- [x] Undo log, History screen, restore

## M4: App uninstaller
- [x] App list with sizes and last-used date ("unknown" when not known)
- [x] Leftovers by exact bundle ID; orphan leftovers for removed apps
- [x] Running-app check

## M5: Large, old and duplicate files
- [x] Large (≥ 500 MB, adjustable) and old (≥ 12 months, adjustable) lists with Quick Look
- [x] Duplicates: size → partial hash → full hash; skip iCloud-only files; exclude hard links and clones

## MVP release 0.1
- [x] Release workflow: arm64 build, self-signed certificate signing, DMG with Applications symlink, checksums, Sparkle appcast, GitHub Release
- [x] End-to-end Sparkle update between two self-signed builds; App Translocation detection
- [x] Homebrew tap `homebrew-tidemark`
- [x] README install guide; first-run help in the README, the Homebrew tap and each release's notes (the in-app welcome covers the rest; see design.md)
- [x] README screenshots
- [ ] Usability test with 3 beginners and 3 developers (spec §6 success criteria; script in [usability-test.md](usability-test.md))

## v1 (after 0.1)
- [x] Memory and background usage (simulators, Docker VM, Ollama); graceful quit by default, force quit only for apps that do not quit
- [x] iOS backups (FDA; extra confirmation)
- [x] Mail and Messages attachments (FDA; Messages is look-only)
- [x] Docker and AI models (Ollama, Hugging Face)
- [x] Menu bar indicator with popover (top RAM users, stop actions) and optional low-space reminder

## Later
- [ ] Windows app (WinUI 3) on the same Rust core; Windows research (NTFS, MFT scanning, Recycle Bin)
- [ ] Incremental rescans with FSEvents (moved from v1: a full warm rescan took 9.5 s in spike 1, against a 30 s target)
- [ ] Public CLI
- [ ] Scan history ("what grew since last time")
- [ ] Localization
- [ ] Community rule packs
