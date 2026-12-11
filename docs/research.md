# Phase 1: Research

Status: draft for review, December 2026. Target platform: macOS 27 (Darwin 27).

Every choice in this document is a **recommendation**, not a decision. Items marked **OPEN — awaiting user decision** stay open until the project owner answers.

This document covers what exists today, what modern macOS allows a storage cleaner to do, how to scan quickly and correctly, and how to visualize the results. Phase 2 (spec), Phase 3 (architecture) and Phase 4 (open-source setup) build on it.

Claims marked **[verified]** were checked on a macOS 27.2 machine. Claims marked **[spike]** are plausible but must be tested before we rely on them.

---

## 1. Competitors and prior art

| Tool | Type | License | Strengths | Weaknesses |
|---|---|---|---|---|
| **CleanMyMac** (MacPaw) | All-in-one cleaner GUI | Proprietary, subscription (about $40/yr) | Polished, guided UI for beginners, broad junk categories | Subscription, opaque "smart" cleaning, cancellation complaints, old lifetime licenses end with macOS Tahoe, malware impersonating its download page ([GetApp](https://www.getapp.com/operations-management-software/a/cleanmymac-x/), [Nektony review](https://nektony.com/reviews/cleanmymac-review)) |
| **DaisyDisk** | Disk visualizer | Proprietary, about $10 | Beautiful interactive sunburst, fast scan, collector-style deletion | Paid, no knowledge of what is safe to delete, no dev-tool awareness ([comparison](https://cleanmymac.com/blog/daisydisk-alternative)) |
| **GrandPerspective** | Treemap visualizer | GPL-2.0+ ([SourceForge](https://sourceforge.net/projects/grandperspectiv/)) | Free, long-lived, dense treemap | Dated UI, no explanations, no cleanup guidance |
| **OmniDiskSweeper** | Sorted size list | Freeware ([Wikipedia](https://en.wikipedia.org/wiki/OmniDiskSweeper)) | Simple, fast, honest | Text only, no context, deletes directly; the developer says it cannot show snapshot or purgeable sizes ([Omni forum](https://discourse.omnigroup.com/t/why-does-omnidisksweeper-report-different-amounts-of-free-space-than-about-this-mac-what-is-purgeable-space/42843)) |
| **AppCleaner** (FreeMacSoft) | App uninstaller | Freeware, closed source (unverified) | Drag-to-uninstall, finds leftovers | Leftover matching is heuristic, no storage overview |
| **Pearcleaner** | App uninstaller and more | Apache-2.0 with Commons Clause ([repo](https://github.com/alienator88/Pearcleaner)); GitHub reports `NOASSERTION`. Commons Clause bars selling it, so it is **not OSI open source** | Modern SwiftUI, orphan-file search, Homebrew management, App Lipo, `pear` CLI, about 15k stars | App-focused; no whole-disk visualization |
| **Mole** (tw93) | CLI cleaner, analyzer and uninstaller | GPL-3.0 ([repo](https://github.com/tw93/Mole), about 78k stars, active) | Huge rule set, `--dry-run`, Homebrew install, covers dev artifacts | Terminal-only (a separate paid GUI exists), intimidating for beginners |
| **DevCleaner for Xcode** | Xcode cleanup GUI | GPL-3.0 ([repo](https://github.com/vashpan/xcode-dev-cleaner)) | Knows DerivedData, Archives, DeviceSupport, simulators | Xcode only |
| **ncdu / dust / gdu** | Terminal analyzers | MIT / Apache-2.0 / MIT | gdu is very fast because it scans directories in parallel (about 8x faster than ncdu on SSD in [its own benchmark](https://github.com/dundee/gdu)); ncdu is the classic | Terminal-only, Linux-centric, unaware of APFS clones and snapshots |
| **macOS Storage settings** | Built in | — | Free, trusted, "Recommendations" (Optimize Storage, empty Trash automatically) | "System Data" is an unexplained remainder; no drill-down; no dev data ([Eclectic Light](https://eclecticlight.co/2025/02/11/what-is-system-data-in-storage-settings/)) |

**New SwiftUI analyzers from 2025–2026** (small but growing): Radix (MIT, sunburst plus treemap; [itechguides](https://www.itechguides.com/products/radix/)), MacSift (MIT, groups files by app, moves them to the Trash; [repo](https://github.com/Lcharvol/MacSift)), ClearDisk (MIT, menu bar app for dev caches, unsigned; [repo](https://github.com/bysiber/cleardisk)), Spacie (license unclear; [repo](https://github.com/AlexGladkov/Spacie)), and MacDirStat. The space is crowded with analyzers. It is not crowded with apps that are both **trustworthy and educational**.

### License constraint for us
If we choose MIT or Apache-2.0, we **cannot copy rule lists or code** from Mole, DevCleaner or GrandPerspective (all GPL) or Pearcleaner (Commons Clause). We can read them for ideas and write our own rules from first principles and from Apple and tool documentation. Phase 4 decides the license.

### Gaps an open-source app can fill
1. **It explains before it deletes.** Every item says what it is, who created it, what happens if it is removed, and how to get it back. No current tool teaches this to beginners.
2. **One app that understands both kinds of data.** It sees the whole disk visually (like DaisyDisk) and knows what each category means (like Mole and DevCleaner). Today you need three tools.
3. **Honest numbers.** It reports bytes actually freed, which accounts for clones, snapshots and the Trash, and it explains why Finder, `du` and Storage settings disagree.
4. **A safety model you can audit.** Trash by default, dry run, an undo log with original paths, and rules shipped as plain data files the community can review in pull requests.
5. **Developer-aware cleanup** that uses each tool's own clean command (`uv cache clean`, `brew cleanup`, `xcrun simctl delete unavailable`, `ollama rm`, `docker system prune`) instead of deleting raw folders.
6. **Free and permissive,** with no subscription and no upsell.

---

## 2. macOS technical constraints

### 2.1 Full Disk Access (TCC)
- Without Full Disk Access (FDA), the scan cannot see Mail, Messages, Safari data, other apps' containers, and more. A cleaner needs FDA to show the whole picture.
- **There is no API to check for FDA** ([Apple DTS, Quinn](https://developer.apple.com/forums/thread/114452)). The usual approach is to try to read a TCC-protected path. This gives false negatives on some systems. Reading `TCC.db` directly is reported to fail on macOS 27 even when FDA is granted ([forum](https://developer.apple.com/forums/thread/841091)).
- Plan: probe a few protected paths and treat "probably not granted" as a soft state. Onboarding deep-links to the Privacy & Security pane and re-checks when the app becomes active again. The app must stay useful without FDA (it scans what it can and labels what it cannot see).

### 2.2 App Sandbox and the Mac App Store
- A sandboxed app cannot use FDA to escape the sandbox, and the App Store rejects workarounds such as helpers outside the sandbox ([forum](https://developer.apple.com/forums/thread/124895), [forum](https://developer.apple.com/forums/thread/807142)). A whole-disk cleaner therefore **cannot ship on the Mac App Store**.
- Distribution options: Developer ID signing + notarization, published through GitHub Releases and a Homebrew cask (recommended), or unsigned builds that users must manually allow. **Decided by user: unsigned** (see the answers in section 6).
- **Homebrew requires notarization.** Homebrew 5.0 deprecated casks that fail Gatekeeper and scheduled them to be disabled on 2026-09-01; casks now carry `disable_reason: fails_gatekeeper_check` ([Homebrew 5.0](https://brew.sh/2025/11/12/homebrew-5.0.0), [6.0](https://brew.sh/2026/06/11/homebrew-6.0.0/), [Acceptable Casks](https://docs.brew.sh/Acceptable-Casks)). `--no-quarantine` was removed. So an unsigned app **cannot be in the official `homebrew/cask`**. **Decided by user:** no Apple Developer Program; ship an unsigned DMG on GitHub Releases plus our own Homebrew tap (see architecture.md §12).

### 2.3 APFS specifics
- **Firmlinks** [verified]: `/usr/share/firmlinks` maps `/Users`, `/Applications`, `/Library`, `/private`, `/opt`, `/usr/local` and others from the read-only sealed system volume to the Data volume. A scan of `/` can reach the same data twice: once through the firmlinks and once through `/System/Volumes/Data`. Suggested fix: scan the Data volume (`/System/Volumes/Data`) as the root and map paths back to their user-facing form for display. Phase 3 confirms this.
- **Clones**: an APFS clone shares blocks with its source. Finder's "on disk" size ignores sharing ([Eclectic Light, 2026](https://eclecticlight.co/2026/09/05/when-the-finders-size-on-disk-is-misleading/)). Deleting one clone frees almost nothing. The kernel exposes `ATTR_CMNEXT_PRIVATESIZE`, the bytes that would be freed if the file were deleted ([xnu man page](https://keith.github.io/xcode-man-pages/getattrlist.2), [example gist](https://gist.github.com/dreness/08213395aef006720bd1fd9022d2a86e)). **[spike]**: confirm cost and accuracy at scale.
- **Sparse files**: the logical size can be far larger than what is allocated. Docker's `Docker.raw` shows 64 GB in `ls -l` but may use 2 GB, and it does not shrink after pruning until TRIM runs ([Docker docs](https://docs.docker.com/desktop/troubleshoot-and-support/faqs/macfaqs/)). We always use the **allocated** size, never the logical size.
- **Snapshots**: local Time Machine snapshots count as **used** space, not purgeable, and no file walker can see them ([Eclectic Light](https://eclecticlight.co/2026/08/24/arent-snapshots-purgeable/), [Michael Tsai](https://mjtsai.com/blog/?p=53035)). Deleted files that are still held by a snapshot free nothing until the snapshot is gone. List them with `tmutil listlocalsnapshots /` or `diskutil apfs listSnapshots`. Neither shows per-snapshot sizes.
- **Purgeable space**: macOS frees it on demand through CacheDelete. There is no public API for the exact figure. `volumeAvailableCapacityForImportantUsage` minus `volumeAvailableCapacity` is an approximation ([forum](https://developer.apple.com/forums/thread/127736), [Eclectic Light 2026](https://eclecticlight.co/2026/11/25/what-space-is-purgeable-and-how-to-purge-it/)).
- **"System Data"** in Storage settings is whatever is left over after the other categories, only roughly estimated. The app should **explain it, not promise to clean it.**
- **Why `du`, Finder and Storage settings disagree**: they differ on logical vs. allocated size, clone sharing, hard links, snapshots, purgeable space, firmlinks and inaccessible (TCC) folders. The app should show a short "why the numbers differ" explainer.

### 2.4 Virtual mounts to skip [verified]
Mounts on this machine that a scanner must **not** descend into:
- `~/Library/Developer/CoreDevice/DeviceFS`: type `devicefs`, an FSKit mount ("fskit" in its flags), not APFS. `du` counted about 60 GB here that uses 0 bytes. This caused the bug in the original cleanup script.
- `/Library/Developer/CoreSimulator/Volumes/iOS_*`: a sealed, read-only APFS image of a simulator runtime. It is managed with `xcrun simctl runtime`, not by deleting files.
- `/dev` (`devfs`), `/System/Volumes/Data/home` (`autofs`), network and removable volumes.

**Rule:** never cross a device boundary. Compare `st_dev` to the scan root, like `du -x`. Also check `statfs` and skip anything whose filesystem type is not `apfs` or `hfs`, or whose flags include `MNT_RDONLY`. Decide by filesystem type, not by a list of paths. One rule then covers all of the cases above and future ones.

### 2.5 SIP-protected paths
SIP is enabled [verified]. The sealed system volume (`/System`, `/usr` except `/usr/local`, `/bin`, `/sbin`) is read-only and cryptographically sealed. Nothing there is cleanable, so we skip it entirely and do not even display it as cleanable. `/System/Library/Caches` (a firmlink) is managed by the OS. We list it as informational only.

### 2.6 Trash versus delete
- `/usr/bin/trash` ships with macOS [verified, `trash(8)`] and supports `-s` (stop on error) and `-v`. In-process, `FileManager.trashItem(at:resultingItemURL:)` returns the new location ([Apple docs](https://developer.apple.com/documentation/foundation/filemanager/trashitem(at:resultingitemurl:))).
- **Finder's Put Back is unreliable for files trashed by code.** The original path is not always recorded, and batches can lose it ([forum](https://developer.apple.com/forums/thread/773997), [Open Radar](https://openradar.appspot.com/41878624)). Therefore **our undo log must record `original path → trash path` itself** and restore by moving the item back, not through Finder.
- Avoid calling `trashItem` inside `NSFileCoordinator` (deadlock reports, [forum](https://developer.apple.com/forums/thread/128381)).
- Space is freed only when the Trash is emptied (and only if no snapshot or clone holds the blocks). The UI must say so.
- Tool-native clean commands (`uv cache clean`, `brew cleanup --prune=all`, `npm cache clean --force`, `xcrun simctl delete unavailable`, `ollama rm`, `docker system prune`) delete directly. They are safe because their data is a cache, but they cannot be undone. Label them as such.

### 2.7 Privileged helper
- Modern route: `SMAppService.daemon` (macOS 13+) replaces `SMJobBless` ([forum](https://developer.apple.com/forums/thread/725811)). It needs user approval in Login Items, and there are reports of behavior differences after migrating ([forum](https://developer.apple.com/forums/thread/762901)).
- Almost everything worth cleaning lives in the user's home folder and needs no root. A root helper adds a large attack surface and makes users trust us much more. **Decided by user (Phase 3): no privileged helper in the MVP.** For the few root-owned items (old `/Library/Developer/CoreSimulator` runtimes) we call `xcrun simctl runtime delete`, which handles its own authorization.

---

## 3. Fast scanning

- **`getattrlistbulk(2)`** returns names plus requested attributes for many entries per system call. That makes it the fastest way to walk APFS. Apple's own `libdarwin/dirstat.c` uses it to request `ATTR_FILE_ALLOCSIZE` ([source](https://opensource.apple.com/source/Libc/Libc-1244.30.3/libdarwin/dirstat.c.auto.html)). Known quirks: on APFS, a buffer filled exactly can lead to `ERANGE` on the next call; entry order is unspecified ([forum](https://developer.apple.com/forums/thread/98262)).
- **`fts(3)`** is simpler and portable but does one `lstat` per entry. Keep it as a fallback and as an oracle for tests.
- **Concurrency**: SSDs reward parallel directory reads (see gdu above). Use a bounded pool of workers, one directory per task, around 2× the number of performance cores, then tune. Swift structured concurrency (a `TaskGroup` with a work queue) fits.
- **Size metric**: show the **allocated size** (`ATTR_FILE_ALLOCSIZE`). For candidates the user might delete, also show the **private size** (`ATTR_CMNEXT_PRIVATESIZE`), labelled "frees about X". **[spike]** on cost.
- **Hard links**: count each `(dev, inode)` once when `nlink > 1`. This is standard practice in `du`.
- **iCloud dataless files**: the scanner must **never read file contents** and never open files. It only reads metadata. Treat entries with `SF_DATALESS` as size 0 on disk. **[spike]**: confirm that getting attributes does not trigger a download.
- **Incremental updates**: FSEvents can mark folders as changed after a full scan, so a rescan revisits only those. Planned for v1, not the MVP.
- **Memory**: a full scan can reach 2–5 million nodes. Store nodes in compact structs held in a contiguous array (parent index, name, size, flags), not one class per file. Load file names for small items lazily.

---

## 4. Visualization options

| Option | Pros | Cons |
|---|---|---|
| **Squarified treemap in SwiftUI `Canvas`** | Native, no web stack, fast if the layout is precomputed off the main thread and drawn in one pass. GrandPerspective and Mole prove the idea works | Must write the layout (about 150 lines; algorithm from Bruls et al., see [YMTreeMap](https://awesome.ecosyste.ms/projects/github.com%2Fyahoo%2Fymtreemap)); custom hit-testing and accessibility |
| **Sunburst in `Canvas`** | Reads well for hierarchy (DaisyDisk, Radix); good for beginners | Deep levels get thin; needs depth limits and zoom |
| **Swift Charts** (`SectorMark`, `BarMark`) | Accessibility and animation for free; ideal for **category breakdowns** (donut, stacked bar, history) | Reported slow with thousands of marks ([forum](https://developer.apple.com/forums/thread/740314)). Not for whole-disk trees |
| **D3 in `WKWebView`** | Mature treemap and sunburst layouts, rich animation, huge ecosystem | Bridge overhead for millions of nodes, a JS toolchain for contributors, looks less native, larger attack surface, two languages in one codebase |

**Decided by user (Phase 3): native, custom-drawn** (see architecture.md §8). The Tauri/D3 detour in section 6 was dropped. Use Swift Charts for category summaries and Canvas with a precomputed layout for the treemap and sunburst. Cap visible nodes (for example, items under 0.1% of the parent merged into "smaller items"), and zoom on click. We avoid the web view.

---

## 5. Seed: the original cleanup script

A working interactive zsh script from an earlier session (kept out of this repo because it contains personal paths). Lessons that carry over:
- Ask per item, default No; Trash by default; tool-native commands for caches.
- Three tiers: caches (safe) → developer leftovers (rebuildable) → apps with their leftovers.
- Leftovers matched **only by exact bundle ID** paths (`~/Library/{Caches,Containers,HTTPStorages,WebKit,Saved Application State}/<id>`, `Preferences/<id>.plist`, `Application Support/<id>`), never by wildcards.
- Spotlight's `kMDItemLastUsedDate` is often `(null)`, so "unused app" detection needs other signals, or it should say "unknown" honestly.
- Skip nested `node_modules` and `venv` folders inside other ones to avoid double counting.
- Extra idea from that session: show RAM and background usage (two idle booted simulators held about 7.5 GB of RAM).

---

## 6. Open questions for the user

Questions 1–4 were answered on 2026-12-11; see the table below.

1. **Apple Developer Program ($99/yr)** is required for a notarized build and a Homebrew cask. Are you willing to pay it? Without it, users must bypass Gatekeeper manually, which is bad for beginners.
2. **Minimum macOS version.** Proposal: macOS 15+ (Swift 6, modern SwiftUI). macOS 14+ would reach more users.
3. **License direction.** MIT or Apache-2.0 (permissive, lets others reuse the code, but we write all rules ourselves) versus GPL-3.0 (could borrow ideas and code from Mole and DevCleaner, prevents closed forks). Decided in Phase 4. Your leaning now helps.
4. **Scope of the MVP.** Analyzer + safe cleanup first, with app uninstalling, duplicates and RAM views later? (Detailed in Phase 2.)

### Answers so far (2026-12-11)

| Question | Answer | Status |
|---|---|---|
| Apple Developer Program | **No, stay unsigned.** Ship unsigned builds on GitHub Releases. No official Homebrew cask (it rejects apps that fail Gatekeeper); a self-hosted tap may still be possible, but users will need to clear the quarantine flag by hand. Onboarding must walk beginners through opening an unsigned app. | Decided by user |
| Minimum macOS | **macOS 14+** | Decided by user |
| Windows | **Mac first, Windows after the Mac MVP.** The stack must make a Windows port possible. | Decided by user |
| Tech stack direction | ~~Rust core + Tauri UI~~ → **Native UI per OS (SwiftUI, later WinUI 3) + shared Rust core via UniFFI** (Phase 3, for a native feel). | Decided by user |
| License leaning | **MIT** (final confirmation in Phase 4). All cleanup rules written from scratch; no code or rule lists copied from GPL or Commons Clause projects. | Leaning, confirm in Phase 4 |
| MVP scope | **Disk visualizer, safe cleanup, app uninstaller, large/old files and duplicates.** | Decided by user |

### What the Rust + Tauri leaning changes in this document (superseded: see architecture.md; the Rust core parts still apply, the webview/D3 parts do not)
- **Scanner (section 3)**: same approach, written in Rust. `getattrlistbulk`, `statfs`, `ATTR_CMNEXT_PRIVATESIZE` and the `st_dev` boundary rule are reached through `libc` on macOS. A Windows backend comes later behind the same interface.
- **Trash (2.6)**: on macOS, call `/usr/bin/trash` or `NSFileManager` through `objc2`. The `trash` crate also covers the Windows Recycle Bin. The undo log is still ours.
- **Visualization (4)**: the web UI makes **D3 (or a similar library) inside Tauri's webview** the natural choice, reversing the native Canvas recommendation. The bridge cost is handled by sending the UI a pruned tree (for example, the top few thousand nodes for the current zoom level), never millions of nodes.
- **Unsigned on both OSes**: macOS Gatekeeper and Windows SmartScreen will both warn on first launch. The README and the first-run guide must explain this plainly.
- **Windows research is still to do** (NTFS details, MFT-based fast scanning, which needs admin; the Recycle Bin; AppData cleanup rules). It is deferred until the Windows phase, but Phase 3 keeps the core OS-neutral.
