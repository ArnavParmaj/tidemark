# Design direction (M2)

Status: **decided by the owner on 2026-12-11**. Mockup v1 was rejected as too generic; the direction was reworked the same day (see "Revision 1"). Mockup v2 ([design/mockup.html](design/mockup.html)) was **approved** the same day and is the reference for the SwiftUI build.

## Decisions
| Topic | Decision |
|---|---|
| Overall look | **DaisyDisk-like ease of use** with the **native Liquid Glass** look, but not overdone. Light and dark mode. **It must have depth, not look flat.** |
| Window layout | Sidebar sections. In M2 only **Overview** and **Explore** are visible; future sections stay hidden until they are built. |
| Main visualization | **Sunburst first**, with a toggle that morphs it into a **treemap**. |
| Colors | **Tide palette**: a custom brand palette from deep ocean blue to teal, coral and sand, tuned for light and dark mode and checked for color blindness. |
| Motion | **Expressive but purposeful**: interruptible springs, a sunburst↔treemap morph, zooming into segments, numbers that count up, cards that lift on hover. Reduce Motion is respected. |
| Scan screen | A **live, growing sunburst**: rings appear as folders are measured, with a large counter of space found. |
| Depth | **Layered glass and a lit chart**: glass cards with soft shadows over a subtle background; chart segments with gentle gradients, highlights, and a lift and glow on hover. |
| Sound and haptics | **Subtle, at key moments only**: a sound when a scan or clean-up finishes, and a trackpad tick when zooming snaps or the pointer moves onto another segment of the chart (any ring, at most one tick per 60 ms). Sounds can be turned off; haptics have a strength setting: Off, Light (macOS's firmest public tick), Medium and Strong (trackpad motor pulses 5 and 6 through the private MultitouchSupport framework, picked by feel; falls back to the public tick). |
| Categories in M2 | A simple built-in **path map**: Apps, Developer, Media, Documents, Caches, iCloud, System, Other. The M3 rules refine it later. |
| Default scan | The **whole Mac** (Data volume), plus "Scan a folder…" for a single folder or an external drive. |
| Typography | **SF Pro** for text and **SF Pro Rounded** for large numbers. |
| Process | An **interactive mockup first**, approved before any SwiftUI code. |
| App icon | Designed in M2: two or three concepts, the owner picks one. |
| Onboarding | A **full-window welcome in three steps**: animated and skippable. |
| Explore interactions | All of: **click to zoom + breadcrumbs**, a **side list synced to the chart**, a **hover details card**, and **right-click actions** (Reveal in Finder, Quick Look, Copy Path; nothing is deleted in M2). |

## Motion principles (from Apple's fluid-interface guidance)
- Every animation is interruptible and starts from the current on-screen value.
- Springs are critically damped by default (damping 1.0, response about 0.35 s). Bounce only follows a gesture that had momentum.
- Paths are symmetric: what slides in from the right leaves to the right, and zoom-out returns along the zoom-in path.
- Feedback appears on press, not on release.
- Reduce Motion replaces slides, springs and morphs with short cross-fades. Reduce Transparency makes the glass surfaces solid.

## Revision 1 (2026-12-11, after mockup v1)
The owner rejected mockup v1 as generic. Its tells: glass cards on everything, blurred color blobs behind the window, a grid of six equal category cards, cold teal/blue tones, centered layouts. These decisions replace the matching rows above.

| Topic | Decision |
|---|---|
| Direction | **Instrument**: a precision tool. Warm stone neutrals, one accent color, no card grid. Glass only on window chrome and floating surfaces (hover lens, menus). |
| Overview | **The ring is the Overview.** The whole-disk sunburst is the main screen and its rings are clickable to zoom in place. Explore merges into it, next to a ledger list with hairline dividers. |
| Typography | **Space Grotesk** for text and headlines, **Geist Mono** for sizes and numbers. Both are SIL Open Font License, bundled with the app (licence files ship with it). Picked from a live specimen of ten faces. |
| Colors | Category palette kept, with **Other changed from violet to warm taupe**. The palette was checked for deuteranopia, protanopia and tritanopia; the closest pair must stay at least ΔE 12 apart. To pass, Caches moved from green to a muted citron. |
| App icon | **Concept A, "Tide line"**: a glass tile, layered water, one bright tide mark. |
| Sidebar | **Locations** (Macintosh HD, scanned folders, external drives) instead of sections. A **Tools** group below holds Clean Up, Apps (uninstaller) and History. Every scanned location stays listed; switching shows its kept scan, and only Scan Again rescans. |
| Free space | Shown inside the ring as a hatched segment, and as the hatched end of the capacity bar. |
| Unsigned-app help | Not in onboarding (the app is already open by then). It goes in the **README install steps**, the **DMG background image**, and the **notes of each GitHub release**. |

## Build decisions (2026-12-11, after approval)
| Topic | Decision |
|---|---|
| Xcode project | Generated by **XcodeGen** from `apps/macos/project.yml`; the `.xcodeproj` is not committed. |
| Rust in the app | `scripts/build-xcframework.sh` builds the engine, generates the Swift bindings and packs an XCFramework. Xcode runs it as a build phase. Nothing generated is committed. |
| PR | All of M2 (design, mockup, app) in one branch `m2-app` and one PR. |
| Window chrome | **Native** `NavigationSplitView` and toolbar (real traffic lights, system Liquid Glass on macOS 26), with the mockup's colors where macOS allows. |
| Hidden space | The gap between scanned folders and used space gets its own gray segment, **"macOS & hidden"**, next to free space. |
| Free space | **Like Finder**: purgeable space counts as free (the "important usage" capacity). |
| Live ring | The engine keeps **running totals for the top levels during the scan**, so the ring grows from real data. |
| Fonts | Space Grotesk and Geist Mono files and their OFL licences are committed under `apps/macos` and bundled. |
| Dev signing | Local builds sign with the owner's existing Apple Development certificate through a gitignored config file. CI and contributors build unsigned. |
