# Phase 3: Architecture and tech stack

Status: draft for review, December 2026. Builds on [research.md](research.md) and [spec.md](spec.md).

Legend: **Decided** = answered by the project owner. **OPEN — awaiting user decision** = a recommendation only. **[spike]** = must be prototyped before we rely on it.

## 1. Decisions so far

| Topic | Decision |
|---|---|
| Platforms | macOS 14+ on **Apple silicon only**; Windows after the Mac MVP |
| UI | **Native UI per OS**: SwiftUI on macOS, WinUI 3 on Windows (later) |
| Engine | **Shared Rust core** (scanner, rules, cleanup planner and executor, layout math) |
| Bridge | **UniFFI**: generates Swift bindings now and C# bindings later |
| Visualizations | **Custom-drawn**, animated treemap and sunburst |
| Rule format | **TOML**, validated against a schema in CI |
| Privileged helper | **None** in the MVP |
| Signing | **Stable self-signed code-signing certificate** (no Apple Developer Program). Changed from ad-hoc after spike 4: ad-hoc builds lose Full Disk Access on every update. |
| Distribution | **DMG on GitHub Releases** + **our own Homebrew tap** |
| Updates | **Sparkle 2** with our own EdDSA key |
| Telemetry | None |
| Bundle ID | **`io.github.arnavparmaj.tidemark`** (decided in M1) |
| Rust toolchain | Pinned in `rust-toolchain.toml` (1.93.1); bumped deliberately |

Why this stack: the owner wants native look, feel and smoothness on both platforms, plus one shared engine. A web UI (Tauri) was considered and rejected because scrolling, text, menus and accessibility still feel like a web page. The cost we accept is building two UIs. The Rust core keeps the hard, safety-critical part (what to scan, what is safe, how to remove) written and tested once.

## 2. High-level structure

```
┌──────────────────────────── macOS app (SwiftUI) ────────────────────────────┐
│  Onboarding · Overview · Visualizer (Canvas/Metal) · Cleanup · Apps ·        │
│  Large/Old/Dupes · History · Settings                                         │
│  AppModel (@Observable, @MainActor)  ←  async streams of scan progress        │
└───────────────────────────────┬──────────────────────────────────────────────┘
                                │ UniFFI-generated Swift package (XCFramework)
┌───────────────────────────────┴──────────── Rust core ───────────────────────┐
│ scan       — parallel walker, getattrlistbulk, device and mount guards        │
│ tree       — compact arena of nodes, sizes, aggregation, queries              │
│ rules      — TOML loader, schema validation, matcher                          │
│ plan       — turns selected items into an action plan (review screen data)    │
│ exec       — guards, Trash/commands, undo log, restore                        │
│ layout     — squarified treemap and sunburst geometry (shared by both UIs)    │
│ dupes      — size → partial hash → full hash                                  │
│ platform   — trait per OS: macos.rs now, windows.rs later                      │
└──────────────────────────────────────────────────────────────────────────────┘
          rules/*.toml (shipped inside the app, community-editable)
```

## 3. Repository layout

```
/
├─ core/                 Rust workspace
│  ├─ engine/            scan, tree, rules, plan, exec, layout, dupes, platform
│  ├─ ffi/               UniFFI interface crate (thin; no logic)
│  └─ cli/               dev-only CLI for tests and debugging (scan, plan --dry-run)
├─ rules/                *.toml cleanup rules + fixtures per rule
├─ apps/
│  ├─ macos/             Xcode project (SwiftUI), imports the generated package
│  └─ windows/           later (WinUI 3)
├─ docs/
├─ scripts/              build-xcframework.sh, make-dmg.sh, release helpers
└─ .github/              workflows, issue and PR templates
```

The CLI is a development tool only (the spec lists a public CLI as "later"). It lets us test the engine without the UI.

## 4. Scanner engine (Rust)

