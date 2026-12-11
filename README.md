<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="FaceFloat app icon">
</p>

<h1 align="center">FaceFloat</h1>

<p align="center">
  <b>Picture-in-picture for FaceTime on Mac.</b><br>
  Watch a movie fullscreen while the person you're FaceTiming floats on top of it, cut out like a sticker.
</p>

<p align="center">
  <a href="https://github.com/mtprom/FaceFloat/releases/latest"><img src="https://img.shields.io/github/v/release/mtprom/FaceFloat?label=download&color=orange" alt="Download the latest release"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-black?logo=apple" alt="macOS 13 or later">
  <img src="https://img.shields.io/badge/Apple%20Silicon%20%26%20Intel-universal-blue" alt="Universal app for Apple Silicon and Intel">
  <img src="https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white" alt="Swift 5.9">
  <img src="https://img.shields.io/badge/price-free-brightgreen" alt="Free">
</p>

---

FaceTime on the Mac has no real picture-in-picture mode. When you make a movie fullscreen, the call disappears behind it, or the whole FaceTime window sits over the movie. FaceFloat fixes that. It finds the other person's face in the FaceTime window, crops to their head, removes the background and shows only them in a small floating bubble that stays on top of fullscreen video, games, slides or anything else.

It's made for long-distance couples and friends who watch movies "together" over FaceTime, people who study or work on a call, and anyone who wants to keep seeing someone without giving up half the screen.

> **Why I made this:** my girlfriend and I watch a lot of movies and shows together over FaceTime. I wanted the movie fullscreen, but I also wanted to see her reactions, not a giant FaceTime window parked over half the screen. So I built a little floating version of her that sits in the corner. It learned to ignore her blanket and my face along the way. If you're doing movie nights over FaceTime too, I hope it makes them a bit nicer.

## Features

- Floating head over fullscreen apps. Netflix, YouTube or Disney+ in a fullscreen browser, the TV app, QuickTime, VLC, IINA, mpv, games: the bubble stays on top on every Space.
- Background removal. Person segmentation cuts them out so only their silhouette floats on your movie. You can also show a classic circle bubble.
- Automatic face tracking. The crop follows their head as they move, with smoothing so it doesn't jitter.
- Follows the right person. FaceFloat learns the face you're calling and ignores your own self-view tile, other faces and face-like patterns such as blankets or posters. Click their face in the preview to lock on.
- Remembers them between calls.
- Live preview window that shows which face is being followed and why the others were ignored.
- Resize by scrolling or pinching on the bubble, drag it anywhere, double-click for a white sticker outline, and turn on click-through so it never blocks your movie controls.
- Global shortcut `⌃⌥F` to show or hide the bubble, plus a menu bar icon.
- Private. Everything runs on your Mac. Nothing is recorded, uploaded or sent anywhere.
- Native, free and open source. Written in Swift with Apple's ScreenCaptureKit and Vision frameworks. The download is under 1 MB.

## Download and install

