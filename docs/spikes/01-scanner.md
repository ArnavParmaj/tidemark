# Spike 1: getattrlistbulk scanner

**Verdict: pass.** The approach in architecture.md §4 works. One new finding changes the spec (simulator runtimes live outside the Data volume).

Code: [`spikes/scan`](../../spikes/scan) (about 180 lines of Rust: `libc` + `rayon`).
Machine: Apple M4 (4 performance cores, 10 threads), 16 GB RAM, macOS 27.2, 460 GB SSD, 73% full. The terminal running it had **no Full Disk Access**.

## What was built
- A parallel walk: one rayon task per directory. Each directory is read with `getattrlistbulk` into a 256 KiB buffer, requesting the name, device, type, flags, inode, link count and `ATTR_FILE_ALLOCSIZE` (optionally `ATTR_CMNEXT_PRIVATESIZE`).
- Guard before descending: `fstat`/`fstatfs` on the opened directory. It skips anything on another device or with a filesystem type other than `apfs`/`hfs`.
- Hard links: `(dev, inode)` counted once when `nlink > 1`.
- It never opens files and never follows symlinks (`O_NOFOLLOW`, `FSOPT_NOFOLLOW`).

## Results

### Correctness
| Test | Scanner | `du -x -sk` | Note |
|---|---|---|---|
| Fixture: 20 MB file + hard link + APFS clone (`cp -c`) + 50 MB sparse file + symlink | 40,980 KiB | 40,980 KiB | Exact match. The hard link was counted once, the sparse file as 0, the symlink was not followed |
| Home folder (1.42 M files) | 164,860,528 KiB | 164,843,512 KiB | 0.01% apart. Directories' own blocks are not counted yet (du counts them) |

**Private size** on the fixture: 20 KiB in total. The 20 MB file and its clone share every block, so deleting either frees almost nothing. That is exactly the "frees about X" number the cleanup screen needs. Across the home folder: 142.4 GB private vs 164.9 GB allocated, so **about 22 GB is shared** between clones and could never be freed by deleting single items.

### Speed (warm cache, home folder, 1.42 M files, 189 k directories)
| Threads | Time |
|---|---|
| 1 | 28.5 s |
| 2 | 14.6 s |
| 4 | 7.8 s |
| 8 | 5.4 s |
| 10 (default) | 5.5 s |
| 16 | 5.0 s |
| `du -x -sk ~` | **36.6 s** |

- Speed scales almost linearly up to the number of performance cores, and is about **6.6× faster than `du`**.
- Requesting the private size **doubles the time** (11.5 s). As planned: fetch it lazily, only for cleanup candidates.
- Whole Data volume (2.26 M files, 322 k directories): **72 s on the first (cold) scan, 9.5 s warm.** The cold number is what a user sees on first launch, so the UI must stream partial results (spike 2).

### Mounts skipped by the filesystem-type and device rule
```
~/Library/Developer/CoreDevice/DeviceFS                    (devicefs)  ← the old 60 GB du mistake
/System/Volumes/Data/home                                  (autofs)
/System/Volumes/Data/Volumes/Recovery                      (apfs, other device)
/Library/Developer/CoreSimulator/Volumes/iOS_* (3 runtimes) (apfs, other device)
/private/var/run/com.apple.security.cryptexd/mnt/watchOS_*  (apfs, other device)
```
One rule handles all of these, with no path lists.

### iCloud dataless files
307 dataless files were found. The count stayed the same across 8 full scans, and `find -flags +dataless` still lists them afterwards, so **reading attributes does not trigger downloads**.

### Permission errors
582 directories in the home folder (874 on the whole volume) could not be opened without Full Disk Access. They are counted, not fatal. The UI shows them as "hidden from us".

## New findings that change the plan
1. **iOS simulator runtimes are separate APFS volumes in the same container**, so a Data-volume scan cannot see them. Here they are **53 GB** (iOS 26.4.1, 27.0, 27.1 at about 17.5 GB each). The spec must read them through `xcrun simctl runtime list` (and `diskutil apfs list` for the sizes) and show them as a "Developer → Simulator runtimes" item. **Decided by the owner: in the MVP** (spec updated).
2. **The "used" figure in `df` (330 GB) is about 59 GB more than what the scan sees (271 GB).** That gap comes from folders unreadable without Full Disk Access, plus volume metadata. There are no local snapshots on this Mac. The "why the numbers differ" explainer should show this gap explicitly.
3. The cold-cache scan (72 s) misses the 30 s target in spec §6 for the first scan only. Warm scans are well under it. **Decided by the owner:** the 30 s target applies to warm rescans; the first scan streams results (spec updated).

## Not covered (left for M1)
- Memory use of a real node tree (this spike only sums).
- The `ERANGE` quirk on exactly-full buffers: not hit here, but errors are not yet separated by cause.
- Cold-cache numbers need `sudo purge` to reproduce; not run.
