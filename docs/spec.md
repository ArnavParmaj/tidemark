# Phase 2: Product spec

Status: draft for review, December 2026. Builds on [research.md](research.md).

Legend: **Decided** = answered by the project owner. **OPEN — awaiting user decision** = a recommendation only.

## 1. Product in one sentence

A free, open-source Mac app (Windows later) that shows you what is using your disk, explains every item in plain language, and helps you remove what you do not need, safely and reversibly.

## 2. Personas

**Decided:** design beginner-first, with an **Advanced** switch.

### Maya, the beginner
- Has a MacBook with a 256 GB disk and gets "Your disk is almost full" warnings. She does not know what "System Data", "caches" or "Library" mean.
- Wants to know whether it is safe, how much space she will get back, and whether she can undo it.
- Afraid of breaking her Mac or losing photos. Has been burned by scareware ("Your Mac is infected!").
- Success: she frees space in under five minutes and understands what she removed.

### Dev, the power user
- Developer with Xcode, Android Studio, Docker, Node, Python (uv/pip), Ollama and Unity. Loses 50–100 GB to toolchains without noticing.
- Wants exact paths, real sizes (clones and hard links counted correctly), tool-native clean commands, and rules he can read and contribute to.
- Distrusts closed "magic clean" apps.
- Success: he finds and reclaims his 20 GB of stale DerivedData, simulators and `node_modules` in one pass, and he trusts the numbers.

### What the Advanced switch changes
| | Default (beginner) | Advanced |
|---|---|---|
| Labels | "Xcode build leftovers" | `~/Library/Developer/Xcode/DerivedData` + rule ID |
| Sizes | "frees about 4.2 GB" | allocated / private size / item count |
| Views | categories + one visualization | + full file tree, sort and filter, scan log |
| Actions | Trash, native cache commands | same (see section 4.2) |

## 3. Features

### MVP (Decided scope)
1. **Disk visualizer**
   - Whole-disk scan of the Data volume with a progress indicator; partial results stream in while scanning.
   - Treemap and sunburst views, with click to zoom, breadcrumbs, and hover for name, size and category.
   - Category breakdown (donut or bar): Apps, Developer, Caches, Media, Documents, System (explained, not cleanable), Other.
   - "Why the numbers differ" explainer (Finder, Storage settings, this app).
   - Reveal in Finder and Quick Look for any item.
2. **Safe cleanup**
   - Rule-based detection of caches and developer data (section 5), grouped by risk tier.
   - Each item shows what it is, what happens if removed, how to get it back, and estimated space freed.
   - Review screen, then confirm, then perform the action, then a summary of what was freed and what is in the Trash.
3. **App uninstaller**
   - List apps with size and last-used date ("unknown" when Spotlight has none; never guessed).
   - Remove the app and its leftovers matched **only by exact bundle ID** paths.
   - Find leftovers of apps that are already gone (orphans), again by exact bundle ID only.
4. **Large/old files and duplicates**
   - Large files: over a threshold, sorted by size. Old files: not opened for N months.
   - Duplicates: same size, then partial hash, then full hash; never auto-pick which copy to keep.
5. **Permissions and onboarding**: explain Full Disk Access (FDA) and guide the user to grant it; work in a reduced mode without it. First-run guide for opening an unsigned app.
6. **Undo log** with restore from Trash (section 4).

