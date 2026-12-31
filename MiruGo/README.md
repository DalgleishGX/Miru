# Miru Go (Public)

An iOS and iPadOS client for browsing and streaming your Plex anime library with AniList tracking, trailers, favorites sync, and encrypted device pairing for **Miru** on Apple TV.

## Features
- **Plex Streaming:** Native `AVPlayer` playback with Picture in Picture, AirPlay, Continue Watching, audio/subtitle track selection, and quality limits.
- **AniList Integration:** Watchlist status dropdown, episode progress updates, scoring, character bios, franchise timelines, airing info, and synced Favorites.
- **Discover & Trailers:** Browse trending, seasonal, and upcoming anime with native 1080p/720p YouTube trailer playback.
- **Miru Sync & Apple TV Pairing:** Optional Google Drive sync (`drive.appdata`) and encrypted local Wi-Fi QR handoff (`Pair Apple TV`) to connect **Miru** on Apple TV.
- **Clean Public Build:** Uses bundle identifier `com.dalgleishgx.mirugo.public` so it can be installed alongside private builds.

## Requirements
- Xcode 16+ / iOS 18.0+ (or iPadOS 18.0+)
- A Plex server with anime libraries
- Optional: AniList account (API Client ID for OAuth or manual access token)
- Optional: Google account for **Miru Sync**

## Notes
- Change the `DEVELOPMENT_TEAM` and bundle identifier (`com.dalgleishgx.mirugo.public`) in `MiruGo.xcodeproj` before signing to your own device.
- If you change the bundle identifier and want Google Drive sync, create your own iOS OAuth Client ID in Google Cloud Console and update `GoogleAPI.swift`.
