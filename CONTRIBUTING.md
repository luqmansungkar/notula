# Contributing

## Building

```bash
brew install xcodegen
cp Local.xcconfig.example Local.xcconfig   # then set DEVELOPMENT_TEAM
./scripts/update-grdb.sh                   # vendors GRDB (~25s)
xcodegen generate
./scripts/build.sh
./scripts/build.sh test
```

`xcodegen generate` enumerates sources when it runs, so re-run it whenever you
add or remove a file — otherwise the new file silently is not compiled.

**Set a real signing identity before testing audio capture.** An unsigned build
never triggers the audio-capture permission prompt and records pure silence
indefinitely, with correctly sized buffers full of zeros. It looks exactly like
working code.

## Fast iteration

A full build compiles WhisperKit and takes minutes. Most of the codebase depends
only on system frameworks and type-checks in seconds:

```bash
find Notula -name '*.swift' ! -name 'WhisperKitEngine.swift' -print0 \
  | xargs -0 swiftc -typecheck -swift-version 6 \
      -target arm64-apple-macosx14.4 -sdk "$(xcrun --show-sdk-path --sdk macosx)"
```

## Diagnostics

The app has two headless modes, using the same signed bundle — and therefore the
same permissions — as the real thing:

```bash
# Verify audio capture. Must be launched through LaunchServices: run the binary
# directly and macOS attributes the permission request to your terminal, so the
# tap is fed silence with no prompt.
open -a /Applications/Notula.app --args --capture-test 20
cat ~/.notula-capture-test/report.txt

# Compare engines on the same audio.
/Applications/Notula.app/Contents/MacOS/Notula \
  --transcribe-test path/to/audio.wav --language id
```

There is also a log file at `~/Library/Application Support/Notula/notula.log`.
It exists because `Logger` output stays in an in-memory ring buffer and never
reaches `log show`, which for a menu-bar app with no console means the evidence
is gone by the time you notice a bug.

## Testing

Tests cover the logic where correctness is subtle and a mistake is silent: voice
activity segmentation boundaries, the catch-up window arithmetic, hallucination
filtering, glossary matching, Markdown parsing and export formatting.

Several of them exist because a real recording produced something a unit test
would never have thought to try — Whisper emitting a YouTube sign-off into a
business meeting, or a repetition loop that single-token analysis cannot see.
If you fix a bug found on real audio, leave a test and a note saying what the
audio did.

## Things worth knowing before changing the audio path

- The IOProc buffer is valid only inside the callback. Anything that outlives it
  must be copied there, not passed along.
- The microphone and system-audio streams are deliberately kept separate end to
  end; that is what gives exact "me" vs "them" attribution with no diarization.
- Audio must never be dropped for the sake of downstream work. A slow model or a
  stalled network call is recoverable; lost speech is not.
