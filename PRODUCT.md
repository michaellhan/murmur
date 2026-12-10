# Product

<!-- impeccable:product-schema 1 -->

## Platform

ios

## Users
One person (the developer, Michael) on his own iPhone 17, texting and writing in English and Mandarin Chinese throughout the day. He switched away from Apple's built-in dictation because it felt inconsistent next to Whisper-quality transcription. Latency matters most: he does not want to speak and then wait seconds for text.

## Product Purpose
Murmur is a voice keyboard: tap the mic on the Murmur keyboard in any app (Messages, notes, anything), speak, and accurate text is inserted where the cursor is. The containing app exists because iOS keyboards cannot use the microphone: it records in the background, runs Whisper on-device, and hands text back to the keyboard. Success is dictation that feels instant and right the first time, in either language.

## Positioning
Whisper large-v3-turbo running entirely on the phone: no account, no server, no subscription, nothing leaves the device unless the optional Claude cleanup is switched on. English and Chinese are auto-detected between only those two.

## Operating Context
- The keyboard is the daily surface: mic, space, delete, return, globe; a preview strip shows words live and inserts them on stop.
- Starting a mic session briefly bounces into the app (iOS rule); the user taps ◀ in the status bar to return. The session stays live for a chosen time (default 10 min) so later taps stay inside the keyboard.
- First run downloads a 626 MB model and prepares it for a few minutes.
- How often the app itself is opened after setup is not yet known (user will report back); it hosts setup, a try-it area, history, and settings.

## Capabilities and Constraints
- Settings: language (Auto en+zh / English / 中文), Chinese script (简体 / 繁體), model (Auto / Large / Small), mic session length, custom vocabulary, Claude cleanup (API key in Keychain; Haiku / Sonnet / Opus).
- History of the last 50 dictations, tap to copy.
- Setup needs microphone permission and the keyboard added with Full Access.
- Auto-fallback to the Small model after repeated memory kills.
- SwiftUI, iOS 18+, personal team signing; installed with devicectl, not the App Store.

## Brand Commitments
Name: Murmur. The previous purple-gradient waveform icon and stock grouped-list app UI are rejected by the user as generic ("atrocious"): no identity, too much text and clutter.

## Evidence on Hand
No testimonials, metrics, or marketing material exist; do not invent any. Real latency on the Mac: ~0.7–1.4 s final pass; on-phone latency not yet measured.

## Product Principles
1. Speed first: nothing in the UI may add a step or a wait to dictation.
2. Quiet until needed: setup and settings recede once done; the daily path is mic → words.
3. Private by construction: say plainly what stays on the phone.
4. Bilingual as a first-class case, not a setting buried in a list.
