# HandsFull

Control your Mac with mid-air hand gestures seen by the built-in camera. It recreates the
macOS trackpad gestures ([Apple's list](https://support.apple.com/en-us/102482)) and runs
quietly in the background, with a menu bar icon.

Everything runs on-device. Hand tracking uses Apple's Vision hand-pose model on the
Apple Silicon **Neural Engine**, so the CPU and GPU stay almost idle.

## Quick start

```bash
scripts/run.sh --preview --dry-run   # watch what it recognizes; sends no input
scripts/run.sh --probe               # check which synthesized events macOS accepts
scripts/run.sh                       # the real thing (menu bar ✋, ⌃⌥H toggles)
scripts/test.sh                      # unit tests for the gesture engine
```

On first run macOS asks for **Camera** access. Moving the pointer and clicking also needs
**Accessibility** permission. Grant both to the app you launch it from (Terminal, iTerm,
VS Code…) in System Settings → Privacy & Security.

Pause with **⌃⌥H** (Control-Option-H) or the menu bar hand icon. Pausing turns the camera
off completely. Ctrl-C quits and always releases any held mouse button.

## Gestures

Hold your hand up in front of the camera, palm facing it, about 40–70 cm away.

| Trackpad gesture | Hand gesture | macOS output |
|---|---|---|
| Move pointer | **Point** (index finger up) and move your hand | relative pointer motion, with acceleration |
| Lift finger off the pad | **Fist**: move your hand without moving the pointer | — |
| Tap to click | **Pinch thumb + index** and open | click; 2 taps = double-click (word), 3 = triple (line) |
| Click and drag / three-finger drag | Pinch thumb+index and **move while pinched**; open to drop (holding still stays a click) | mouse down, drag, up |
| Secondary click | Pinch thumb + index and **hold still ~1.2 s** (fingers tight) | right click (fires while held) |
| Look up & data detectors | Pinch **thumb + ring** | ⌃⌘D |
| Smart zoom | off by default (`smartZoomEnabled` in Config.swift: thumb + little pinch) | synthesized smart-zoom gesture |
| Scroll | **"V"** (index + middle up, ring curled), move up/down; fist to ratchet back ([how-to picture](docs/scroll-gesture.svg)) | smooth pixel scroll (natural direction follows your setting) |
| Swipe between pages | "V", quick **flick** right / left | ⌘[ back / ⌘] forward |
| Notification Center | "V" flick **left starting at the right edge** of the camera view | presses the menu bar clock |
| Volume (not a trackpad gesture) | **Point**, then **twirl just your index fingertip** in small circles (hand stays roughly put): **clockwise = louder**, counter-clockwise = quieter. Starts after ~½ circle, then 3 steps per circle. Moving the whole hand is always pointer motion | volume keys + system volume overlay |
| Zoom in/out | **Both hands pinch** (thumb+index), pull apart / push together | synthesized pinch gesture |
| Rotate | Both hands pinched, **twist** | synthesized rotate gesture |
| Mission Control | **Open hand** (3–4 fingers) swipe **up** (fires just after the swipe; a slower wind-up or return the other way is ignored) | Mission Control |
| App Exposé | Open hand swipe **down** | App Exposé |
| Keynote slides (not a trackpad gesture) | With Keynote in front, open hand swipe **up = next**, **down = previous** (presenting: like a clicker, builds included; editing: selects the slide) | Keynote scripting (asks once for permission) |
| Swipe between full-screen apps / desktops | Open hand swipe **left / right** | ⌃→ / ⌃← |
| Show Desktop | Thumb + 3 fingertips together (**"beak"**), then **spread** open | Show Desktop |
| Apps (Launchpad) | Open hand, then close it into a **beak** | opens Apps |

All thresholds live in [`EngineConfig`](Sources/HandsFullCore/Config.swift). The preview
window shows the live pinch, reach, and spread numbers, which makes tuning easier.

## Recording real movement (for tuning)

```bash
scripts/run.sh --record recordings/twirl.jsonl --verbose   # do the gesture a few times, Ctrl-C
scripts/run.sh --replay recordings/twirl.jsonl --trace     # what the engine makes of it
```

Recordings contain only the 21 tracked hand points per frame (no images) and are git-ignored.

## Why this stack

**Model.** I compared the open-source hand trackers that could run in the background
on a laptop:

| Model | Output | Speed on Mac | Fit |
|---|---|---|---|
| **Apple Vision `VNDetectHumanHandPoseRequest`** | 21 2D keypoints, 2 hands, left/right | **~2–6 ms/frame on the Neural Engine, ~1.5–3 ms CPU** (measured on this M3 Pro) | ✅ chosen: no dependencies, runs on the Neural Engine, built into macOS |
| MediaPipe Hand Landmarker (Google, Apache-2.0) | 21 3D keypoints | real-time, but runs on the CPU (or GPU via the Metal delegate) | the strongest cross-platform alternative; same keypoint layout, so the engine could switch to it |
| RTMPose-hand / RTMW (MMPose) | 21 2D keypoints, accurate | needs PyTorch/ONNX and a separate hand detector | more accuracy than this task needs, and a heavier runtime |
| HaMeR / WiLoR (3D hand mesh, 2024–25 state of the art) | full MANO mesh | ViT-based, GPU-heavy, far from "background" | overkill: the gestures only need keypoints |
| OpenPose hand | 21 keypoints | heavy, non-commercial license | ✗ |

For this task, the best quality per watt comes from Vision's hand-pose model on the Neural
Engine. It is accurate enough, and the CPU and GPU stay free. The gesture engine works on
the standard 21-point layout, so it can also take MediaPipe or any other 21-point tracker.

**Low resource use**

- 640×480 capture in the camera's native YUV format, so there is no color conversion.
- Adaptive frame rate: with a hand in view the camera runs at 30 fps; a still hand is
  processed at 15 fps by skipping frames (no camera reconfiguration, so moving again is
  instant). After 2 s with no hand in view the camera itself slows down and only 5 frames
  per second are processed.
- Pausing stops the camera session.
- The gesture logic is a few hundred lines of arithmetic per frame (One-Euro filtering,
  distance ratios), so its cost is negligible.
- Run with `--stats` to log fps, inference time, and process CPU % every 5 s.

**App vs. repo.** For now this is a Swift package you run from the repo, which keeps
iteration fast. When the gestures feel right, the next step is to wrap the same binary in a
small menu-bar `.app` with a LaunchAgent so it starts at login and has its own permission
entry.

## Layout

```
Sources/HandsFullCore/   pure gesture logic (no OS calls), unit-tested
  Hand.swift             landmarks, features (pinch/reach/spread), pose classes
  GestureEngine.swift    state machine: hands → Actions
  Config.swift           every tunable
  Filters.swift          One-Euro filter
Sources/handsfull/       the macOS app
  Camera.swift           AVFoundation capture + adaptive fps
  HandTracker.swift      Vision on the Neural Engine → HandObservation
  ActionExecutor.swift   Actions → CGEvents / keys / system features
  SystemActions.swift    Mission Control, Apps, Notification Center, gesture synthesis
  UI.swift               preview window, menu bar item, global hotkey
  AppController.swift    wiring, options, permissions, stats
Tests/                   engine tests driven by synthetic hands
```

## Notes and limitations

- Pinch, rotate, and smart zoom use undocumented gesture events, the same technique Mac
  Mouse Fix uses. `--probe` shows whether your macOS accepts them. If magnify fails, run
  with `--no-gesture-synth`: zoom then falls back to ⌘+ / ⌘−.
- Swipe between pages uses ⌘[ / ⌘], which works in browsers, Finder and most apps. It is
  not the animated swipe.
- The camera indicator light stays on while HandsFull is active. That is expected; pause
  with ⌃⌥H to turn the camera off.
