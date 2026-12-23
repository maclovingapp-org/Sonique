<p align="center">
  <a href="https://macloving.app/apps/sonique"><img src="Docs/icon.png" width="128" height="128" alt="Sonique app icon"></a>
</p>

<h1 align="center">Sonique for Mac</h1>

<p align="center"><strong>Record, edit and mix audio on your Mac, with built-in effects, Audio Units and export to every common format.</strong></p>

<p align="center">
  <img alt="macOS: 26+" src="https://img.shields.io/badge/macOS-26%2B-1f6feb">
  <img alt="Mac: Apple silicon" src="https://img.shields.io/badge/Mac-Apple%20silicon-444">
  <img alt="License: GPL-3.0" src="https://img.shields.io/badge/License-GPL--3.0-2ea043">
  <img alt="Price: Free" src="https://img.shields.io/badge/Price-Free-8957e5">
</p>

<p align="center">
  <a href="https://macloving.app/download/sonique"><strong>Download</strong></a> ·
  <a href="https://macloving.app/apps/sonique">Website</a> ·
  <a href="#features">Features</a> ·
  <a href="#questions">Questions</a> ·
  <a href="https://macloving.app/support">Support</a>
</p>

A multitrack audio editor for recording, editing, repairing and exporting voice, music and podcasts, with your audio kept on your Mac.

<!-- screenshot: Docs/screenshot-light.png and Docs/screenshot-dark.png go here once they exist -->

## What it does

Sonique is an audio editor for the Mac. Record from your microphone or audio interface, or open the audio files you already have, then cut, move, fade and arrange clips across as many tracks as you need. Every edit is non-destructive and every step can be undone.

Clean up and shape the sound with more than 70 built-in effects, generators and analyzers, from noise reduction, click removal and de-essing to compression, EQ, reverb and pitch and tempo changes. Add the Audio Unit plug-ins already installed on your Mac to any track, and hear real-time effect chains per track and on the master output while you play.

When you are done, export to WAV, AIFF, CAF, FLAC, Apple Lossless, AAC, MP3, Ogg Vorbis, Opus or AMR, with metadata and with chapters taken from your labels. Projects and audio stay on your Mac; Sonique has no account and sends nothing anywhere.

Use it to:

- Record a podcast or voice-over and edit out the mistakes.
- Remove background noise, hum and clicks from a recording.
- Mix several tracks with gain, pan and real-time effects.
- Export an episode as MP3 with chapters from your labels.
- Turn an interview into labelled, searchable sections with on-device transcription.
- Bring an Audacity project to the Mac and keep working on it.

## Features

- **Multitrack editing:** Arrange clips on as many tracks as you need. Cut, copy, split, trim, fade and move clips, with snapping and full undo history.
- **Recording:** Record from any input device, onto a new track or punched into an existing one, with level meters, latency correction and timer recording.
- **Repair and clean up:** Noise reduction, noise gate, click removal, clip fix, de-hum and de-esser for voice and field recordings.
- **More than 70 built-in tools:** Effects for volume, compression, EQ, filters, delay, reverb, distortion, pitch and tempo, plus generators and analyzers such as loudness and spectrum.
- **Audio Units and real-time racks:** Use the Audio Unit effects installed on your Mac. Build effect chains per track and on the master output and hear them as you play.
- **Waveform and spectrogram views:** Switch any track between waveform and spectrogram, and select by frequency for spectral edits.
- **Labels, transcripts and chapters:** Mark sections with labels, or turn speech into labels with on-device transcription. Export labels as chapters and metadata in MP3, AAC and Ogg files.
- **Export to every common format:** WAV, AIFF, CAF, FLAC, Apple Lossless, AAC, MP3, Ogg Vorbis, Opus and AMR, as one file or one file per track or label.
- **Macros and scripting:** Repeat a set of steps on many files with macros, or automate Sonique with JavaScript in the built-in script console.
- **Opens Audacity projects:** Import Audacity projects (.aup3), labels and raw audio data, and keep editing on your Mac.

## Install

1. [Download Sonique](https://macloving.app/download/sonique) from macloving.app.
2. Open the disk image and drag Sonique to Applications.
3. Open it. Sonique checks macloving.app for updates and installs them when you agree.

The download is signed and notarized by Apple. It's free, with no Macloving account.

## Requirements

- macOS 26 or later
- A Mac with Apple silicon
- Recording needs a microphone or audio interface. Editing and export work without one.

### Permissions

| Permission | Why |
| --- | --- |
| Microphone | Used only while you record or monitor an input. Sonique asks the first time you record, and editing and playback work without it. |

## Privacy

- **Network:** Sonique connects only to Macloving's update feed to check for new versions. The first time you transcribe in a language, macOS may download its speech files from Apple. No analytics or tracking.
- **Your data:** Your recordings and projects stay on your Mac. Transcription runs on your Mac. Sonique has no account and never uploads audio.

Read the full [privacy policy](https://macloving.app/privacy).

## Questions

### Can I open my Audacity projects?

Yes. Choose File, then Import Audacity Project, to bring in an .aup3 project with its tracks and labels.

### Can I use my Audio Unit plug-ins?

Yes. Audio Unit effects installed on your Mac appear alongside the built-in effects, and you can add them to a track's real-time effect chain.

### Does Sonique upload my audio?

No. Recordings, projects, transcripts and exports stay on your Mac. Sonique itself only connects to check for updates.

### Which formats can I export?

WAV, AIFF, CAF, FLAC, Apple Lossless, AAC, MP3, Ogg Vorbis, Opus and AMR.

## Build from source

You need Xcode 27 or later.

```bash
git clone https://github.com/maclovingapp-org/Sonique.git
cd Sonique
open Sonique.xcodeproj
```

Pick the **Sonique** scheme, choose your own team under Signing & Capabilities, and press Run.

## Help and contributing

- Found a bug or have an idea? [Open an issue](https://github.com/maclovingapp-org/Sonique/issues).
- Want to send a change? Read [CONTRIBUTING.md](CONTRIBUTING.md) first.
- Found a security problem? Please report it privately. [SECURITY.md](SECURITY.md) explains how.

## More free Mac apps from Macloving

- [Keyclack](https://github.com/maclovingapp-org/Keyclack): Hear the sound of a mechanical keyboard as you type, on the keyboard you already have.
- [Melo](https://github.com/maclovingapp-org/Melo): A fast, compact native macOS music player that plays virtually every audio format out of the box.
- [MIDI Maker AI](https://macloving.app/apps/midimaker): Turn a recording into MIDI you can edit.
- [MIDI Studio](https://github.com/maclovingapp-org/MIDIStudio): Write, edit and export MIDI songs.

See [all apps](https://macloving.app/apps).

## License

Sonique is released under the [GPL-3.0 license](LICENSE). Third-party parts keep their own licenses.

The Macloving and Sonique names, logos and icons are not covered by that license. Please use your own if you publish a changed version.

© 2026 Macloving, a Space Cherries LLC product.
