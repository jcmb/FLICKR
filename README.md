# FLICKR

Screensaver-style slideshow for **macOS** and **Apple TV** that displays your Flickr photostream or a chosen album.

## Features (v1)

- OAuth sign-in (API key + secret identify the app; OAuth unlocks private photos)
- Privacy ceiling levels 1–5 (default **4** — friends & family)
- Never downloads images that fail the privacy filter
- Caches ~1080p-class sizes only on device
- ≤ 1 Flickr REST metadata call per minute
- Dwell time minimum **15 seconds** (test mode: cache-only, shorter dwell allowed)
- Order: newest / oldest / random / album order
- Hard cut between photos (additional transitions later)

## Setup

1. Create a Flickr app at [App Garden](https://www.flickr.com/services/apps/create/) with callback `flickr-slideshow://oauth/callback` (macOS) and/or out-of-band for tvOS.
2. Copy credentials:

```bash
cp Config/Secrets.xcconfig.example Config/Secrets.xcconfig
# edit FLICKR_API_KEY and FLICKR_API_SECRET
```

3. Generate the Xcode project and open it:

```bash
xcodegen generate
open FLICKR.xcodeproj
```

4. Select **FLICKR-macOS** or **FLICKR-tvOS** and run.

## Version

See `VERSION` (currently **0.1.105**).

### Signing (tvOS / device)

Automatic development signing is enabled. **`DEVELOPMENT_TEAM` must live in `Config/Secrets.xcconfig`** (gitignored). That is what survives `xcodegen generate` — choosing a Team only in Xcode’s UI gets wiped when the project is regenerated.

## Logging

- **File:** `~/Library/Application Support/FLICKR/Logs/flickr.log`
- **Console.app:** filter subsystem `com.jcmbsoft.flickr`
- macOS Settings → Diagnostics also shows the path / Reveal in Finder

## Layout

- `Packages/FlickrKit` — shared auth, API, cache, playlist, slideshow engine
- `Apps/FLICKR-macOS` — macOS settings + fullscreen player
- `Apps/FLICKR-tvOS` — Apple TV settings + player
- `Apps/FLICKR-Upload-Tidy` — clears “Flicker Upload” when a photo is already in another album
- `Apps/FLICKR-Duplicates` — finds same-shot duplicates and soft- or hard-removes extras
- `Web/` — Phase 2 (not implemented)

## FLICKR Duplicates

macOS utility that scans your photostream for same-shot duplicates:

1. Groups by `dateTaken` + title
2. Confirms with a dHash fingerprint of a mid-size JPEG
3. Keeps the newest upload by default; you can flip keep/remove per photo
4. Removes marked extras as **soft** (file into `To_Delete` + private) or **hard** (`flickr.photos.delete`)

```bash
xcodegen generate
open FLICKR.xcodeproj
# Scheme: FLICKR-Duplicates
```

Sign in with write access for soft remove, or delete permission for hard delete.