- **Root**: `/System/Volumes/Data` for a whole-disk scan, or any folder the user picks. The root's volume must be local: APFS, HFS+, or exFAT, FAT or NTFS (common on external drives). Network shares are refused, since walking them file by file is very slow. Paths are shown in their user-facing form (`/Users/…`, not `/System/Volumes/Data/Users/…`).
- **Walk**: a work-stealing pool (for example with `rayon` or a crossbeam deque), one directory per task. Each worker reads entries with `getattrlistbulk` and requests name, type, `ATTR_FILE_ALLOCSIZE`, link count, inode, device, flags (dataless) and modification date. `fts` is used as a fallback and as the oracle in tests.
- **Guards**:
  - Never cross a device: compare `st_dev` against the root.
  - `statfs` on each mount point: never enter another volume (any mount point inside the root is skipped and labelled with its filesystem), so a scanned drive stays one filesystem throughout.
  - Never follow symlinks.
  - Skip the sealed system volume and SIP paths.
  - On permission denied, record the folder as "not visible (needs Full Disk Access)" rather than failing.
- **Sizes**: the allocated size is summed upward. Hard links (`nlink > 1`) are counted once per `(dev, inode)`. Dataless (iCloud) files count as 0. The private size (`ATTR_CMNEXT_PRIVATESIZE`) is fetched lazily for cleanup candidates only. **[spike]** on cost and accuracy.
- **Tree storage**: a flat arena (`Vec<Node>`), where each node holds a parent index, the name interned in a string pool, size, flags and a child range. The target is under 100 bytes per node, so 3 million nodes fit in about 300 MB at most. **[spike]** on the real figure.
- **Streaming**: the core pushes progress (files counted, bytes, current path) and partial top-level totals through a UniFFI callback or an async stream about every 100 ms. **[spike]** to confirm UniFFI's async and callback support fits.
- **Cancellation**: a shared cancel flag, checked per directory.

## 5. Rules engine

- Rules are TOML files in `rules/`, grouped by area (`xcode.toml`, `node.toml`, `browsers.toml`, …). They are compiled into the app bundle at build time; there are no remote rule downloads in the MVP.
- Example:

```toml
[[rule]]
id       = "xcode.derived-data"
name     = "Xcode build leftovers (DerivedData)"
category = "developer"
tier     = 2
paths    = ["~/Library/Developer/Xcode/DerivedData/*"]
method   = "trash"
requires_not_running = ["com.apple.dt.Xcode"]
explain  = "Temporary build files Xcode creates for every project you open."
rebuild  = "Xcode recreates them on the next build, which takes longer the first time."
docs     = "https://developer.apple.com/documentation/xcode"

[[rule]]
id       = "node.modules"
category = "projects"
tier     = 2
find     = { dir_names = ["node_modules"], sibling = ["package.json"] }
method   = "trash"
explain  = "Packages downloaded for a JavaScript project."
rebuild  = "Run `npm install` (or pnpm/yarn/bun) in the project to get them back."

[[rule]]
id       = "uv.cache"
tier     = 1
paths    = ["~/.cache/uv"]
method   = { command = ["uv", "cache", "clean"], fallback = "trash" }
```

- **Validation**: rules parse into typed Rust structs that reject unknown fields, so the structs are the schema (`core/engine/src/rules.rs`; no separate JSON Schema). A safety lint runs in `cargo test`:
  - Paths must stay under allowed roots (`~`, `/Applications`, `~/Applications`).
  - No bare wildcards at a root (for example `~/Library/*` is rejected).
  - Tier 1 rules may only target cache-like locations.
  - Commands must be on an allowlist of executables.
- **Fixtures**: each rule ships a small fixture tree under `rules/fixtures/<id>/` with what must match and what must not. CI runs every rule against its fixtures.
- **Matching**: rules compile into a path-prefix index plus `find` matchers evaluated during the scan, so there is no second pass over the disk.
- **App leftovers** are a built-in matcher (exact bundle ID paths), not TOML, because they depend on the installed apps.
- **Simulators** are a built-in matcher too (`core/engine/src/simulators.rs`): runtimes sit on separate APFS volumes and unavailable simulators can't be told apart by path, so both come from `xcrun simctl … -j`, each with its exact `xcrun simctl … delete` command.

