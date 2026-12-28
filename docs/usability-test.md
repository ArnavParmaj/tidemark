# Usability test

Six people, one at a time, about 30 minutes each, on their own Mac. It checks the goal in [spec §6](spec.md#6-success-metrics-no-telemetry-measured-in-usability-tests-and-issues): **a first-time user frees space in under 5 minutes without help**, and understands what they removed.

## Who

Nobody who has seen Tidemark before or helped build it. Everyone needs an Apple silicon Mac with macOS 14 or later.

- **3 beginners** (like Maya in the spec): don't write code, and couldn't say what a "cache" is.
- **3 developers** (like Dev): have Xcode, Android Studio, Node, Python or Docker in regular use.

Message to send:

> I'm testing a free Mac app that shows what is filling your disk and helps you clear it. Could you try it on your Mac for 30 minutes while I watch? I'm testing the app, not you. You choose what gets removed, and you can stop at any time. Please have a recent backup first.

## Before each session

- Use the released version, from the Releases page. It tests the real download and first launch.
- Ask if they have a recent backup. **No backup: they do every task but stop at the Review window, without pressing Clean Up.** That session doesn't count as one of the six; find another person for it.
- Ask before recording the screen. The map shows their folder and file names, so delete the recording once the notes are written.
- Don't explain the app, the first-launch warning or Full Disk Access.

## Rules for the person watching

- Read each task aloud as written, then stay quiet. Ask them to think aloud.
- If they ask for help: "What would you do if I weren't here?" After 2 minutes stuck, help, and mark the task **helped**.
- **Step in at once** if they are about to remove something they seem to want, or don't understand. Write it down: it is the most important kind of finding.
- Never suggest emptying the Trash. It deletes everything in it, not only what Tidemark moved there.

## Tasks

**1. Install.** "Install Tidemark from this page and open it." Give them the link to the Releases page. Stop when the welcome screen shows. Note what they say at "Apple could not verify…", and whether they would have given up.

**2. Free space (timed).** "Your Mac is running low on space. Use Tidemark to free some, until you're happy." Start the clock at the welcome screen, and stop when they say they're done. The clock includes the welcome steps and the scan.

It passes if all of these are true:
- It took under 5 minutes, without help.
- They removed at least one item.
- If anything went to the Trash, they emptied it, or said without being asked that the space only comes back when it is emptied.

**3. Explain.** Point at one thing they removed: "What was that? What happens now that it's gone?" It passes if the answer roughly matches what the app says.

**4. Undo.** "You've changed your mind about one of those. Get it back." It passes if they use Put Back in History, or the Trash in Finder. If they already emptied the Trash, or the item says it can't be undone, have them first clean one more small item that says "Moves to the Trash".

**5. Find.** Beginners: "What is taking the most space on your Mac?" Developers: "How much could you get back from build files and package caches, and would you trust that number?"

## Questions at the end

1. How safe did that feel, from 1 (scary) to 5 (safe)? Why?
2. Was there a moment when you weren't sure what would happen?
3. What did you expect to find that wasn't there?
4. Would you keep it on your Mac?

## Results

Use codes, not names: this file is public. Don't copy file names, folder names or screenshots here.

| | Installed | Task 2 time | Task 2 pass | Explain | Undo | Find | Safe (1–5) | Worst moment |
|---|---|---|---|---|---|---|---|---|
| B1 | | | | | | | | |
| B2 | | | | | | | | |
| B3 | | | | | | | | |
| D1 | | | | | | | | |
| D2 | | | | | | | | |
| D3 | | | | | | | | |

**The test passes if** at least 5 of the 6 pass task 2 and nobody loses anything they wanted to keep.

Afterwards, open an issue for anything that stopped someone, or that two or more people stumbled on. Anything that nearly removed something wanted is fixed before the next release, even if it happened once.

## Watch for

- Clean Up mostly finds developer data, so a beginner may see little there. Do they find Your Files and Apps, or give up?
- Do they notice that moving to the Trash doesn't free space yet?
- Known bug in 0.1.0, fixed in 0.2.0: after leaving the map and coming back, Treemap can be selected while the sunburst shows.
