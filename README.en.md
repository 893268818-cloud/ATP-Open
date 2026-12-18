# ATP — Open-Source Native Media Player for macOS, Apple TV, Android TV & Windows

[简体中文](README.md) | English · [Project Website](https://893268818-cloud.github.io/ATP-Open/en/) · [Latest Release (v1.5.0)](https://github.com/893268818-cloud/ATP-Open/releases/latest) · [MIT License](LICENSE)

**ATP** is a free, open-source cross-platform cinema media player and personal library client built for **macOS (native Swift + bundled `libmpv`)**, **Apple TV (native SwiftUI + MPVKit + SMB/NAS)**, **Android TV / Google TV**, and **Windows**. It combines a borderless panoramic theater UI, TMDB metadata & artwork scraping, local folder and LAN SMB/NAS media libraries, multi-source quality/speed probing, HLS mid-roll ad filtering, hard-coded marquee shielding, favorites, and offline downloads.

> **Built for speed and low footprint:** The native macOS release removes Chromium and PySide6 completely—shipping as a **~35.6 MB DMG** with all 50 `libmpv` decoder libraries bundled inside (`~73 MB` idle RAM, zero Homebrew setup required). On Apple TV (tvOS 17+), ATP connects directly to local SMB/NAS shares with hardware-accelerated MKV/HEVC playback and embedded Chinese ASS/SRT subtitle rendering.

---

## Screenshots

### Borderless 16:9 Panoramic Home & Immersive macOS Titlebar
![ATP native macOS media player borderless 16:9 panoramic home screen and continue watching row](docs/screenshots/mac-home.jpg)

### Panoramic Cinema Detail View (Backdrops · ClearLogo · 16:9 Episode Stills · Cast Wall · Favorites)

| Series Detail & 16:9 Episode Stills | Movie Detail & Cast Wall |
| :---: | :---: |
| ![ATP series detail page with ClearLogo and 16:9 episode stills](docs/screenshots/mac-detail-series.jpg) | ![ATP movie detail page with bookmark favorites and cast wall](docs/screenshots/mac-detail-movie.jpg) |

### Native Playback Controls (Liquid Glass HUD · Smart Source Probing · Ad & Marquee Filtering)
![ATP macOS native libmpv hardware-accelerated video player with Liquid Glass controls](docs/screenshots/mac-player.jpg)

---

## Platform Matrix

| Platform | Stack | Online Streaming & Probing | Local / NAS SMB Library | TMDB Scraping | Hardware Decoding & Subtitles | Favorites / Offline Download |
| --- | --- | :---: | :---: | :---: | :---: | :---: |
| **macOS** (14+) | Native Swift + `WKWebView` + bundled `libmpv` | Yes (auto-probing, ad & marquee shield) | Local folders & playlists | Yes (backdrops, ClearLogo, stills, cast) | VideoToolbox HW decode, multi-audio & subtitles | Favorites + aria2/FFmpeg downloads |
| **Apple TV** (tvOS 17+) | Native SwiftUI + AVKit + MPVKit + AMSMB2 | Yes (TV remote cinema UI) | LAN SMB/NAS auto-discovery & direct play | Yes (auto-matching & poster wall) | MPVKit MKV/HEVC HW decode, ASS/SRT w/ NotoSansSC | Resume & watch history |
| **Android TV** (7.0+) | Native Kotlin Android TV app | Yes (D-pad browse & source switch) | — | — | Native stream playback | Resume history |
| **Windows** (x64) | Python desktop client & installer | Yes | Local folders & FTS library | — | MPV / stream playback | Offline downloads |

---

## Key Features

- **Native Lightweight macOS Architecture**: Replaced PySide6 + QtWebEngine (Chromium) with native AppKit + system `WKWebView` + `CAOpenGLLayer` + bundled self-contained `libmpv` (50 relocated dylibs). Reduced DMG size by 85% (`234 MB` → `~35.6 MB`) and cold-start physical memory to `~73 MB`, releasing GPU/decoder contexts immediately when returning to the library.
- **Liquid Glass & Panoramic Cinema UI**: Immersive logo-free macOS titlebar, continuous-curvature squircle controls, borderless 16:9 edge-faded hero spotlight, scrollbar-free horizontal shelves with two-sided edge fades, back/forward history (`⌘[` / `⌘]`), watch history, and persistent search history.
- **Favorites & Personal Watchlist**: One-click bookmarking for both online titles and local library items backed by SQLite, accessible via the topbar **Favorites** grid and an automatic **Favorites** row on the home screen.
- **Smart Multi-Source Quality & Speed Probing**: Concurrently inspects real stream resolution (filtering mislabeled streams) and startup latency/throughput to start the sharpest, fastest source first, with manual variant switching when available.
- **Dual Ad & Marquee Protection**: Filters mid-roll HLS ad segments automatically and detects/masks hard-coded top black-bar marquee banners using zero-copy GPU sampling.
- **Apple TV Native NAS / SMB Cinema**: Discovers LAN SMB/NAS servers automatically via Bonjour & subnet probing, parses movies/TV shows, enriches metadata from TMDB, and decodes MKV/HEVC/multi-audio with embedded Chinese ASS/SRT font support via MPVKit.

---

## Installation

### macOS (Apple Silicon, macOS 14+)

1. Download `ATP-1.5.0-macOS-arm64.dmg` (~35.6 MB) from [Latest Releases](https://github.com/893268818-cloud/ATP-Open/releases/latest) (verify with `SHA256SUMS-v1.5.0.txt`).
2. Drag `ATP.app` into **Applications** and open it—all `libmpv` libraries are bundled inside, no Homebrew required for playback.
3. *(Optional)* For offline downloads, install `brew install aria2 ffmpeg`.
4. *(Optional)* Add `{"tmdb_api_key": "YOUR_TMDB_V3_KEY"}` to `~/Library/Application Support/ATP/settings.json` (or set `ATP_TMDB_API_KEY`) to enable 16:9 HD backdrops, ClearLogos, episode stills, and cast portraits.

> Releases use ad-hoc signing (not Apple notarized). On first launch, allow opening in **System Settings → Privacy & Security**.

#### Build macOS from Source

```sh
brew install mpv
python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt pyinstaller==6.22.3
./macOS/scripts/build_mac_app.sh
```

### Apple TV (tvOS 17+)

1. *(Optional)* Copy `tvOS/Secrets.xcconfig.example` to `tvOS/Secrets.xcconfig` and fill in your TMDB v3 API key.
2. Open `tvOS/ATP-TV.xcodeproj` in Xcode, select the `ATP-TV` scheme, choose your Apple development signing team for `ATPTV`, and run on your Apple TV.

### Android TV (Android 7.0+)

```sh
./androidTV/gradlew -p androidTV :app:assembleDebug
adb install -r androidTV/app/build/outputs/apk/debug/app-debug.apk
```

### Windows, Android Mobile & iPadOS

See [v1.3.0-windows-mobile](https://github.com/893268818-cloud/ATP-Open/releases/tag/v1.3.0-windows-mobile) for Windows installer (`ATP-1.3.0-Setup.exe`), Android APK, and iPadOS Xcode project instructions.

---

## FAQ

- **Does macOS ATP require Homebrew or an external MPV installation?**  
  No. Starting with `v1.5.0`, `ATP.app` bundles `libmpv.2.dylib` and all 50 transitive dylibs inside the app bundle. Homebrew is only optional if you want `aria2` / `ffmpeg` offline downloads.
- **Which video formats and subtitles are supported?**  
  Both macOS and Apple TV local library modes use `libmpv` / `MPVKit`, supporting MKV, MP4, MOV, TS, HLS (M3U8), HEVC (H.265), H.264, AV1, multi-track audio, and embedded/external ASS & SRT subtitles.
- **Can ATP be used without a TMDB API key?**  
  Yes. Playback, search, source probing, ad/marquee filtering, favorites, watch history, and local playback all work out of the box without a key. Adding a TMDB v3 key unlocks HD 16:9 backdrops, ClearLogos, episode stills, and cast walls.

---

## License

ATP is open-source software licensed under the [MIT License](LICENSE).