## 6. Cleanup: plan, execute, undo

1. **Plan**: the selected items become a list of `Action { rule_id, paths, method, est_freed, tier, warnings }`. This is exactly what the review screen shows (the dry run).
2. **Guards** for each action at execution time:
   - The item still exists with the same inode and size within tolerance.
   - It is still inside the rule's root.
   - The owning app is not running (checked through `NSWorkspace` on the Swift side and passed in).
   - Extra confirmation flag for iOS backups.
3. **Execute**:
   - Trash through `NSFileManager.trashItem` (Swift side, because it gives the resulting URL) or `/usr/bin/trash` as a fallback.
   - Commands through `std::process::Command` with a fixed argument list, no shell, and a timeout; output is captured for the log.
4. **Undo log**: append-only JSON Lines in `~/Library/Application Support/Tidemark/history/`. Restore moves the item from its Trash path back to the original path and refuses if the destination already exists.
5. **Result**: bytes moved to the Trash, bytes freed by commands, failures, and a reminder that space is freed when the Trash is emptied.

## 7. Permissions and onboarding

1. **Welcome**: what the app does and never does (no auto-delete, no telemetry).
2. **First launch of an unsigned app**: our README and DMG background show how to allow it in System Settings → Privacy & Security, before the user even gets there.
3. **Full Disk Access**: explain why, with a screenshot. Open `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`. Re-check when the app becomes active by probing a few protected paths. Accept that the probe can wrongly report "not granted", and let the user continue anyway.
4. **Reduced mode** without FDA: scan what is visible and show greyed "hidden from us" blocks with a Grant button.
5. No other permissions in the MVP. Automation and Accessibility permissions are never requested.

## 8. Visualization (SwiftUI)

- **Layout in Rust** (`layout` module): squarified treemap and sunburst partition geometry for the current zoom root. Small items are merged into "smaller items". About 2,000–5,000 shapes are returned per frame target. Shared with Windows later.
- **Rendering in SwiftUI `Canvas`** (verified in [spike 3](spikes/03-rendering.md): 20,000 animated shapes at 120 Hz on M4; `drawingGroup()`/Metal not needed). Cap visible shapes at about 10,000.
- **Motion**:
  - Spring zoom into a block, and morphing between the treemap and the sunburst (interpolating geometry by node ID).
  - Hover highlight; colors by category with system-adaptive light and dark palettes.
  - Respects the Reduce Motion setting.
- **Accessibility**: a parallel accessible list (VoiceOver reads the "Name, size, category" hierarchy); full keyboard navigation (arrows, Return to zoom, Escape to zoom out).
- **Category charts**: Swift Charts (donut and bars). These are small datasets, so Charts is fine there.

## 9. Concurrency and the app model

- Rust core: its own thread pool, never on the main thread.
- Swift: `@MainActor @Observable AppModel`. Scan progress arrives as an `AsyncStream` and is throttled before updating the UI. Heavy queries (layout, filters) run off the main actor.
- Swift 6 language mode with strict concurrency.

### Memory screen (v1)
- `MemoryModel` reads the user's own processes with `libproc` (`ri_phys_footprint`, the figure Activity Monitor shows) every 3 s, only while the screen is open. Other users' and core macOS processes can't be read without root, so they are not listed.
- Helpers and virtual machines count towards the app macOS holds responsible for them. That lookup is a private function, loaded at run time; without it, helpers become rows of their own.
- `MemoryModel.rows` alone decides what can be stopped: simulators (`simctl shutdown`), Docker (`docker desktop stop`), Ollama's loaded models (`ollama stop`) and apps the user opened. Everything else has no action. Force quit needs a quit request that was ignored for 10 s.
- `ollama ps` runs only while Ollama is running: the command starts Ollama otherwise.

