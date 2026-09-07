# Notula

Native macOS meeting notepad, Indonesian-first. SwiftUI, Swift 6 strict
concurrency, no Electron. See `CONTRIBUTING.md` for the fuller version of this.

## Commands

```bash
xcodegen generate            # after ANY file add/remove — see traps below
./scripts/build.sh           # Debug build (project-local DerivedData)
./scripts/build.sh test      # run tests
CONFIG=Release ./scripts/build.sh
./scripts/make-dmg.sh        # release DMG
```

Full transcript of the last build is in `build.log`; the filtered console output
hides failures that do not match its grep.

### Type-check without a full build

A full build compiles WhisperKit and takes minutes. Everything except
`WhisperKitEngine.swift` depends only on system frameworks and checks in seconds:

```bash
find Notula -name '*.swift' ! -name 'WhisperKitEngine.swift' -print0 \
  | xargs -0 swiftc -typecheck -swift-version 6 \
      -target arm64-apple-macosx14.4 -sdk "$(xcrun --show-sdk-path --sdk macosx)"
```

Note the exclusion list has to grow for anything importing GRDB
(`Records.swift`, `Database.swift`), which then takes `MeetingStore` out of
scope for the UI. Use this for iteration; run the real build before claiming
anything works.

### Diagnostics

Launch via LaunchServices (`open -a Notula.app --args …`), never the binary path:

```bash
--capture-test 20                        # record both streams, report levels
--transcribe-test file.wav --language id # compare engines on one file
--final-pass-test <audio-dir> --engine elevenLabs   # re-transcribe a saved meeting
--write-up-test [<meeting-id-prefix>] [--template "General Meeting"]
```

`--final-pass-test` runs exactly what the retry button runs, over the WAVs in
`~/Library/Application Support/Notula/Audio/<meeting-id>/`.

`--write-up-test` re-runs the enhancement prompt over a saved meeting's stored
transcript and prints the Markdown plus a count of headings, points, nested
points and paragraphs. Nothing is written back. With no id it takes the most
recent meeting. Use it for any change to prompts or templates: those compile,
pass every test, and are only visibly wrong after the next real meeting.

## Traps that waste hours

Each of these fails *silently* or looks like something else entirely.

- **Unsigned builds record silence.** Core Audio process taps need a real signing
  identity. Without one there is no permission prompt and the tap delivers
  correctly-sized buffers of zeros forever. It is indistinguishable from working
  code — check levels, not callback counts.
- **Diagnostics must launch via LaunchServices.** `open -a Notula.app --args …`,
  not the binary path. Run directly from a shell and macOS attributes the TCC
  request to the terminal, so the tap is fed silence with no prompt.
- **`xcodegen generate` enumerates sources when it runs.** Add a file without
  re-running it and the file is silently not compiled — the error is "cannot find
  X in scope" for code you just wrote.
- **A timed-out `xcodebuild` keeps running** and holds the XCBuild lock, so every
  later build blocks behind it. `scripts/build.sh` uses project-local DerivedData
  to avoid colliding with an open Xcode, but a stray process still needs killing.
- **A protocol member declared only in an extension is dispatched statically.**
  Engines are held as `any TranscriptionEngine`. `supportsFinalPass` and
  `finalPass` lived only in the protocol extension, so every call through the
  existential took the default — `false` and `[]`. Two-pass transcription was
  switched on in Settings, logged that it ran, and did nothing at all for the
  life of the feature. Anything an engine is meant to override belongs in the
  protocol body, not just the extension.
- **A deferred GRDB migration audits the whole database on the way out.** The
  default `foreignKeyChecks: .deferred` disables foreign keys, runs the
  migration, then checks every row in the file. A database here already held
  transcript rows whose meeting was gone, so adding two nullable columns
  became a `fatalError` on launch. Use `.immediate` for migrations that cannot
  introduce a violation.
- **Post-processing must not hold the recording session.** `stop()` used to clear
  `session` only after the final pass, the title and the write-up had all
  returned. Until then the finished meeting stayed pinned under "Now" behind a
  red dot and a frozen timer, the detail pane still showed the live note editor,
  and — because `isRecording` is `session?.isRunning` — the button already read
  "Start Recording" while `start()`'s `guard session == nil` silently swallowed
  every press. Minutes of looking hung, and unrecoverable-looking. The recording
  is over when capture stops; everything after it is a `jobs[meeting.id]` entry
  on an ordinary finished meeting.

- **macOS 26 draws a glass capsule behind every toolbar item**, and for a
  plain view it is sized with no horizontal inset at all — content sits
  directly on the border and overhangs it. A status indicator wants
  `.sharedBackgroundVisibility(.hidden)` (macOS 26+, so behind an
  `if #available`), not a smaller glyph: shrinking the content just moves
  which part of it touches the edge.

