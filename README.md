# Tidemark

**See what is filling your Mac, understand it, and clean it up safely.**

Tidemark is a free, open-source Mac app that shows you what is using your disk with interactive maps, explains every item in plain language, and helps you remove what you no longer need, without guessing and without surprises.

> **Status: planning (pre-alpha).** There is no app to download yet. The plan lives in [`docs/`](docs/). Follow the [roadmap](docs/roadmap.md) or help shape it in Issues.

A *tidemark* is the line high water leaves behind. Tidemark shows you how high your disk has filled, and what is in it.

---

## Why another storage app?

Most Mac cleaners either show you a pretty map and leave you to guess what is safe, or "clean" things for you behind a big button. Tidemark aims to do both jobs, honestly:

- **It explains before it deletes.** Every item tells you what it is, why it exists, what happens if you remove it, and how to get it back.
- **Nothing is removed unless you tick it and confirm it.** Nothing is pre-selected.
- **The Trash comes first.** Files go to the Trash, and every action is recorded in a history you can undo from.
- **The numbers are honest.** Sizes account for APFS clones, hard links, iCloud files and snapshots, and the app explains why Finder, Storage settings and Tidemark may disagree.
- **It knows developer tools.** It understands Xcode, simulators, Android, Node, Python, Homebrew, Docker and AI models, and uses each tool's own clean command where one exists.
- **The rules are open.** Every cleanup rule will be a small, readable file in the `rules/` folder that anyone can review or improve.
- **No telemetry. No subscription. No scare tactics.**

## Planned features

**First release (MVP)**
- Interactive treemap and sunburst of your whole disk, plus a category breakdown
- Safe cleanup of caches and rebuildable developer data, grouped by risk
- App uninstaller that also removes the app's leftover files (matched by exact bundle ID only)
- Large, old and duplicate file finder
- History with undo

**Next (v1)**: memory and background usage, iOS backups and Mail/Messages attachments, Docker and AI models, a menu bar indicator. Windows support comes after the Mac release.

See [docs/spec.md](docs/spec.md) for the full feature list and safety model.

## Requirements (planned)

- macOS 14 Sonoma or later
- Apple silicon (M1 or newer)

## Installing (once released)

Tidemark will be distributed **unsigned** (it is not notarized by Apple), so macOS will warn you the first time you open it. That is expected for free open-source apps distributed without an Apple Developer account. The first-run guide and this README will show the steps:

1. Download the `.dmg` from [Releases](../../releases) and drag Tidemark to Applications, **or** install with Homebrew from our tap.
2. Open Tidemark. When macOS says it cannot verify the app, open **System Settings → Privacy & Security** and click **Open Anyway**. (These steps will be confirmed on real Macs before the first release.)

You can always build it from source instead (see [CONTRIBUTING.md](CONTRIBUTING.md)).

## How it is built

A native SwiftUI app on top of a shared Rust engine (scanner, rules, cleanup). The rules are TOML files. Details are in [docs/architecture.md](docs/architecture.md); the background research is in [docs/research.md](docs/research.md).

## Contributing

Contributions of every size are welcome, from fixing a typo, to adding a cleanup rule for a tool you use, to working on the engine. Start with [CONTRIBUTING.md](CONTRIBUTING.md). Please follow our [Code of Conduct](CODE_OF_CONDUCT.md).

Found a security issue? Please report it privately; see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE) © The Tidemark contributors
