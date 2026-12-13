# Store screenshots

App Store screenshots are made from the Debug build showing an invented sample library, never from real recordings. Reuse these tools; extend them when a new shot needs something they cannot do yet.

## 1. Build the sample library

`scripts/demo-library/make-demo-library.py` turns a notes file into `library.json` plus audio spoken by macOS `say`, so playback, the waveform and tap-to-play line up with the text.

- `notes-en.json` and `notes-zh.json` are the store sets; `notes.json` is the default.
- A note with `"speakers"` (voice → name) also gets speaker labels.
- `durationSeconds` sets the length shown in the list; `recordingSeconds` shows the note mid-recording with its text as the live transcript (`VOICELY_DEMO_RECORDING=1`).

The app is sandboxed, so the output goes inside its container:

```bash
DIR=~/Library/Containers/com.hellotaotao.Voicely/Data/tmp/demo-library
scripts/demo-library/make-demo-library.py "$DIR" scripts/demo-library/notes-en.json
```

## 2. Launch the Debug app in demo mode

`VOICELY_DEMO_DIR="$DIR"` makes the Debug app load the sample library into an in-memory store (`Voicely/DemoLibrary.swift`, Debug only). Other launch variables set up a shot:

| Variable | Effect |
|---|---|
| `VOICELY_DEMO_SELECT=<title>` | Opens that note |
| `VOICELY_DEMO_SEARCH=<text>` | Fills in the search field |
| `VOICELY_DEMO_SEEK=<seconds>` | Moves playback to that point |
| `VOICELY_DEMO_SETTINGS=1` | Opens Settings |
| `VOICELY_DEMO_RECORDING=1` | Shows the note with `recordingSeconds` as a live recording |
| `VOICELY_DEMO_SNAPSHOT=<file.png>` | Mac: draws the window into that PNG after `VOICELY_DEMO_SNAPSHOT_DELAY` seconds (default 8) and quits; needs no screen-recording access |

Quit the installed Voicely first; it shares the bundle identifier.

## 3. Capture

- **Mac:** run the Debug app binary with the variables above and `VOICELY_DEMO_SNAPSHOT`. The PNG is the window at 2× scale, so a 1440×900 window gives the 2880×1800 Mac store size.
- **iPhone, iPad:** `VoicelyUITests/AppStoreScreenshots.swift` on a simulator. `testCaptureScreenshots` takes the fixed set; `testCapturePlan` takes every shot listed in the JSON at `VOICELY_SHOT_PLAN` (name, language, launch variables, landscape, wait, scroll). Pass the variables with the `TEST_RUNNER_` prefix; the file header has the command. Set the simulator's status bar, locale and appearance before running.

## 4. Compose the store images

The raw captures become store images (headline, device frame, callouts) in HTML templates rendered with headless Chrome. That part is marketing material and stays out of git: it lives in `promo/app-store-release/` on the development Mac, with the latest set in `screenshots-<version>/` (`render.sh` for Mac, `render-device.sh` for iPhone, iPad and Duo). Start from the latest set instead of building a new pipeline.
