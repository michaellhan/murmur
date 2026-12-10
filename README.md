# Murmur

A voice keyboard for iPhone that transcribes on the phone with Whisper (large-v3-turbo via
[WhisperKit](https://github.com/argmaxinc/WhisperKit)). English and Chinese, live preview while
you talk, optional Claude cleanup.

## How it works

iOS doesn't let keyboard extensions use the microphone, so the work is split:

- **Murmur app** (`App/`) owns the mic and the model. It records with background audio, so
  after one launch the mic session stays live (10 min by default) and keeps the app running.
- **Murmur keyboard** (`Keyboard/`) is a full typing keyboard (letters, numbers, symbols,
  shift and caps lock, auto-capitals, double-space full stop) with a large mic key in the
  bottom row, so it can replace the system keyboard instead of being one you switch to. It
  talks to the app through JSON files in the App Group `group.com.mhan.murmur` plus Darwin
  notifications. Typing works without Full Access; dictation needs it.
- **MurmurCore** (`Packages/MurmurCore`) holds the logic both sides share: the state and command
  files, streaming segment confirmation, text insertion spacing, language choice, Chinese script
  normalisation, hallucination filtering, the Claude request. Its tests run on the Mac.

iOS gives no way to add a key to Apple's own keyboard or to replace the dictation mic under
it, which is why Murmur is a whole keyboard. To get rid of Apple's mic in the bar under the
keys, turn off Settings → General → Keyboard → Enable Dictation.

Flow: tap the mic. If the session is off, the keyboard opens `murmur://dictate`, the app starts
the mic and starts listening, and you tap ◀ in the top-left corner to go back. While it's live,
the mic button starts and stops dictation directly. Words stream into the keyboard's preview
strip; on stop the app runs a short final pass over the last unconfirmed audio and the keyboard
inserts the text.

Streaming: each ~0.3 s the app transcribes only the audio after the last confirmed segment.
Every segment except the newest is frozen, so passes stay short and the final pass after you
stop only covers a second or two of audio.

## Build and install

```bash
xcodegen generate
heavy xcodebuild -project Murmur.xcodeproj -scheme Murmur -destination 'generic/platform=iOS' -derivedDataPath build/DerivedData -jobs 4 -allowProvisioningUpdates build
xcrun devicectl device install app --device <udid> build/DerivedData/Build/Products/Debug-iphoneos/Murmur.app
```

Tests for the shared logic:

```bash
cd Packages/MurmurCore && swift test
```

## First run on the phone

1. Open Murmur, allow the microphone. The model (626 MB) downloads, then Core ML prepares it
   for the chip; the first time takes a few minutes, later launches about a second.
2. Settings → General → Keyboard → Keyboards → Add New Keyboard → Murmur, then tap Murmur and
   turn on Allow Full Access (needed for the keyboard to reach the app's shared container).
3. In any text field, switch to Murmur with the 🌐 key and tap the purple mic key. To use only
   Murmur, drag it to the top of the Keyboards list (or remove the others), and turn off
   Enable Dictation so Apple's small mic under the keyboard goes away.

## Settings

Language (Auto picks English or Chinese per utterance), Chinese script, model (Auto falls back
to Small after three background kills in a day), how long the mic stays live, a vocabulary list
fed to Whisper as its prompt, history of the last 50 dictations, and Claude cleanup (API key in
the Keychain; Haiku 5.5 by default for speed).
