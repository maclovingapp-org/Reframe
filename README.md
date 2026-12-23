<p align="center">
  <a href="https://macloving.app/apps/reframe"><img src="docs/icon.png" width="128" height="128" alt="Reframe app icon"></a>
</p>

<h1 align="center">Reframe for Mac</h1>

<p align="center"><strong>Crop any video to any shape on your Mac, then export a new file in the format you need.</strong></p>

<p align="center">
  <img alt="macOS: 26+" src="https://img.shields.io/badge/macOS-26%2B-1f6feb">
  <img alt="Mac: Apple silicon" src="https://img.shields.io/badge/Mac-Apple%20silicon-444">
  <img alt="License: GPL-3.0" src="https://img.shields.io/badge/License-GPL--3.0-2ea043">
  <img alt="Price: Free" src="https://img.shields.io/badge/Price-Free-8957e5">
</p>

<p align="center">
  <a href="https://macloving.app/download/reframe"><strong>Download</strong></a> ·
  <a href="https://macloving.app/apps/reframe">Website</a> ·
  <a href="#features">Features</a> ·
  <a href="#questions">Questions</a> ·
  <a href="https://macloving.app/support">Support</a>
</p>

A video cropper for the Mac. Pick a ratio or drag the handles, then export to MP4, MOV or MKV. Your original stays untouched.

<!-- screenshot: docs/screenshot-light.png and docs/screenshot-dark.png go here once they exist -->

## What it does

Reframe crops videos. Open a clip, choose a shape such as 9:16 for a phone, 1:1 for a square post or 16:9 for a widescreen screen, move the frame where you want it, and export. Reframe writes a new file and leaves the original alone, unless you save over it and confirm Replace.

It opens a wide range of formats: MP4, MOV, M4V, MKV, WebM, AVI, MXF, MPEG, transport streams, FLV, WMV, Ogg, VOB and 3GP. Apple silicon's media engine does the work where it can, and a bundled FFmpeg handles the rest.

Have a folder of clips that all need the same crop? Add them together, set the crop once, apply it to every video and export them in one batch.

Everything happens on your Mac. Reframe has no account and uploads nothing.

Use it to:

- Turn a landscape clip into a vertical video for a phone
- Make a square version of a video for a post
- Cut black bars or unwanted edges out of a recording
- Crop a whole batch of clips the same way in one go
- Convert an MKV or WebM into an MP4 or MOV while you crop

## Features

- **Any shape:** Drag the crop freely, keep the original shape, or pick a ratio: 1:1, 4:3, 16:9, 9:16, 3:2, 5:4, 21:9 and their portrait versions. Type your own, such as 2.35:1.
- **Pixel-exact:** Set the position and size in pixels, or nudge with the arrow keys by 1 pixel (10 with Shift). Sizes stay even, as video encoders need.
- **See the result before you export:** Edit view shows the crop on the whole frame with a rule of thirds, golden ratio or centre grid. Result view (⌘2) shows only what you keep.
- **Opens almost any video:** MP4, MOV, MKV, WebM, AVI, MXF, MPEG, transport streams, FLV, WMV, Ogg, VOB and 3GP, including HDR and files with several video or audio tracks.
- **Export the way you need:** MP4, MOV or MKV with H.264, HEVC, Apple ProRes, AV1, VP9 or Theora. Choose the quality, a smaller size, a frame rate or a fixed bitrate.
- **Keeps what matters:** Keep all audio tracks, only the main one, or none. HDR metadata is kept by default, and text subtitles can be copied into MKV files.
- **Batch cropping:** Add several videos, apply one crop to all of them (same ratio centred, same relative region or same pixels) and export them together.
- **Fast on Apple silicon:** Uses the Mac's hardware video decoders and encoders where it can. Batch exports run one at a time by default, so the rest of your Mac stays responsive; you can allow up to three.

## Install

1. [Download Reframe](https://macloving.app/download/reframe) from macloving.app.
2. Open the disk image and drag Reframe to Applications.
3. Open it. Reframe checks macloving.app for updates and installs them when you agree.

The download is signed and notarized by Apple. It's free, with no Macloving account.

## Requirements

- macOS 26 or later
- A Mac with Apple silicon
- Cropping re-encodes the video, so the result is visually faithful but not bit-for-bit identical to the original.

## Privacy

- **Network:** Only to check for updates and when you choose Report a Problem.
- **Your data:** No account and no analytics. Videos are processed on your Mac and never uploaded.

Read the full [privacy policy](https://macloving.app/privacy).

## Questions

### Does Reframe change my original video?

No. It always writes a new file. If you choose a name that already exists, it asks before replacing it.

### Is the cropped video lossless?

Cropping means re-encoding, so it isn't bit-for-bit identical. With High Quality or Apple ProRes the difference is very hard to see.

### Can I crop many videos the same way?

Yes. Add them all, set the crop on one, use Apply Crop to All Videos in the Edit menu, then Export All.

## Build from source

You need Xcode 27 or later. The FFmpeg libraries aren't stored in the repository. This step downloads FFmpeg and its codec libraries, then builds them, so it takes a while.

```bash
git clone https://github.com/maclovingapp-org/Reframe.git
cd Reframe
./Vendor/build-ffmpeg.sh
open Reframe.xcodeproj
```

Pick the **Reframe** scheme, choose your own team under Signing & Capabilities, and press Run.

## Help and contributing

- Found a bug or have an idea? [Open an issue](https://github.com/maclovingapp-org/Reframe/issues).
- Want to send a change? Read [CONTRIBUTING.md](CONTRIBUTING.md) first.
- Found a security problem? Please report it privately. [SECURITY.md](SECURITY.md) explains how.

## More free Mac apps from Macloving

- [Diet Image](https://github.com/maclovingapp-org/DietImage): Make images smaller without making them worse.
- [LyricVdo](https://github.com/maclovingapp-org/LyricVdo): Turn a song, its words and a few pictures into a lyric video.
- [Metadata Kit](https://github.com/maclovingapp-org/MetadataKit): Fix the dates on your photos and videos, in batches.
- [Pixelift AI](https://macloving.app/apps/pixeliftai): Makes photos and videos larger and sharper with AI models that run on your Mac's GPU.

See [all apps](https://macloving.app/apps).

## License

Reframe is released under the [GPL-3.0 license](LICENSE). Third-party parts keep their own licenses.

The Macloving and Reframe names, logos and icons are not covered by that license. Please use your own if you publish a changed version.

© 2026 Macloving, a Space Cherries LLC product.