- **`scenePhase` does not track app activation on macOS.** It follows window
  visibility, and stays `.active` across switching to another app and back, so
  a `.onChange(of: scenePhase)` meant to notice edits made elsewhere never
  fired. `NSApplication.didBecomeActiveNotification` is the one that does.

- **`Logger` output never reaches `log show`** — it stays in an in-memory ring
  buffer. Use `DiagnosticLog.write`, which appends to
  `~/Library/Application Support/Notula/notula.log`.

## Audio path invariants

Breaking any of these loses user speech, which is the one unrecoverable failure.

- The IOProc buffer is valid **only inside its callback**. Resample there; never
  hand the buffer to another thread or actor.
- Microphone and system audio stay **separate end to end**. That is what makes
  "me" vs "them" exact without diarization.
- **Audio is never dropped for downstream work.** A slow model or stalled network
  call is recoverable; lost speech is not. The segment stream is unbounded on
  purpose.
- Transcription errors must **not** tear down a running capture. Only teardown
  when capture never started.

## Layout

| Path | What |
|---|---|
| `Notula/Audio/` | Process tap, mic, resampling, VAD |
| `Notula/Transcription/` | Engine protocol + WhisperKit, ElevenLabs, Deepgram, OpenAI-compatible |
| `Notula/LLM/` | Chat completions, live context buffer, meeting chat, enhancer |
| `Notula/Storage/` | GRDB schema, records, settings, Keychain, Markdown export |
| `Notula/Indonesian/` | Language profile, glossary, templates |
| `Notula/UI/TemplateSettings.swift` | Add, edit and delete write-up templates |
| `tools/make-icon.swift` | Generates the app icon; re-run + `iconutil` to change it |

## Conventions

- API keys live in the **Keychain** (`KeychainStore`), never `UserDefaults`.
- Local transcription is the **default**; cloud engines are opt-in. Do not change
  that without asking — it is the app's privacy posture, not a tuning choice.
- The Indonesian behaviour is a **feature, not config**: language is forced rather
  than detected, and English technical terms are preserved deliberately.
- Transcription and enhancement are both **retryable after the fact**, and
  their inputs are kept so they stay that way: audio lives until the meeting is
  deleted, and the write-up is derived from rows in the database. A failure is
  written to `Meeting.transcriptionError` / `writeUpError` rather than shown in
  an alert, because an alert dismissed on the way past takes the only
  explanation with it.
- Write-ups are **point by point, not narrative** — headings named after the
  meeting's own topics, one fact per bullet, specifics in sub-bullets. That
  shape lives in two places that have to agree: the shared style rules in
  `Enhancer.systemPrompt`, and each template's `instructions`. The renderer has
  to keep up too — `MarkdownBlock` tracks list depth because sub-points are
  where the numbers and dates go, and it used to trim the indent away before
  testing for a bullet, flattening every one of them.
- A meeting's template is **switchable after the fact**, from the chip above the
  write-up: picking one stores it on the meeting and regenerates immediately.
  Templates themselves are editable in Settings › Templates, so a template is
  the one place a user can change what the model is asked to do.
- Built-in template text is **app code, not user data**: `syncBuiltInTemplates`
  writes the shipped wording back over rows still marked `isBuiltIn` on every
  launch, because seeding once meant prompt improvements never reached an
  existing database. The editor in Settings clears `isBuiltIn` on the first
  edit, which is the only thing that stops the sync overwriting the user's own
  wording on the next launch.
- The write-up is **editable, and the Markdown mirror is two-way**. Editing it
  in the app writes `enhancedNotes` and re-exports immediately; editing the
  file instead is adopted back on launch and whenever the app is activated.
  The conflict rule is that there is no conflict to resolve: the app is the
  only other writer of those files and always writes the database's value into
  them, so a file whose write-up differs *must* have been edited by hand. That
  makes `MarkdownExporter.writeUp(fromExported:)` load-bearing — if it ever
  parses back something other than what `body` wrote, the difference reads as
  a user edit and the parser's mistake is written into the database on every
  launch. The section headings are shared constants for that reason, and the
  round trip is covered by `MarkdownWriteUpParsingTests`. Only the write-up is
  read back; the transcript and the original notes are the record of what was
  said and typed, not a draft.
- A hand-edited write-up sets `writeUpEditedAt`, and every path that would
  regenerate over it asks first. A model's write-up is disposable — the
  transcript that produced it is still there — but the user's is not
  reproducible from anything.

- Tests exist mostly where a mistake is silent — VAD boundaries, catch-up window
  arithmetic, hallucination filtering, Markdown parsing. Several came from real
  recordings doing something no unit test would have guessed. If you fix a bug
  found on real audio, leave a test and say what the audio did.