### v1 (Decided: all four extras)
- **RAM and background usage**: booted simulators, Docker VM, Ollama runner, other large processes, each with a plain-language explanation and a safe stop action (`xcrun simctl shutdown`, Docker/Ollama's own stop command, or a graceful quit request to the app). Never kill system processes.
  - **Graceful quit is the default.** Force quit is never offered up front.
  - **Force quit only if the app is stubborn**: it is still running after a graceful quit request and a wait (default 10 s). Then offer force quit with a second confirmation that says unsaved work may be lost. Not offered for processes Tidemark cannot identify as a user app.
- **Backups and attachments**: iOS/iPadOS device backups (`~/Library/Application Support/MobileSync/Backup`), Mail attachments, Messages attachments. Needs FDA. Highest caution tier.
- **Docker and AI models**: Docker images, containers, volumes and build cache through the `docker` CLI; Ollama models through `ollama list` / `ollama rm`; Hugging Face cache (`~/.cache/huggingface`).
- **Menu bar and reminders**: free-space indicator; optional reminder when free space drops below a threshold. Off by default.
  - The reminder is a macOS notification, sent once per drop below 10, 20 (default), 50 or 100 GB, and again only after space has recovered. Both work only while Tidemark is open; its window can be closed.
  - Menu bar popover (no full app window needed) lists the top RAM users with the same explanation and stop actions as the main app. Every stop asks for confirmation.

### Later
- Windows version (Decided: after the Mac MVP).
- Incremental rescans using FSEvents (moved from v1: full rescans already meet the target in section 6).
- Scheduled scans (never scheduled deletion).
- CLI (`tidemark scan`, `tidemark clean --dry-run`) on top of the same core.
- Scan history and "what grew since last time".
- Localization.
- Community rule packs (opt-in).

### Out of scope (never)
- "Speed up your Mac", "RAM cleaner", malware scanning, scare warnings, or auto-cleaning without review.
- Touching SIP-protected or sealed-system paths.
- Telemetry of any kind. **Decided:** none. The only optional network call is an update check.

## 4. Safety model

### 4.1 Principles
1. **Nothing is removed unless the user explicitly ticked it and confirmed.** **Decided:** nothing is pre-selected.
2. **Trash first.** Space is not freed until the Trash is emptied, and the app says so.
3. **Explain before acting**: what, why it exists, what happens if removed, how to get it back.
4. **Rules are data, open for review**: every detection comes from a published rule with an ID.
5. **Fail closed**: if a rule's path pattern resolves to anything unexpected (a symlink leaving its root, a different volume, a SIP path, a path outside the rule's allowed roots), skip it and log it.
6. **Never read file contents during a scan** (iCloud dataless files, privacy). Exception: duplicate hashing, which reads files the user chose to compare. **Decided:** duplicate hashing skips iCloud-only (dataless) files, so it never triggers downloads.

### 4.2 Removal methods (Decided)
| Method | Used for | Undo |
|---|---|---|
| **Move to Trash** (default) | Everything except pure caches with a native command | Restore from the in-app undo log until the Trash is emptied |
| **Native clean command** | Caches owned by a tool: `uv cache clean`, `brew cleanup --prune=all`, `npm cache clean --force`, `xcrun simctl delete unavailable`, `xcrun simctl runtime delete`, `ollama rm`, `docker … rm`, `docker builder prune` | No undo; labelled "rebuilds itself, can't be undone" |

No permanent delete option in the app (Decided: Trash + native commands only).

### 4.3 Risk tiers
| Tier | Name | Examples | UI treatment |
|---|---|---|---|
| 1 | **Safe caches** | uv, pip, npm, bun, Homebrew downloads, browser caches, app caches | Green. One confirmation for the batch. |
| 2 | **Rebuildable developer data** | DerivedData, DeviceSupport, simulators, `node_modules`, `.venv`, build folders, Gradle caches, Android AVDs | Yellow. Says what rebuilding costs ("next build takes longer", "re-download 8 GB"). |
| 3 | **Your data** | Large/old files, duplicates, downloads, iOS backups, attachments | Orange. Reviewed item by item; never batch-selected by category. Quick Look shown first. |
| 4 | **Apps** | App bundles plus leftovers | Red-ish. Shows leftovers individually; the running app must be quit first. |

**Decided:** iOS backups need an extra "I understand" confirmation; other tier 3 items use the normal review screen.

### 4.4 Dry run
- Every cleanup shows a **review screen** that is effectively a dry run: exact paths, sizes and the method for each item.
- Advanced mode can export the plan as a text or JSON file without running it.
- **Decided:** the review screen is the dry run; no separate Simulate button.

### 4.5 Undo log
- Append-only JSON Lines file in `~/Library/Application Support/Tidemark/history/`.
- One entry per action: timestamp, rule ID, original path, Trash path, size, method, result.
- "History" screen: restore any trashed item still in the Trash (moved back to its original path; fails safely if something now exists there).
- **Decided:** keep forever, with a "Clear history" button.