### Menu bar (v1)
- `FreeSpace` reads the startup disk's free space once a minute, only while the indicator or the reminder is on. It is separate from `AppModel.capacityFree`, which must stay as it was at the scan or the chart's numbers drift.
- The popover has its own `MemoryModel`, so a question asked there doesn't also open in the window. It asks inside the popover, because an alert would take the focus and close it.
- The reminder uses `UserNotifications`. macOS 27 also asks for permission for self-signed builds, but refuses any app that runs from a temporary folder without asking. When notifications are refused, Settings says so; the menu bar icon and popover also show low space, if the indicator is on.

### Device backups (v1)
- `BackupsModel` lists the folders in `~/Library/Application Support/MobileSync/Backup` and reads only `Info.plist`, `Manifest.plist` and `Status.plist` at the top of each. A folder it may not read shows as locked, never as empty; a linked backup folder is not followed.
- Removal is one backup per review, to the Trash, with an "I understand" tick that `CleanupModel.clean` enforces as well as the button.
- Refused while `AppleMobileBackup` (or `idevicebackup2`) runs, and for backups whose `SnapshotState` is not `finished`. Both are checked again right before the move.

### Mail and Messages attachments (v1)
- `AttachmentsModel` lists the 200 largest files in Mail's `Mail Downloads` folder and in `~/Library/Messages/Attachments`, by name, size and date only. Without Full Disk Access it doesn't touch either folder.
- Only Mail's downloads can be removed: they are copies made when an attachment was opened. Mail must be quit first, and the review warns that edits made to a copy exist only there.
- Messages' attachments, and those inside Mail's own store, have no remove action: they may be the only copy, and the apps' databases point at them.

### Docker, Ollama and Hugging Face (v1)
- **Docker and Ollama** are a built-in matcher (`core/engine/src/tools.rs`), like simulators: their data is not separate files on this Mac. Neither tool is ever started just to list it.
- **Exact items, not `prune`**: `docker image|container|volume rm` with the reviewed names, so nothing that appeared since is removed, and never with `--force`, so Docker's own refusal of anything in use is the last guard. Only the build cache uses `builder prune`.
- **This Mac only**: a Docker context that isn't a local socket is refused, and every command names the context that was listed.
- **One item per image or model, with all its names**: removing one of several names frees nothing. Image tags come from `docker image ls`, because `docker system df` shows only one; Ollama names with the same ID are one model.
- Only what nothing uses is offered. A missing or unknown "in use" field offers nothing.
- **Volumes and stopped containers are tier 3** and need the "I understand" tick (`CleanItem.needsTick`), as does anything of tier 3 without an undo.
- **Hugging Face** is a TOML rule for the whole `hub` folder: newer versions share files between models in `hub/blobs`, so a single model's folder can't be removed on its own.

## 10. Testing strategy

| Layer | What | How |
|---|---|---|
| Rust unit | sizes, hard links, aggregation, layout math | `cargo test`, property tests (`proptest`) for layout invariants (areas sum, no overlap) |
| Filesystem fixtures | hard links, `cp -c` clones, sparse files, symlinks escaping a root, nested `node_modules`, a mounted disk image to test the device boundary, permission-denied folders | built at test time in a temp dir; `hdiutil` for mount tests (macOS CI only) |
| Oracle | totals vs `du -x -k` and an `fts` walk | integration test |
| Rules | every rule against its fixtures; schema validation; safety lint | `cargo test` + CI job |
| Executor | Trash, restore, guards refuse changed items, commands time out | temp dirs; commands stubbed by fake executables on `PATH` |
| Swift | AppModel logic, formatting | Swift Testing |
| UI | onboarding, scan → clean → undo happy path | XCUITest, small set |
| Performance | scan of a generated 1-million-file tree; frame time while zooming | `cargo bench` (criterion), Instruments manually before releases |