1. Download `FaceFloat-<version>-macOS.zip` from the [latest release](https://github.com/mtprom/FaceFloat/releases/latest) and unzip it.
2. Drag `FaceFloat.app` into your Applications folder.
3. Open it. FaceFloat isn't notarized by Apple (that needs a paid developer account), so the first time macOS will say it can't verify the developer.
   - macOS 15 Sequoia and later: try to open it once, then go to System Settings > Privacy & Security, scroll down and click Open Anyway.
   - macOS 13 and 14: Control-click (or right-click) FaceFloat.app, choose Open, then click Open again.
4. Allow Screen Recording when macOS asks (System Settings > Privacy & Security > Screen Recording), then quit and reopen FaceFloat. FaceFloat needs this to see the FaceTime window. It only ever reads the FaceTime window.

Requires macOS 13 Ventura or later on an Apple Silicon or Intel Mac.

## How to use it

1. Start a FaceTime video call.
2. Open FaceFloat. The other person shows up as a floating head in the corner of your screen.
3. Make your movie fullscreen and keep watching.

Tips:

- Don't minimize the FaceTime window, because a minimized window stops sending video. Leaving it behind other windows or on another desktop is fine.
- In the FaceFloat window, click their face in the preview to lock on. Right-click your own face and choose "Ignore this face".
- If something that isn't a face gets picked up, move Strictness to the right. If they keep getting dropped, move it left.
- Set "Self-view corner" to wherever your own video tile sits in FaceTime.
- The bubble may not appear over a fullscreen movie while the FaceFloat window itself is open. Close the window (FaceFloat keeps running in the menu bar) and it floats over everything again.
- Use the Quit button in the window, `⌘Q`, or the menu bar icon to quit.

## FAQ

### Does FaceTime have picture-in-picture on Mac?

Not the way it does on iPhone and iPad. On the Mac you can choose Video > Always on Top in FaceTime, which keeps the entire call window floating above other windows at full size. FaceFloat shows just the other person's head, small and cut out, so it covers far less of your movie.

### How is this different from SharePlay?

SharePlay syncs playback in apps that support it, like Apple TV, so you both watch the same thing at the same time. FaceFloat doesn't sync anything. It's about seeing the person while you watch, and it works with any app, website or video file, including ones that don't support SharePlay. You can use both together.

### Does it work with Netflix, YouTube, Disney+, Max, Prime Video or Hulu?

Yes. FaceFloat doesn't touch the video you're watching. It floats above whatever is on screen, so any streaming site in a fullscreen browser tab works, as do fullscreen desktop players.

### Does it work with Zoom, WhatsApp, Discord or Google Meet?

FaceFloat watches FaceTime by default. You can add other apps by bundle ID, for example Zoom:

```bash
defaults write local.facefloat targetBundleIDs -array com.apple.FaceTime us.zoom.xos
```

Then relaunch FaceFloat.

### Does it record my calls?

No. Frames from the FaceTime window are processed in memory and thrown away immediately. The only thing saved is a small face "fingerprint" (Vision feature prints) of the person you follow, in `~/Library/Application Support/FaceFloat/identity.dat`, so it can recognize them next call. "Forget her face" in the app deletes it.

### Why does it need Screen Recording permission?

macOS requires it for any app that reads another app's window. FaceFloat uses it to read the FaceTime window only.

### Does it work in group FaceTime calls?

It follows one person. Click the face you want in the preview.

### Is it free?

Yes, and the source is right here.

## Alternatives

| Tool | What it does | Compared with FaceFloat |
|---|---|---|
| FaceTime > Video > Always on Top | Keeps the whole FaceTime window above other apps | Full-size window, no crop, no cutout |
| Window picture-in-picture apps such as [PiP](https://github.com/amitv87/PiP), PiPHero, MenuPiP and Lufra | Mirror any window, or a fixed crop of it, into a floating window | No face tracking or background removal, so the crop doesn't follow them as they move |
| Floating camera apps such as MoFace or Floating Camera | Float your own webcam on screen | Shows you, not the person you're calling |
| SharePlay | Synced watching inside supported apps | Complementary: sync with SharePlay, see them with FaceFloat |

## Build from source

You need Xcode or the Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/mtprom/FaceFloat.git
cd FaceFloat
./scripts/build_app.sh            # development build: FaceFloat.app in this folder
./scripts/build_app.sh --install  # also copies it to ~/Applications
./scripts/package.sh              # clean universal release build + zip in dist/
```

The app is signed ad hoc, so macOS treats each development build as a new app for Screen Recording. `build_app.sh` clears the old permission entry. After building, allow Screen Recording, then relaunch.

There are double-click shortcuts for the same steps in the repo root: `Build and Run FaceFloat.command`, `Package for Release.command`, `Relaunch FaceFloat.command`, `Reset Screen Recording.command`, `Quit FaceFloat.command` and `Diagnose.command` (lists every window into `diag.txt` when FaceTime isn't found).

<details>
<summary>How it works</summary>

| Part | Source | What it does |
|---|---|---|
| Capture | `Sources/FaceFloat/Capture` | ScreenCaptureKit streams the FaceTime window at 30 fps, including when it's behind a fullscreen app on another Space. It prefers on-screen windows, sticks with the one that delivers video and skips FaceTime's hidden leftover windows. |
| Tracking | `Sources/FaceFloat/Tracking/FaceTracker.swift` | Vision face detection, then checks for confidence, facial landmarks (eyes and nose), overlap with a person mask, the self-view corner, and identity. A new face has to pass on three frames in a row before it's followed. If the face is lost briefly, the crop holds, then falls back to upper-body detection near the last position. |
| Identity | `Sources/FaceFloat/Tracking/IdentityStore.swift` | Vision feature prints of the followed face, learned automatically or by clicking, plus an ignore list. Stored locally. |
| Cutout | `Sources/FaceFloat/Tracking/PersonCutout.swift` | Vision person segmentation with edge cleanup, temporal smoothing, a soft bottom fade and an optional sticker outline. |
| Overlay | `Sources/FaceFloat/Overlay` | Borderless, non-activating panel that joins all Spaces, including fullscreen ones. |
| Control window | `Sources/FaceFloat/UI` | SwiftUI preview with color-coded face boxes, and every setting. |

</details>

## App icon

The pixel-art icon is drawn entirely in code. `python3 scripts/make_icon.py` regenerates `Resources/AppIcon.png` and `Resources/AppIcon.icns`, and `--all` also renders the other designs explored along the way into `build/icon-designs/`.

## Disclaimer

FaceFloat is an independent project and isn't affiliated with, endorsed by or sponsored by Apple. FaceTime, Mac and macOS are trademarks of Apple Inc. Other product names are trademarks of their respective owners.
