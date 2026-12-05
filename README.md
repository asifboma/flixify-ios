# Flixify for iPhone

A standalone iPhone app for the DhakaFlix servers: it does not need the PC app.

- **Library**: ships with a snapshot of the catalogue, then checks the servers for new uploads every time it opens (and rescans everything weekly). Lower-quality copies of a movie are hidden behind the best one and offered as extra versions.
- **OTT-style titles**: Season 1, Episode 1 and episode names instead of file names; IMDb ratings, genres, plot, cast and artwork.
- **Recommendations**: rows based on what you watch (category, language, genre, decade), new uploads for you, "Because you watched…", New Episodes of series you follow.
- **Trending**: what people are reading (Wikipedia), searching (Google Trends BD/IN/US), talking about (Bluesky), watching (Netflix Top 10) and IMDb popularity, limited to titles that are on the servers.
- **Player** (VLC engine, so every codec and container plays: MKV, HEVC/x265 10-bit, AV1, DTS/TrueHD, PGS/ASS subtitles…):
  - English audio on dual-audio files and English subtitles by default; any other audio/subtitle track or subtitle file from the menu; subtitle timing.
  - Zoom: Fit to Screen, Fill (Crop), Stretch, Original Size (100%), Zoom 1.25×/1.5×/2×, pinch to zoom and drag to move; aspect ratio 16:9, 4:3, 21:9, 2.35:1, 1.85:1, 1:1. Double-tap the middle toggles Fit/Fill.
  - Movie-shaped (wide) videos open in landscape full screen automatically; portrait videos stay upright. Rotate and screen-lock buttons.
  - Double-tap left/right to skip 10 s, swipe sideways to seek, swipe up/down on the left for brightness and on the right for volume, speed 0.5×–2×, Episodes list, Next Episode with autoplay.
  - Resumes where you stopped.

## Install on your iPhone (Windows PC)

1. Download **Flixify.ipa** from this repository's **Releases → latest**.
2. Install [Sideloadly](https://sideloadly.io) and iTunes (from apple.com, not the Microsoft Store) on the PC.
3. Connect the iPhone by cable, open Sideloadly, drop in `Flixify.ipa`, enter your Apple ID and press **Start**.
4. On the iPhone: **Settings → General → VPN & Device Management →** your Apple ID → **Trust**. On iOS 16+, also turn on **Settings → Privacy & Security → Developer Mode** (the phone restarts).
5. With a free Apple ID the app works for 7 days; re-run Sideloadly to refresh it (your library, history and My List are kept).

The phone must be on a network that reaches the DhakaFlix servers (172.16.50.x), the same as the PC.

## Building

Every push to `main` builds an unsigned IPA on a GitHub macOS runner (`.github/workflows/build.yml`) and publishes it as the `latest` release.

- `FlixCore/`: everything that is not UI (name parsing, crawler, IMDb matching, trending, recommendations). `cd FlixCore && swift test` checks the parsers against output from the PC app.
- `App/`: SwiftUI screens and the UIKit/VLC player.
- `tools/make-seed.js`: rebuilds the bundled catalogue snapshot from the PC app's `data` folder: `node tools/make-seed.js <path to flixify-tv>`.