Rule: **no test touches the real home folder.** The engine takes its home root as a parameter.

## 11. CI and release (GitHub Actions)

- **On every PR** (macOS runner): `cargo fmt --check`, `cargo clippy -D warnings`, `cargo test`, rule schema and fixture checks, build the XCFramework, `xcodebuild test`.
- **On a version tag**:
  1. Build the Rust core for arm64 only (**Decided:** Apple silicon only; no Intel build).
  2. Build the app, sign it with our self-signed certificate (private key from a GitHub secret, imported into a temporary CI keychain) as the last step, run `codesign --verify --strict`, and package a DMG that includes an `Applications` symlink.
  3. Sign the update with Sparkle's EdDSA key (private key stored as a GitHub secret) and update `appcast.xml`.
  4. Create the GitHub Release with the DMG and checksums.
  5. Bump the cask in our tap repository (`homebrew-tidemark`). For now this is a manual step in [releasing.md](releasing.md).
- **Supply chain**: pin actions by commit SHA, enable Dependabot, run `cargo deny` (licenses and advisories), and publish SHA-256 checksums.

## 12. Signing, Gatekeeper and updates

- **Self-signed signing** (decided after [spike 4](spikes/04-sparkle-updates.md)): a long-lived (about 20 years) self-signed code-signing certificate gives the app a stable designated requirement (bundle ID + certificate hash), so Full Disk Access survives updates. Gatekeeper shows the same "could not verify" warning as an ad-hoc app, and **Open Anyway** works ([spike 6](spikes/06-gatekeeper-first-launch.md)). The private key is a GitHub Actions secret; if it is ever lost, users re-grant Full Disk Access once. Downloaded apps are quarantined, so users approve the app once in Privacy & Security.
- **Homebrew tap**: our own tap, outside `homebrew/cask`. Homebrew's Gatekeeper requirement is documented for official casks ([Homebrew docs](https://docs.brew.sh/Acceptable-Casks)); in Homebrew 7 that check runs only in `brew audit`, and installing from our tap works (tested 2026-12-16, [spike 6](spikes/06-gatekeeper-first-launch.md)). Since Homebrew 6 users must `brew trust` a tap ([Homebrew 6.0](https://brew.sh/2026/06/11/homebrew-6.0.0/)), and they still have to allow the app once.
- **Sparkle 2**: verified in [spike 4](spikes/04-sparkle-updates.md). Updates verify with our EdDSA key, install without a new Gatekeeper prompt, and need the app to run from `/Applications`: the app detects App Translocation and asks the user to move it. Still to test: an end-to-end update between two self-signed builds (M5).
- If the owner later joins the Apple Developer Program, only the release workflow changes (Developer ID signing + notarization), and the official Homebrew cask becomes possible.

## 13. Security notes

- No network access except the Sparkle update check.
- No shell: every command runs with a fixed argument array from an allowlist.
- Rules cannot reach outside allowed roots, and the executor re-checks this at execution time.
- The undo log and settings live in the user's Library and are never uploaded.
- Panics in the Rust core are caught at the FFI boundary and returned to Swift as errors, so a bug cannot crash the app halfway through an operation. The executor writes each undo-log entry before moving the next item.

## 14. Spikes before the MVP build (done in M0; see [docs/spikes/](spikes/))

1. getattrlistbulk walker: speed on a real disk vs `du`; the private size cost; dataless files not triggering downloads.
2. UniFFI async/callback streaming into SwiftUI.
3. Canvas vs Metal with 5,000 animated shapes.
4. Sparkle updates with an ad-hoc signed app.
5. Full Disk Access probe reliability on macOS 14, 15, 26 and 27.
6. First launch of a downloaded, quarantined, ad-hoc signed app (DMG and our tap after `brew trust`) on macOS 14 and 27: does the user get "Open Anyway" or "is damaged"? This decides the first-run guide.

## 15. Open decisions
None. All Phase 3 questions were answered by the project owner on 2026-12-11.
