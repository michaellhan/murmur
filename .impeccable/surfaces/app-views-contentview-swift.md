---
version: 1
slug: "app-views-contentview-swift"
primary_target: "App/Views/ContentView.swift"
related_targets: ["App/Views/DetailViews.swift","Keyboard/KeyboardView.swift"]
---

# Murmur app (iOS) — home, bounce, history, settings, icon

Mode: Operate. Audience: the owner, bilingual en/zh, opens the app at setup, on keyboard bounce, and occasionally for history/settings. Job: start/stop dictation, get back to the keyboard, find past text, adjust a few settings. Constraints: native SwiftUI controls, Dynamic Type, Dark Mode, 44 pt targets, no added steps to dictation.

## Direction contract

THESIS: The transcript is the interface: your words own the screen and fill in like KTV lyrics, refusing the grey settings-list-with-a-status-row the category ships.

OWN-WORLD: White ground (near-black in Dark Mode), ink #16181D, one committed cobalt #2B4BFF for live state, the mic, and settled words; lyric grey #B8BCC6 for words Whisper is still changing. SF Rounded heavy for lyric text and wordmark, SF for everything else. Capsule rows, no cards, no footnote paragraphs.

STORY: The visitor sees whether Murmur is ready, taps one big mic, watches words settle from grey to ink, and gets back to their app; history and settings sit one tap away and recede.

FIRST VIEWPORT: Top bar: "Murmur" wordmark left, language chip right (Auto · EN 中). Stage (≈55% of height): last or live transcript at 30–34 pt rounded heavy, left-aligned. Under it one status line (model state or "Listening · until 2:41"). Lower third: 96 pt cobalt round mic, centered, label beneath. Bottom: two capsule buttons, History and Settings (sheets). On keyboard bounce a cobalt strip at top says "◀ Back to your app" pointing at the system back link.

FORM: Lyric Screen, my top-ranked grounded candidate (rank 1), chosen as the pick card. seed:0c4a184a3bf96d6d. Signature move: lyric fill, grey → ink as the stable prefix grows, mirrored in the keyboard preview strip. Icon: cobalt square, three lyric lines, the middle one mid-wipe.

FINISH: unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance
