# Spike 4: Sparkle 2 updates for an app without an Apple Developer ID

**Verdict: Sparkle updates work, but ad-hoc signing makes every update silently revoke Full Disk Access.** A free, self-signed code-signing certificate fixes that (verified). Which one to use is **OPEN — awaiting user decision**.

Code: [`spikes/sparkle/main.swift`](../../spikes/sparkle/main.swift). Sparkle 2.10.1 (official release), a local appcast served from `127.0.0.1`, and a throwaway Ed25519 key generated with OpenSSL (no keychain entry). v1 was installed the way users will install it: from a quarantined DMG, dragged to `/Applications` in Finder. Every step on screen was performed and confirmed by the project owner.

## Results
| Step | Result |
|---|---|
| v1 copied out of the DMG by a script (not Finder) | macOS ran it from a random read-only path (**App Translocation**). Sparkle refused to update ("can't update while running from…"). |
| DMG without an `Applications` shortcut | The user could not see where to drag the app. **Release DMGs must contain an `Applications` symlink.** |
| v1 dragged to `/Applications` in Finder, then opened | Gatekeeper warning + Open Anyway (as in spike 6), then it ran from `/Applications` |
| Update check → download → EdDSA verification → install → relaunch | **Worked.** The relaunched app reported version 2.0. |
| Gatekeeper after the update | **No prompt.** Sparkle's copy of v2 has no quarantine flag. |
| Full Disk Access after the update | **Lost** (`FDA=granted` on v1 → `FDA=blocked` on v2, and still blocked after relaunching). |

## Why Full Disk Access was lost
An ad-hoc signature has no identity, so TCC records the grant against the exact **code hash (CDHash)**. Every new build has a new CDHash, so every update looks like a different app.

Confirmed separately: swapping in a different FDAProbe build with a new CDHash, same path and same bundle ID, **lost** the grant.

## The fix: a stable self-signed certificate
A code-signing certificate we create ourselves (OpenSSL, no Apple account, free) gives the app a stable identity. Its designated requirement is `identifier "<bundle id>" and certificate leaf = H"<cert hash>"`, which stays the same across builds.

| Test | Ad-hoc | Self-signed certificate |
|---|---|---|
| Different build (new CDHash), same identity | FDA **lost** | FDA **kept** (verified: granted 9/9, then 10/10 on the new build) |
| First launch of a downloaded copy (quarantined DMG) | "could not verify … free of malware" + Open Anyway | **Same dialog** (confirmed by the owner on screen) |
| Cost | none | none; one private key kept as a GitHub Actions secret |

Risks of self-signing:
- **If the private key is lost or leaked**, a new certificate means users re-grant Full Disk Access once. A leaked key would let someone sign an app that inherits the grant, so it must be guarded like a password.
- **Validity period**: create the certificate with a long validity (for example 20 years). Behaviour after expiry was not tested.
- **Sparkle with self-signed old and new versions** was not run end to end. Sparkle checks that the new app satisfies the old app's designated requirement, so a stable certificate should help rather than hurt. Test it in M5 with the real release pipeline.

## Other release requirements found
1. The DMG must contain an `Applications` symlink.
2. The app should detect App Translocation (running from a randomized path) and ask the user to move it to Applications. Otherwise updates fail.
3. The appcast must be marked as the latest GitHub Release (from Phase 1 research) and served over HTTPS in production. This spike used HTTP on localhost only.

## Cleanup done
The local server was stopped, the test DMGs ejected, and `SparkleSpike.app`/`GKTest2.app` moved from `/Applications` to the Trash. The keys and the scratch keychain live only in a temporary folder and were never added to the login keychain. The owner should remove `FDAProbe` and `SparkleSpike` from the Full Disk Access list.
