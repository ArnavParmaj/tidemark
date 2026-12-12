# Spike 7: moving apps to the Trash without a privileged helper

**Verdict: pass on macOS 27.2, with two routes.** Apps the user owns go through `NSWorkspace.recycle`. Apps owned by root (App Store apps, most installer packages) need macOS's administrator prompt, because `recycle` refuses them without asking.

## Method
1. Build a tiny ad-hoc signed app with its own bundle ID (`io.github.arnavparmaj.tidemark.spiketarget`), never a real app.
2. Copy it into `/Applications` twice: once owned by the user, once owned by `root:wheel` (the project owner ran the `sudo` copy).
3. From a separate test app (so macOS attributes the action to an app, as it will for Tidemark), move each to the Trash, then put it back with `renamex_np(RENAME_EXCL)`.

## Results
| Case | What happened |
|---|---|
| User-owned app, `NSWorkspace.recycle` | Moved to `~/.Trash`, Trash URL returned, no prompt. Put back with `renamex_np`: works. No App Management block (see limits). |
| Root-owned app, `NSWorkspace.recycle` | Refused at once: `NSCocoaErrorDomain 513` "You do not have permission to move … to the trash". **No password prompt.** |
| Root-owned app, `do shell script "/bin/mv -n -- <app> ~/.Trash/<name>" with administrator privileges` | macOS shows its standard password prompt naming the app; the app moves to `~/.Trash` and stays root-owned. Putting it back the same way (second prompt) works. |

## Decisions
- User-owned apps: `NSWorkspace.recycle`, undo with `renamex_np`, as for M3 items.
- Root-owned apps: the administrator prompt running one fixed `/bin/mv -n` with both paths single-quoted. Put Back uses the same prompt. Tidemark never sees the password and installs nothing. Chosen by the project owner over asking Finder via Apple Events (which needs an Automation permission and cannot put items back).
- `mv -n` never overwrites; Tidemark checks afterwards that the item really moved.
- Emptying the Trash later asks for the password again in Finder for root-owned items; that is macOS's behaviour.

## Limits
- App Management protection (macOS 13+) may only apply to apps signed by another team; an ad-hoc dummy may not trigger it. Re-check on the first real uninstall of a third-party app and handle the error by explaining the permission.
- Tested on one Mac, macOS 27.2.
