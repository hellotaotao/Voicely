#!/usr/bin/env python3
"""Build the invented sample library that the Debug build shows in demo mode.

Reads notes.json next to this script, or the notes file given as the second
argument (notes-en.json and notes-zh.json hold the store screenshot sets). Notes whose sentences name a voice get
real audio from macOS `say`, joined with short pauses, so playback, the
waveform and tap-to-play line up with the text. A note with "speakers"
(voice -> name) also gets speaker labels. A sentence can set "gain" (quieter
speech) and "pauseAfter" (seconds of silence after it). Writes library.json and the
audio files into the output directory.

The app is sandboxed, so the output has to be inside its container:

  DIR=~/Library/Containers/com.hellotaotao.Voicely/Data/tmp/demo-library
  scripts/demo-library/make-demo-library.py "$DIR" [notes.json]
  NSUnbufferedIO=YES VOICELY_DEMO_DIR="$DIR" <DerivedData>/Debug-maccatalyst/Voicely.app/Contents/MacOS/Voicely

Quit the installed Voicely first; it shares the bundle identifier.
"""

import array
import json
import subprocess
import sys
import tempfile
import wave
from pathlib import Path

PAUSE_SECONDS = 0.45
SAMPLE_RATE = 22050


def run(*args: str) -> str:
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout.strip()


def build_audio(note: dict, out_dir: Path) -> tuple[str, list[dict]]:
    timed = []
    frames = bytearray()
    pause = bytes(int(SAMPLE_RATE * PAUSE_SECONDS) * 2)
    with tempfile.TemporaryDirectory() as tmp:
        for index, sentence in enumerate(note["sentences"]):
            piece = Path(tmp) / f"s{index}.wav"
            # "speak" overrides what the voice reads, e.g. Traditional characters for a Hong Kong voice.
            spoken = sentence.get("speak", sentence["text"])
            run("say", "-v", sentence["voice"], f"--data-format=LEI16@{SAMPLE_RATE}", "-o", str(piece), spoken)
            with wave.open(str(piece)) as reader:
                assert reader.getnchannels() == 1 and reader.getsampwidth() == 2
                audio = reader.readframes(reader.getnframes())
            if "gain" in sentence:
                # Quieter speech, e.g. chatter after a meeting for the suggested end cut.
                samples = array.array("h", audio)
                audio = array.array("h", (int(s * sentence["gain"]) for s in samples)).tobytes()
            start = len(frames) / 2 / SAMPLE_RATE
            frames += audio
            timed.append({"text": sentence["text"], "start": round(start, 3), "end": round(len(frames) / 2 / SAMPLE_RATE, 3)})
            # "pauseAfter" leaves a longer silence, e.g. a recorder left running after a meeting.
            frames += bytes(int(SAMPLE_RATE * sentence["pauseAfter"]) * 2) if "pauseAfter" in sentence else pause
        joined = Path(tmp) / "joined.wav"
        with wave.open(str(joined), "wb") as writer:
            writer.setnchannels(1)
            writer.setsampwidth(2)
            writer.setframerate(SAMPLE_RATE)
            writer.writeframes(bytes(frames))
        name = f"{note['id']}.m4a"
        run("afconvert", "-f", "m4af", "-d", "aac", str(joined), str(out_dir / name))
    return name, timed


def main() -> None:
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    out_dir = Path(sys.argv[1]).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    notes_path = Path(sys.argv[2]) if len(sys.argv) == 3 else Path(__file__).parent / "notes.json"
    source = json.loads(notes_path.read_text())

    notes = []
    for note in source["notes"]:
        entry = {key: note[key] for key in ("title", "hoursAgo", "folderSlot", "engine")}
        if "recordingSeconds" in note:
            # Mid-recording: the text is the live transcript, there is no audio yet.
            entry["recordingSeconds"] = note["recordingSeconds"]
            entry["sentences"] = [{"text": sentence["text"]} for sentence in note["sentences"]]
        elif all("voice" in sentence for sentence in note["sentences"]):
            entry["audioFile"], entry["sentences"] = build_audio(note, out_dir)
            if "speakers" in note:
                # Speaker labels: voices map to names, numbered in order of first appearance.
                numbers: dict[str, int] = {}
                for sentence, timed in zip(note["sentences"], entry["sentences"]):
                    timed["speaker"] = numbers.setdefault(sentence["voice"], len(numbers) + 1)
                entry["speakerNames"] = {str(numbers[voice]): name for voice, name in note["speakers"].items()}
            if "durationSeconds" in note:
                # A believable meeting length for the list; the audio itself is short.
                entry["durationSeconds"] = note["durationSeconds"]
        else:
            entry["durationSeconds"] = note["durationSeconds"]
            entry["sentences"] = [{"text": sentence["text"]} for sentence in note["sentences"]]
        if note.get("failed"):
            entry["failed"] = True
        notes.append(entry)

    library = {"folders": source["folders"], "notes": notes}
    (out_dir / "library.json").write_text(json.dumps(library, ensure_ascii=False, indent=2))
    print(f"Wrote {len(notes)} notes to {out_dir}")


if __name__ == "__main__":
    main()
