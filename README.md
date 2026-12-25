# TagCraft

Modern, ultra-fast native macOS & Windows batch audio tag & HD cover art editor — built in pure Swift & SwiftUI on macOS (with **zero third-party dependencies**) and Tauri + Rust on Windows.

Drop 100+ tracks or entire folders, automatically find accurate tags & 1000×1000 cover art in seconds, inspect every change before saving, and write lossless, spec-compliant tags directly to your files.

---

## Download

Prebuilt binaries are available in **[Releases](https://github.com/amboorg/TagCraft/releases/latest)**:

### macOS 14+ (Apple Silicon / Sonoma / Sequoia)
1. Download `TagCraft-1.0.0-macOS.zip` and extract it.
2. Drag `TagCraft.app` into **Applications**.
3. On first launch (since the build is locally signed without a paid Apple Developer ID): right-click `TagCraft.app` → **Open** (or run `xattr -cr /Applications/TagCraft.app` in Terminal).

### Windows 10 / 11 (x64)
1. Download the `TagCraft_1.0.0_x64-setup.exe` installer from **[Releases](https://github.com/amboorg/TagCraft/releases/latest)**.
2. Run the installer — no administrator privileges required.
3. On first launch, Windows SmartScreen may show a warning (build without a paid EV certificate) — click **More info → Run anyway**.

---

## Features

- **Support for all major formats** (native pure-Swift codecs with zero external dependencies on macOS):
  - `MP3` (ID3v2.3 / ID3v2.4 + ID3v1 reading, APIC cover art, preserves unknown frames)
  - `FLAC` (Vorbis Comments + `PICTURE` block, byte-exact audio preservation)
  - `M4A / MP4 / ALAC` (`moov/udta/meta/ilst` + `covr` + `stco`/`co64` offset recalculation)
  - `WAV` (`id3 ` + `LIST/INFO`) and `AIFF` (`ID3 `)
  - `OGG Vorbis` and `Opus` (`VorbisComment`/`OpusTags` + `METADATA_BLOCK_PICTURE` + CRC-32)
- **Fast parallel auto-lookup for 100+ tracks**:
  - Sources: **iTunes / Apple Music** (including international & Cyrillic catalogs), **Deezer** (BPM, durations, electronic music), and **MusicBrainz + Cover Art Archive** (fallback lookup).
  - Smart cleanup of filenames and folder names from junk (`[320kbps]`, `(Official Video)`, site URLs, etc.).
  - Duration-aware scoring with filtering for compilations, karaoke, and covers.
  - HD cover art caching (1000×1000) across entire albums.
- **Full control before writing**:
  - Highlights every modified field before clicking **Save** (`⌘S` / `Ctrl+S`).
  - Switch between matched candidates in 1 click.
  - Built-in **HD cover art gallery** + drag & drop for custom images.
- **Batch tools**:
  - Batch editing for selected tracks (`⌘` / `⇧` / `⌘A`).
  - **Tags from filename** using templates.
  - **Rename files from tags** with preview.
  - Clean junk from tags and auto-number tracks (`1…N`).
  - Built-in mini player (`Space` to preview).

---

## Build from Source

Requires macOS 14+ and Xcode 16+.

```bash
git clone https://github.com/amboorg/TagCraft.git
cd TagCraft

# (Optional) Regenerate .xcodeproj from project.yml:
# xcodegen generate

xcodebuild -project TagCraft.xcodeproj -scheme TagCraft -configuration Release build
```

Or simply open `TagCraft.xcodeproj` in Xcode and press `⌘R`.

---

## License

[MIT](LICENSE)
