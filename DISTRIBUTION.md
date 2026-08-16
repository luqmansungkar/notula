# Installing Notula

Drag **Notula** onto **Applications**, then launch it from Spotlight (⌘Space → "Notula").

## First launch on someone else's Mac

macOS will refuse to open it, with either:

> "Notula" cannot be opened because the developer cannot be verified.

or

> "Notula" is damaged and can't be opened.

**Nothing is wrong with the app.** This build is signed with an *Apple
Development* certificate, which is enough to run on the machine that built it
but is not what macOS accepts for software downloaded from the internet. The
second message in particular is misleading: it means "quarantined and not
notarized", not "corrupt".

To open it anyway:

```sh
xattr -dr com.apple.quarantine /Applications/Notula.app
```

Then launch normally. Right-click → Open also works on some macOS versions, but
the command above is reliable.

## Doing this properly

Shipping software that opens with a double-click requires two things, both
gated behind the **Apple Developer Program** (US$99/year):

1. A **Developer ID Application** certificate — a distribution identity, distinct
   from the Apple Development certificate a free account provides.
2. **Notarization** — uploading the signed build to Apple, which scans it and
   issues a ticket that is then stapled into the disk image.

With those in place the release process becomes:

```sh
./scripts/make-dmg.sh
xcrun notarytool submit build/Notula-0.1.0.dmg --keychain-profile notary --wait
xcrun stapler staple build/Notula-0.1.0.dmg
```

and the DMG opens on any Mac with no warnings and no Terminal.

## What the app needs to run

- **macOS 14.4 or later**, Apple silicon.
- **Microphone** and **Audio Recording** permission — two separate prompts.
  Audio Recording is what captures the other side of a call; without it the app
  records your voice only.
- About **3 GB** on first launch if using local transcription, for the Whisper
  model. Nothing is downloaded if a cloud engine is selected.

Everything the app stores lives in one folder you can back up or delete:

```
~/Library/Application Support/Notula/
```

Meetings are also mirrored to Markdown in `Notes/` inside that folder, readable
by any editor.
