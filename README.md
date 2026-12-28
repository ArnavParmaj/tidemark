# Tidemark

**See what is filling your Mac, understand it, and clean it up safely.**

Tidemark is a free, open-source Mac app that shows you what is using your disk with interactive maps, explains every item in plain language, and helps you remove what you no longer need, without guessing and without surprises.

> **Status: early, but ready to use.** [Install it](#installing), follow the [roadmap](docs/roadmap.md), or help shape it in Issues.

A *tidemark* is the line high water leaves behind. Tidemark shows you how high your disk has filled, and what is in it.

![The disk map: a sunburst of the whole disk beside a list of categories and their sizes](docs/images/sunburst.webp)

| Treemap | Clean Up |
| --- | --- |
| ![The same disk as a treemap](docs/images/treemap.webp) | ![The Clean Up list: what each item is, its size and how it comes back](docs/images/clean-up.webp) |

*Screenshots show a made-up disk.*

---

## Why another storage app?

Most Mac cleaners either show you a pretty map and leave you to guess what is safe, or "clean" things for you behind a big button. Tidemark aims to do both jobs, honestly:

- **It explains before it deletes.** Every item tells you what it is, why it exists, what happens if you remove it, and how to get it back.
- **Nothing is removed unless you tick it and confirm it.** Nothing is pre-selected.
- **The Trash comes first.** Files go to the Trash, and every action is recorded in a history you can undo from.
- **The numbers are honest.** Sizes account for APFS clones, hard links, iCloud files and snapshots, and the app explains why Finder, Storage settings and Tidemark may disagree.
- **It knows developer tools.** It understands Xcode, simulators, Android, Node, Python, Homebrew, Docker and AI models, and uses each tool's own clean command where one exists.
- **The rules are open.** Every cleanup rule is a small, readable file in the `rules/` folder that anyone can review or improve.
- **No telemetry. No subscription. No scare tactics.**

## Features

- Interactive treemap and sunburst of your whole disk, plus a category breakdown
- Safe cleanup of caches and rebuildable developer data, grouped by risk
- App uninstaller that also removes the app's leftover files (matched by exact bundle ID only)
- Large, old and duplicate file finder
- iPhone and iPad backups, Mail's downloaded attachments, and a look at what Messages keeps
- Docker, Ollama and Hugging Face cleanup
- What is using memory right now, with safe ways to quit it
- Free space in the menu bar, with an optional low-space reminder
- History with undo

A Windows version is planned.

See [docs/spec.md](docs/spec.md) for the full feature list and safety model.

## Requirements

- macOS 14 Sonoma or later
- Apple silicon (M1 or newer)

## Installing

### 1. Download and move it to Applications

1. Download `Tidemark-<version>.dmg` from [Releases](../../releases/latest).
2. Open it and drag **Tidemark** onto the **Applications** folder next to it.
3. Open Tidemark from your Applications folder.

Open it from Applications, not from the disk image window or your Downloads folder. macOS runs apps opened from there as a temporary read-only copy, and Tidemark can't update itself there; it tells you if that happens.

To check the download, compare `shasum -a 256 Tidemark-<version>.dmg` in Terminal with the `.sha256` file on the release page.

**Or with Homebrew** (it checks the download for you):

```bash
brew tap arnavparmaj/tidemark
brew trust --tap arnavparmaj/tidemark
brew install --cask tidemark
```

`brew trust` is needed once because the tap is not part of Homebrew itself. The first launch below is the same either way.

### 2. The first launch: "Apple could not verify…"

Tidemark is free and signed with the project's own certificate rather than a paid Apple Developer ID, so Apple has not checked it (notarized it). The first time you open it, macOS says **"Apple could not verify 'Tidemark' is free of malware…"**. This happens once:

1. Click **Done**, not Move to Trash.
2. Open **System Settings → Privacy & Security**, scroll down to **Security**, and click **Open Anyway** next to the line about Tidemark.
3. Click **Open** to confirm. From then on, Tidemark opens like any other app.

If you know Terminal, this does the same after you have checked the download: `xattr -dr com.apple.quarantine /Applications/Tidemark.app`

### 3. Full Disk Access (recommended)

macOS hides Mail, Messages, Safari and some app data from every app unless you turn on Full Disk Access. Without it, Tidemark still works, but those folders show as locked and their size is unknown. Tidemark only reads them; it never sends anything anywhere.

1. On Tidemark's welcome screen, click **Open System Settings**. (Or open **System Settings → Privacy & Security → Full Disk Access** yourself.)
2. Click **+** and choose Tidemark in Applications, or click **Show App in Finder** on the welcome screen and drag Tidemark into the list. Make sure its switch is on.
3. If macOS offers to quit and reopen Tidemark, let it.

If Tidemark still says access is off, select it in the list, remove it with **−**, and add it again.

### Updates

Tidemark checks for updates itself (**Tidemark → Check for Updates…**), and asks once whether to check automatically. Every update is signed with the same certificate, so you don't need **Open Anyway** again, and Full Disk Access stays on.

### Uninstalling

Move Tidemark from Applications to the Trash (with Homebrew: `brew uninstall --cask --zap tidemark`, which also deletes the files below). To remove everything it kept, also delete these, then remove Tidemark from the Full Disk Access list:

- `~/Library/Application Support/Tidemark` (the history of what you cleaned)
- `~/Library/Preferences/io.github.arnavparmaj.tidemark.plist`
- `~/Library/Caches/io.github.arnavparmaj.tidemark` (update downloads)
- `~/Library/HTTPStorages/io.github.arnavparmaj.tidemark`

You can also build Tidemark from source (see [CONTRIBUTING.md](CONTRIBUTING.md)).

## How it is built

A native SwiftUI app on top of a shared Rust engine (scanner, rules, cleanup). The rules are TOML files. Details are in [docs/architecture.md](docs/architecture.md); the background research is in [docs/research.md](docs/research.md).

## Contributing

Contributions of every size are welcome, from fixing a typo, to adding a cleanup rule for a tool you use, to working on the engine. Start with [CONTRIBUTING.md](CONTRIBUTING.md). Please follow our [Code of Conduct](CODE_OF_CONDUCT.md).

Found a security issue? Please report it privately; see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE) © The Tidemark contributors
