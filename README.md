English | [繁體中文](README.zh-Hant.md)

# QXfc

A small macOS app for quickly auditioning, comparing, trimming, level-matching and converting sound-effect files.

Requires macOS 15 or later, on Apple silicon or Intel. The Intel build has not been tested on real hardware.

![The QXfc window with the player, edit panel and history](docs/screenshot.png)

## Install

1. Download the DMG from the [latest release](https://github.com/whodidthese/QXfc/releases/latest).
2. Open it and drag QXfc to Applications.

The app is signed with a Developer ID and notarized by Apple.

## Features

- **Open files** from Finder's "Open With", by dragging them into the window, with `⌘O`, or by pasting copied files or file paths with `⌘V`. If you open several at once, all of them go into the history and the first one plays.
- **Audition**: files play as soon as they load. Click or drag the waveform to seek, loop playback, and see the loudness (LUFS) and true peak of the whole file.
- **Loudness match**: plays every file at the same target loudness for a fair comparison, without changing the file.
- **History**: files you have played are listed in the side panel. Click one to hear it again.
- **Workspace**: choose a folder to collect copies of the files you are comparing. Exports are saved there too.
- **Edit and convert**: trim the start and end by dragging, typing exact times or using the playhead, with optional 5 ms fades at the cuts (on by default), adjust the volume, and export to WAV, AIFF, FLAC, M4A (AAC) or MP3.
- **Zoom the trim waveform** by pinching or with the buttons, down to about 50 milliseconds, to place cuts precisely in long files.
- **Originals are never overwritten.** Export adds a number if the file name is already taken.
- **Input formats**: anything macOS can decode, including WAV, AIFF, CAF, FLAC, MP3, M4A, Ogg Vorbis and Opus. For video files (MP4, MOV, M4V), only the audio track is played, and you can save it as an audio file. WebM is not supported.
- **Interface languages**: English, Traditional Chinese, Simplified Chinese and Japanese. QXfc follows the system language by default, and uses English when the system language is none of these. You can override the language in Settings (`⌘,`); the change takes effect after you restart the app.

### Volume matching

- **Loudness** adjusts the sound to a target (−14 LUFS by default). It never raises the peak above the peak limit (−1 dB by default): if the target is out of reach, it stops at the limit and shows the difference. No limiter is applied.
- **Peak** sets the true peak to the value you choose (−1 dB by default). **Manual** adds or subtracts a fixed number of dB.
- Sounds shorter than 0.4 seconds are too short for a standard loudness measurement, so Loudness uses Peak for them instead.

## Keyboard shortcuts

| Key | Action |
| --- | --- |
| Space | Play / pause |
| Return | Play from the start |
| `←` `→` | Skip back / forward (with `⇧`, by 0.1 seconds) |
| `↑` `↓` | Previous / next file in the history or workspace |
| L | Loop |
| G | Loudness match |
| I / O | Set the trim start / end at the playhead |
| `⌘O` | Open files |
| `⌘V` | Open from the clipboard |
| `⌘D` | Copy the current file to the workspace |
| `⇧⌘R` | Show the current file in Finder |
| `⌘+` / `⌘−` | Zoom the trim waveform in / out |
| `⌘0` | Show the whole file in the trim waveform |
| `⌘E` | Export with the suggested file name |
| `⇧⌘S` | Save As… (choose the name and location) |
| `⌘1` | Edit panel |
| `⌘2` / `⌘3` | History / workspace |
| `⌥⌘T` | Keep the window on top |
| `⌘,` | Settings |

Shortcuts without `⌘` work in the main window when you are not typing text. They go by key position, so they also work while a Chinese input method is active.

## Build from source

You need Xcode and [Homebrew](https://brew.sh).

```bash
brew install xcodegen
Scripts/build.sh
```

The app is built to `dist/QXfc.app`, signed for use on your own Mac only. The first build also downloads the LAME 4.1 source through Homebrew and builds it.

For everything else, see the [development notes](docs/agents/development.md) (in Traditional Chinese).

## Roadmap

Planned fixes and improvements are in the [roadmap](docs/issues/2026-12-24-roadmap.md) (in Traditional Chinese).

## License

QXfc is released under the [MIT License](LICENSE). The bundled MP3 encoder, [LAME](https://lame.sourceforge.io), is a separate component under the LGPL.
