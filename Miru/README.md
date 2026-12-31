# Miru 見る · tvOS & macOS

A native Apple TV and macOS client for your **Plex** anime libraries with **AniList** integration.

## Features

- **Plex Library Browsing:** Connects to eligible `Anime (...)` TV and movie libraries on your Plex server with direct play and HLS conversion fallback, audio/subtitle track selection, resume, and automatic next episode.
- **AniList Integration:** Automatic season matching, character profiles & voice actors, linked franchise timeline (`Series`), discussions, watchlist & broadcast calendar, status/progress tracking, **scoring** (matching your AniList score format), and season-completion rating prompt.
- **Manual Match & Artwork Editing:** Edit menu with **Edit Artwork** (TMDB/TVDB/Plex posters, backgrounds, and logos) and per-season **Fix AniList Match**.
- **Discover & Search:** Seasonal discovery shelves, genre/status/format filters, availability filtering, and live Plex + AniList search.
- **Native In-App Trailers:** Plays AniList YouTube trailers natively in `AVPlayer` (preferring 1080p/720p HLS via `YouTubeKit`), preserving Plex trailers as the preferred source and falling back to external YouTube if resolution fails.
- **Apple TV Top Shelf & Layered App Icon:** Includes a layered parallax `見る` tvOS icon and a `MiruTopShelf` extension that lets you pick one or multiple Plex-cached TMDB/TVDB backgrounds to cycle on the Apple TV Home Screen (or turn it off completely).

## Building

Targets **tvOS 18+** and **macOS 15+**.

1. Open `Miru.xcodeproj` in Xcode.
2. Select your own development team under **Signing & Capabilities** for both `Miru` and `MiruTopShelf`.
3. Update the bundle identifiers (`com.dalgleishgx.miru.public`, `com.dalgleishgx.miru.public.TopShelf`) and App Group (`group.com.dalgleishgx.miru.public`) if building with your own Apple Developer account.
   - *Note:* Apple restricts App Groups to paid Apple Developer accounts. Free Apple IDs can still build and run the main `Miru` app by removing the App Group / `MiruTopShelf` extension.
4. Select your Mac or paired Apple TV and press **⌘R**.

## Accounts

- **Plex:** Sign in via PIN/code on Apple TV (`plex.tv/link`) or browser on macOS. Credentials are stored in the device Keychain.
- **AniList (optional):** Public lookups work without signing in. To track lists, progress, and scores, link your account from **Settings → Accounts** (QR pairing on Apple TV, or OAuth using your own numeric AniList Client ID with redirect `miru://oauth/anilist` on macOS).
