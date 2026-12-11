# FaceFloat

FaceFloat shows the person you're FaceTiming as a floating head on top of everything else on your Mac, including a fullscreen movie. By default it cuts them out of the background so only their silhouette floats on screen, like a sticker.

Everything runs locally. Nothing is recorded or saved except a small fingerprint of the face you choose to follow.

## How it works

1. Capture (`Sources/FaceFloat/Capture`). ScreenCaptureKit streams the FaceTime window at 30 fps, including when it sits behind a fullscreen movie on another Space. FaceTime keeps hidden leftover windows around, so FaceFloat prefers on-screen windows, sticks with the one that actually delivers video, and skips windows that send nothing.
2. Tracking (`Sources/FaceFloat/Tracking/FaceTracker.swift`). Vision finds faces, then each candidate has to pass several checks before it's followed:
   - detection confidence and facial landmarks (both eyes and a nose), which rules out patterns like blankets
   - overlap with a person in the person-segmentation mask
   - outside the self-view corner, so your own tile is ignored
   - a match against the saved identity of the person you're following
   - seen on three frames in a row before a new lock starts

   If her face is briefly lost, the crop holds, then falls back to upper-body detection near the last position.
3. Identity (`Sources/FaceFloat/Tracking/IdentityStore.swift`). FaceFloat learns the face it follows automatically after a few seconds, or you can click her face in the preview. It stores Vision feature prints in `~/Library/Application Support/FaceFloat/identity.dat` so it remembers her between calls. You can also mark faces to ignore.
4. Cutout (`Sources/FaceFloat/Tracking/PersonCutout.swift`). Vision person segmentation removes the background and fades the bottom edge. A white sticker outline is optional.
5. Overlay (`Sources/FaceFloat/Overlay`). A borderless floating panel that joins every Space, including fullscreen ones.
6. Control window (`Sources/FaceFloat/UI`). A live preview of the FaceTime window with the detected faces boxed and color coded, plus all settings.

## Build

Requires macOS 13 or later and Xcode or the Command Line Tools (`xcode-select --install`).

Double-click `Build and Run FaceFloat.command`, or from Terminal:

```bash
./scripts/build_app.sh            # builds FaceFloat.app in this folder
./scripts/build_app.sh --install  # also copies it to ~/Applications
open FaceFloat.app
```

The app is signed ad hoc, so macOS treats every build as a new app for Screen Recording. The build script clears the old permission entry. After a build, allow Screen Recording when asked, then relaunch FaceFloat (`Relaunch FaceFloat.command`).

## Helper scripts

| Script | What it does |
|---|---|
| `Build and Run FaceFloat.command` | Builds the app and opens it (log in `build.log`) |
| `Relaunch FaceFloat.command` | Quits and reopens the app, needed after granting Screen Recording |
| `Reset Screen Recording.command` | Clears a stuck Screen Recording entry and relaunches |
| `Quit FaceFloat.command` | Quits the app |
| `Diagnose.command` | Lists all windows with owner, level and size into `diag.txt`, for when FaceTime isn't found |

## Using it

- Start a FaceTime call. The control window shows the preview. Green box: the face being followed. Yellow: a real face that isn't followed. Red: rejected (not a face, no person, not her). Blue: your self-view.
- Click her face in the preview to lock on. Right-click your own face and choose "Ignore this face".
- If something that isn't a face gets picked up, move Strictness to the right. If she keeps getting rejected, move it left.
- Set "Self-view corner" to where your own tile sits in FaceTime.
- Drag the floating head to move it. Scroll or pinch on it to resize. Double-click toggles the sticker outline.
- `⌃⌥F` shows or hides the head from anywhere. The menu bar icon has the same controls as the window.
- The head may not show over a fullscreen movie while the control window is open, because the app becomes a regular Dock app then. Close the window and it floats over fullscreen apps again.

## App icon

The icon is pixel art drawn entirely in code: `python3 scripts/make_icon.py` writes `Resources/AppIcon.png` and `Resources/AppIcon.icns`. Pass `--all` to also render the other designs explored along the way into `build/icon-designs/`.

## Other apps

The watched apps are stored in UserDefaults. For example, to also follow Zoom:

```bash
defaults write local.facefloat targetBundleIDs -array com.apple.FaceTime us.zoom.xos
```
