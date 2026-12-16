# Spike 6: first launch of a downloaded, ad-hoc signed app

**Verdict: pass on macOS 27.2.** Users see **"Apple could not verify … is free of malware"**, not "is damaged", and **Open Anyway** works. macOS 14 was not tested: no machine available.

## Method
1. Build a tiny app and sign it ad-hoc (`codesign -s -` → `Signature=adhoc`, no Team ID).
2. Put it in an APFS DMG and add a browser-style quarantine flag to the DMG (`com.apple.quarantine = 0083;…;Safari;`).
3. Mount the DMG and copy the app out, as a user dragging it to Applications. **The quarantine flag carried over to the copied app.**
4. Open it and record what the user sees (confirmed by the project owner on screen).

## Results
| Step | What happened |
|---|---|
| `spctl --assess --type execute` | `rejected` |
| `syspolicy_check distribution` | Warnings: "Adhoc Signed App", "Notary Ticket Missing" |
| First open | Dialog: **"Apple could not verify 'GKTest' is free of malware…"** with **Done** and **Move to Trash** |
| System Settings → Privacy & Security | Line saying the app was blocked, with an **Open Anyway** button |
| Click Open Anyway | One more confirmation; the user clicked **Open**, and the app ran. No password was asked. |
| Later launches | No prompt. The quarantine flag changed from `0083` to `00c3` (user-approved bit set); `spctl` still says "rejected", but launching works. |

## What this means for the README and the first-run guide
The "is damaged" error from Phase 1 research did **not** happen with a correctly ad-hoc signed app. The install guide is:
1. Open Tidemark. macOS says it cannot verify it. Click **Done** (not Move to Trash).
2. Open **System Settings → Privacy & Security**, scroll to Security, and click **Open Anyway** next to Tidemark.
3. Click **Open** in the confirmation. From then on it opens normally.

Command-line alternative for advanced users: `xattr -dr com.apple.quarantine /Applications/Tidemark.app`.

**Release rule:** every build must be ad-hoc signed as the **last** step, after the bundle is fully assembled (any change after signing breaks the signature). CI must check `codesign --verify --strict` before making the DMG. A broken or missing signature is reported to produce "is damaged" (not tested here).

## Not covered
- macOS 14 (our minimum).
- The Homebrew tap's first launch by hand. Checked on 2026-12-16 with Homebrew 7.0.21 on macOS 27: after `brew trust --tap`, `brew install --cask` installs 0.1.0 without complaint (Homebrew's notarization check is only in `brew audit`), the app keeps the quarantine flag, `codesign --verify --strict` passes and `spctl` rejects it with our certificate as origin, the same state as a DMG install. So the same three steps should apply; clicking through them was not done.
- A broken signature, to confirm it produces "is damaged".