### 4.6 Guards before acting
- The target still exists, has the same inode and has not grown since the scan (otherwise rescan the item).
- The owning app is not running (for app data and app removal).
- For developer data: warn if Xcode, Android Studio, Docker or similar is running.
- Never follow symlinks out of a rule's root; never cross volumes.

### 4.7 Leftovers (Decided)
- Whenever something is removed (an app, a simulator runtime, an emulator, a tool's data), the review screen also lists the **leftovers Tidemark can tie to it** and offers to remove them in the same step.
- Leftovers are **unticked by default** (principle 1) and shown one by one with path and size.
- Matched by **exact identifiers only**, never by similar names: an app's bundle ID (its Application Support, Caches, Containers, Preferences, Saved Application State, Logs and LaunchAgents entries), the simulators that use a runtime, an emulator's `.ini` file.
- Same methods and undo as any other item: Trash with restore, or the tool's own command.

## 5. Data categories and detection rules

Each rule has: `id`, `category`, `tier`, `paths` (globs relative to `~` or absolute), `detect` (conditions such as "contains `package.json` next to it"), `method` (trash or a command), `explain` text, and `rebuild` text. Format and schema are covered in Phase 3.

Paths below are starting points written from Apple and tool documentation; each must be confirmed on a real machine before release.

### Caches (tier 1)
| Rule | Path / detection | Method |
|---|---|---|
| uv | `~/.cache/uv` | `uv cache clean` (if `uv` installed, else Trash) |
| pip | `~/Library/Caches/pip` | `pip cache purge` or Trash |
| npm | `~/.npm/_cacache` | `npm cache clean --force` |
| bun | `~/.bun/install/cache` | `bun pm cache rm` or Trash |
| pnpm | `pnpm store path` | `pnpm store prune` |
| yarn | `~/Library/Caches/Yarn` | `yarn cache clean` or Trash |
| Homebrew | `brew --cache` | `brew cleanup --prune=all` |
| Gradle | `~/.gradle/caches` | Trash (Gradle not running) |
| CocoaPods | `~/Library/Caches/CocoaPods` | `pod cache clean --all` or Trash |
| Browsers | `~/Library/Caches/{Google/Chrome,com.brave.Browser,Firefox}` etc. | Trash (browser quit) |
| App caches | `~/Library/Caches/<bundle-id>` (known apps; unknown shown under "Other app caches") | Trash (app quit) |

### Xcode and Apple dev (tier 2)
| Rule | Path | Method |
|---|---|---|
| DerivedData | `~/Library/Developer/Xcode/DerivedData/*` | Trash |
| DeviceSupport | `~/Library/Developer/Xcode/{iOS,watchOS,tvOS,visionOS} DeviceSupport/*` | Trash (re-copied when a device connects) |
| Archives | `~/Library/Developer/Xcode/Archives/*` | Trash, **tier 3** (needed to symbolicate crashes of shipped builds) |
| Unavailable simulators | via `xcrun simctl list` | `xcrun simctl delete unavailable` |
| Simulator runtimes | separate APFS volumes, invisible to a Data-volume scan; listed via `xcrun simctl runtime list`, sized via `diskutil apfs list` (**Decided: MVP**, after spike 1 found 53 GB) | `xcrun simctl runtime delete <id>` |
| Previews and caches | `~/Library/Developer/Xcode/UserData/Previews`, `~/Library/Caches/com.apple.dt.Xcode` | Trash |
| **Skip** | `~/Library/Developer/CoreDevice/DeviceFS`, `/Library/Developer/CoreSimulator/Volumes/*` | never scanned (virtual or sealed mounts) |

### Android (tier 2)
| Rule | Path | Method |
|---|---|---|
| AVDs | `~/.android/avd/*.avd` (+ `.ini`) | Trash (emulator not running) |
| System images | `~/Library/Android/sdk/system-images/*` | Trash, or `sdkmanager --uninstall` if available |
| Old build tools / platforms | `~/Library/Android/sdk/{build-tools,platforms}/*` older than the newest | Trash, Advanced only |

### Projects (tier 2)
Found by walking user folders (not `~/Library`). A folder is only flagged if a project marker sits next to it:
| Rule | Folder | Marker required |
|---|---|---|
| node_modules | `node_modules` | `package.json` in the parent |
| Python venv | `.venv`, `venv`, `env` | `pyvenv.cfg` inside |
| Next.js / build | `.next`, `dist`, `build`, `out` | a project file (`package.json`, `build.gradle`, `*.xcodeproj`, …) in the parent |
| Rust | `target` | `Cargo.toml` in the parent |
| Gradle project | `.gradle`, `build` | `build.gradle(.kts)` or `settings.gradle(.kts)` |
| Unity | `Library`, `Temp` | `ProjectSettings/ProjectVersion.txt` in the parent |

Nested matches inside an already-matched folder are not listed separately. Each shows "last modified" so stale projects stand out. **Decided:** show all, sorted by staleness; projects modified in the last 14 days get an "active" label.

### AI models and Docker (v1; tier 2, but Docker volumes and containers tier 3)
Ollama (`ollama list` → `ollama rm`), Hugging Face (the whole `~/.cache/huggingface/hub`, Trash: models share files in it), Docker (`docker system df` → `docker image|container|volume rm` for exactly the reviewed items, `docker builder prune` for the build cache; `Docker.raw` shown with its allocated size, not logical size).

### Apps and leftovers (tier 4)
- Apps in `/Applications` and `~/Applications`. Bundle ID read from `Info.plist`.
- Leftovers by exact bundle ID only: `~/Library/{Caches,Containers,HTTPStorages,WebKit,Saved Application State,Application Scripts,Logs}/<id>[.savedState]`, `~/Library/Preferences/<id>.plist`, `~/Library/Application Support/<id>`, `~/Library/Group Containers/*.<id>` (exact suffix match).
- `Application Support/<App Name>` matched by exact app name only, and shown unticked with a note that it may be shared.
- Apple apps in `/System/Applications` are never offered.

### Your data (tier 3)
- **Large files**: **Decided:** 500 MB by default, adjustable.
- **Old files**: not opened in 12 months (recommended default; adjustable) and not changed since. **Decided:** only files of 100 MB or more by default (adjustable); without a floor the list is millions of small files. "Last opened" uses `kMDItemLastUsedDate`, falling back to the access time; shown as "unknown" when neither exists.
- **Duplicates**: files ≥ 1 MB by default; size, then first/last 64 KB hash, then full hash; hard links and APFS clones are **not** duplicates (they share storage) and are excluded. The full hash is SHA-256. At least one copy of each group must stay unticked, and removal is refused if the copy that stays has changed since the review.
- **Where** (**Decided:** safe parts only): the home folder, or the scanned folder or drive, without `~/Library`, `~/Applications`, hidden folders (`.git`, `.Trash`, toolchains), `node_modules`, folders marked `.tidemark-ignore` and the inside of packages (apps, photo and music libraries, projects).
- **Downloads**: `~/Downloads` items older than N months (installers `.dmg`/`.pkg`/`.zip` highlighted).
- **iOS backups, Mail/Messages attachments** (v1, needs FDA).

### System (informational only, never cleaned)
Snapshots (`tmutil listlocalsnapshots /`), purgeable estimate, "System Data" explainer, sealed system volume, VM swap. The app explains these and links to the right Apple setting instead of acting.

## 6. Success metrics (no telemetry; measured in usability tests and issues)
- A first-time user frees space in under 5 minutes without help.
- Zero reports of data loss attributed to a rule.
- **Decided:** a warm rescan of a 500 GB SSD with 2 million files takes under 30 seconds (measured 9.5 s on M4 in spike 1). The first, cold scan may take longer (72 s measured) and must stream results live while it runs.
- Sizes match `du -x -k` within 1% on test folders (after accounting for clones and hard links).

## 7. Decisions log
All Phase 2 questions were answered by the project owner on 2026-12-11 (see the **Decided** notes above). No open items remain in this document.
