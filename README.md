# Kino Player

Minimal full-screen video player built with **Kino** and **Garnet** (`garnet-video`, `garnet-audio`, `garnet-ui`, `garnet-engine`).

## Features

- Full-screen letterboxed video playback (`MP4`, `MOV`, `MKV`, `WebM`, `MPEG-TS` with H.264, HEVC, VP9, AV1)
- Multi-track audio switching via dropdown (`AAC`, `Opus`, `Vorbis`, `FLAC`, `MP3`, `ALAC`, `PCM`)
- Multi-track subtitle switching via dropdown (`SRT`, `WebVTT`, `ASS/SSA`, `PGS`, `tx3g`, plus optional external subtitle file), rendered to `RGBA8` GPU textures via `Kino::Subtitle::Renderer`
- Auto-hiding bottom overlay (hides after 2.5s of mouse inactivity while playing; reappears on mouse movement, hover, pause, or open dropdown) with:
  - Play / Pause button
  - Fast backward (`<< 10s`) and fast forward (`10s >>`) buttons
  - Timeline scrubber with live timecode
  - Volume slider
  - Audio track dropdown
  - Subtitle track dropdown

## Controls

- **Click video / `Space`**: Play / Pause
- **`Left` / `Right`**: Seek `-10s` / `+10s`
- **`Up` / `Down`**: Volume `+5%` / `-5%`
- **`M`**: Mute / Unmute
- **`F`**: Toggle fullscreen / windowed
- **`Esc`**: Exit fullscreen (or quit if windowed)

## Run

```sh
./examples/kino-player/run.sh /path/to/video.mkv [optional_subtitles.ass]
./examples/kino-player/run.sh --windowed /path/to/video.mp4
```
