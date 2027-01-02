# Kino Player

Native media player built with **[Kino](https://github.com/kino-player/kino)**, **[Kino Milkdrop](https://github.com/kino-player/kino-milkdrop)**, and **Garnet** (`garnet-renderer-metal` on macOS, `garnet-renderer-gl` on Linux/Windows, `garnet-video`, `garnet-audio`, `garnet-ui`, `garnet-engine`).

![Kino Player playing audio with GPU MilkDrop visualization](assets/screenshot.png)

## Features

- **Edge-to-Edge Native Metal Playback (macOS)** with unified transparent titlebar, embedded traffic lights, and auto-hiding track title header; OpenGL + GLFW on Linux and Windows
- **Multi-Container Video Playback**: `MP4`, `MOV`, `MKV`, `WebM`, `MPEG-TS` with H.264, HEVC, VP9, and AV1 (hardware-accelerated via VideoToolbox with zero-copy IOSurface on macOS, Windows Media Foundation MFT on Windows, and pure-Crystal software decoding on Linux and as fallback)
- **Multi-Track Audio Switching**: `AAC`, `AC-3`, `Opus`, `Vorbis`, `FLAC`, `MP3`, `ALAC`, and `PCM` with automatic multichannel downmixing
- **Multi-Track Subtitle Switching & GPU Rendering**: `SRT`, `WebVTT`, `ASS/SSA`, `PGS`, and `tx3g` (embedded or external) rendered to crisp `RGBA8` textures via `Kino::Subtitle::Renderer`
- **GPU-Accelerated MilkDrop Visualizer**: Full `.milk` preset & EEL2 bytecode engine for audio files, with built-in presets and background streaming from the Cream of the Crop preset library
- **Playlist Sidebar**: M3U8 open/save, auto-advance, shuffle, repeat (none / all / one), drag-to-reorder rows, double-click to play, right-click context menu, and hover tooltips with album artwork
- **Auto-Hiding Control HUD**: Play/Pause, Previous/Next track, Seek `-10s`/`+10s`, timeline scrubber with live timecode, Shuffle, Repeat, Volume slider, Audio/Subtitle track pickers, and Playlist toggle

## Controls

- **Double-click video / `F`**: Toggle fullscreen
- **`Space`**: Play / Pause
- **`Left` / `Right`**: Seek `-10s` / `+10s`
- **`Up` / `Down`**: Volume `+5%` / `-5%`
- **`M`**: Mute / Unmute
- **`C`**: Next / cycle chapter or subsong
- **`V`**: Next visualizer preset
- **`L`**: Toggle playlist panel
- **`E`**: Toggle equalizer panel
- **`[` / `]`**: Decrease / increase playback speed
- **`Esc`**: Exit fullscreen

## Run Locally

```sh
./run.sh /path/to/media.mkv [optional_subtitles.ass]
./run.sh /path/to/music.mp3
```

## Packaging & Releases

### Local macOS `.app` + `.dmg`

```sh
./scripts/package-macos.sh 0.1.0
```

Produces `dist/Kino Player.app`, `dist/Kino-Player-0.1.0-macos-arm64.dmg`, and `dist/Kino-Player-0.1.0-macos-arm64.zip` with bundled dylibs and `AppIcon.icns`.

### GitHub Release (macOS, Linux, Windows)

Run the **Release** workflow manually from the GitHub Actions tab (**Actions → Release → Run workflow**) and provide a version (e.g. `0.1.0`). The workflow builds and packages all three platforms and publishes them as a GitHub Release:

- `Kino-Player-<version>-macos-arm64.dmg` & `.zip` (macOS Apple Silicon `.app` bundle)
- `Kino-Player-<version>-linux-x86_64.tar.gz` (Linux binary, `.desktop` file, icon, and installer)
- `Kino-Player-<version>-windows-x86_64.zip` (Windows executable and runtime DLLs)
