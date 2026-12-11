# Spike 5: Full Disk Access probe

**Verdict: pass on macOS 27.2.** Probing works reliably in both directions on this Mac. Older macOS versions (14, 15, 26) were **not** tested: no machines available.

Code: [`spikes/fda/main.swift`](../../spikes/fda/main.swift), run as an ad-hoc signed `FDAProbe.app`.

## Method
Try to open or list known TCC-protected locations and classify `errno`:
- `EPERM`/`EACCES`: blocked by TCC (no FDA).
- `ENOENT`: the path does not exist and **tells us nothing**. It must never count as "granted".
- Success: readable (FDA granted).

## Results
| Location | Without FDA | With FDA |
|---|---|---|
| `/Library/Application Support/com.apple.TCC/TCC.db` | blocked | OK |
| `~/Library/Application Support/com.apple.TCC/TCC.db` | **missing on macOS 27** | missing |
| `~/Library/Safari`, `Safari/Bookmarks.plist` | blocked | OK |
| `~/Library/Mail`, `~/Library/Messages` | blocked | OK |
| `~/Library/Containers/com.apple.Safari` | blocked | OK |
| `~/Library/Cookies`, `~/Library/HomeKit` | blocked | OK |
| `/Library/Preferences/com.apple.TimeMachine.plist` | blocked | OK |
| **Verdict** | 0 OK / 9 blocked | 9 OK / 0 blocked |

The result was the same whether the app was launched from Finder by the user or with `open` from a shell.

## Findings
1. **The user-level `TCC.db` does not exist on macOS 27**, which confirms the forum report from Phase 1. Never use it as a probe.
2. Use several probes and decide by majority. Treat `ENOENT` as "unknown". A Mac without Mail set up still has the Safari and Cookies folders, so at least one probe always exists.
3. **Correction after spike 4:** an early test suggested the grant survives a rebuild, but that result could not be reproduced. With a verified new CDHash (checked with `codesign -dvvv`), an **ad-hoc signed app loses the grant on every new build**. With a stable self-signed certificate the grant is kept. See [spike 4](04-sparkle-updates.md).
4. Unexplained once: the user's first grant did not take effect (still 9 blocked) until the app was removed from the list and added again. Onboarding should tell users: "If it still says no access, remove Tidemark from the list with − and add it again."
5. The probe does not add the app to the Full Disk Access list by itself. The user adds it with + (or by dragging), so onboarding needs a "Show Tidemark in Finder" button next to the "Open Settings" button.

## Not covered
- macOS 14, 15 and 26.
- The deep link `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles` (to be tested in M2 with the real app).
