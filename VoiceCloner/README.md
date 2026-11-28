# Voice Cloner

A macOS app (SwiftUI) that clones your voice from the Mac microphone, then says anything you type in that voice: in different emotions, or sung, rapped, whispered or robotic. Setup works like "Hey Siri" setup: a glowing orb listens while you read six lines, and it notices on its own when you start and stop.

Everything runs on this Mac. The voice model is IndexTTS2 (8-bit MLX) from `../VoiceEngine/indextts2`.

## Run it

```sh
./build-app.sh --open        # builds VoiceCloner.app here and opens it
```

The app starts the engine itself (about 15–30 s while the model loads) and stops it when you quit. The engine log is at `~/Library/Logs/VoiceCloner/engine.log`.

## ALTER: the terminal version

```sh
cd ~/Downloads/alter && ./alter      # builds on first run, then starts
```

A voice console in green phosphor: type a line and press enter to hear it in your voice. Everything else is a `/command`. Typing `/` opens a menu of all of them, tab completes commands, moods, voices and file paths, and ↑↓ brings back earlier lines like a shell. The screen shows a live oscilloscope of the real voice (yours in green, your alter's in cyan, matrix rain while a line is being made), a timestamped log, panels for the voice, mood and clips, and a status bar. It does everything the app does: hands-free voice setup, 11 emotions, Sing, Rap, Whisper and Robot.

| Type | What happens |
|---|---|
| any text, ⏎ | say it in the current mood (tab / shift-tab change the mood) |
| `/angry I've had it` | say one line in a mood: `/happy`, `/sad`, `/sing`, `/rap`, `/whisper`, `/robot`… (alone, it switches mood) |
| `/new [name]` | clone your voice with the mic: read six short lines, hands-free |
| `/clone <file>` | clone a voice from an audio or video file (or just drag the file into the window) |
| `/add <mood> <file>` · `/redo <mood>` | teach this voice a mood from a file · re-record one take with the mic |
| `/voices` · `/use 2` · `/rename` · `/delete` | manage voices |
| `/clips` · `/play [n]` · `/finder [n]` | list, replay or reveal clips |
| `/quality best\|fast\|realtime` · `/melody pop` · `/tempo 96` · `/mic [n]` | settings |
| `/help` · `/clear` · `/quit` | |

Keys: esc stops playback, pgup/pgdn scroll the log, ^L clears it, ^C quits. Lyrics for `/sing` and `/rap`: split lines with ` / ` or paste them. While recording: ⏎ = done talking, `s` skip, `r` redo, tab switches microphone, esc cancels.

## Cloning from recordings (terminal and browser)

Both ALTER versions can build a voice from audio you already have: voice memos, a podcast, an interview, the sound of a video. Any format ffmpeg or the browser can read works (wav, mp3, m4a, aac, flac, ogg, opus, mp4, mov…), up to 30 minutes per file.

ALTER reads the whole file and picks the clearest 14 seconds. It weighs talking over singing, music beds and steady noise, because speech rises and falls with every syllable (6–9 dB between 40 ms frames) and those don't (2–3 dB), and it avoids distortion. The file shows as a waveform with that stretch lit up: move it, listen to it, then clone. The first recording becomes the voice itself (Natural); extra recordings can teach Happy, Angry, Sad, Whisper and Hype.

- Terminal: drag the file into the window (or `/clone <file>`, with tab completing the path). `←→` moves the selection, `⇧←→` or `[ ]` jumps 5 s, `space` listens, ⏎ uses it; then name the voice and confirm. `/add happy <file>` teaches an existing voice a mood.
- Browser: **Clone from recordings** on the new-voice screen or in the voice menu, or drop files anywhere on the page. Drag the light on each waveform; arrow keys and space work too.

Both ask you to confirm the voice is yours or that the person agreed. Only clone voices you have permission to use, and don't use a cloned voice to fool anyone.

## ALTER in the browser

```sh
cd ~/Downloads/alter && ./alter-web     # starts the engine if needed and opens http://127.0.0.1:7870
```

A separate design for the web: an ultramarine page, the Anybody variable font (bundled, SIL Open Font License) and a live 3D landscape drawn from the voice's spectrum, white for you and yellow for your alter. The ALTER wordmark stretches wider as anyone talks. It records the six takes hands-free in the browser (with the browser's echo cancellation, noise suppression and auto gain turned off, so the take stays clean), streams speech as it's made, and lists every clip with play and download.

`VoiceWeb/serve.py` is standard-library Python. It serves `VoiceWeb/public/`, forwards `/api/*` to the engine on 127.0.0.1:7863 and lists clips from `outputs/cloner/`. Everything stays on 127.0.0.1.

## ALTER terminal tips

Use a big window (140×40 or more): under 104 columns the side panels hide. The first time you record, macOS asks to let your terminal app use the microphone. `./alter --snapshot <folder>` renders every screen to PNG.

## Using it

The interface follows the Mac’s light or dark appearance, with a resizable voice library, script editor, and settings inspector. The glowing orb, animated waveform, and reactive window-edge glow remain. Animations respect Reduce Motion.

1. **Create a voice.** Choose **New Voice…** (⌘N), name it, and choose a microphone. Read the Natural phrase. The recording starts and stops automatically. Natural is required; the other five deliveries are optional. Choose **Finish Setup** after Natural to continue, or record the remaining phrases.
2. **Studio.** Select a voice in the library, write a script, choose a delivery in the right inspector, and choose **Generate Speech** (⌘↩). Escape stops playback or generation.
   - Deliveries: Natural, Happy, Angry, Sad, Excited, Scared, Calm, Surprised, Sinister, Flirty, Sarcastic. The inspector indicates when a delivery uses your own recording.
   - Perform: **Sing** (Pop / Ballad / Lullaby / Soul / Anthem melodies, harmony, backing music), **Rap** (16th-note flow over a boom-bap beat, adjustable BPM), **Whisper**, **Robot**.
   - Quality: Best is the default, using the full voice reference and 25 diffusion steps. Realtime and Fast trade quality for earlier playback.
3. **Recordings.** The waveform-and-microphone toolbar button opens **Voice Recordings**, where you can play, add, or replace each take. You can also right-click a voice in the library to rename it, record a delivery, or delete it.
4. **Clips.** Generated audio is saved as WAV files in `VoiceEngine/indextts2/outputs/cloner/`. Play or drag items from Recent Clips. Right-click for export, Finder, reuse text, or Trash. The inspector toolbar button shows or hides settings and recent clips.

Voice references keep their original vocal texture. “Reduce background hum” is on by default and targets low background noise in generated speech, including underneath words, while protecting strong voice harmonics and upper-frequency detail. Switch it off to compare the unfiltered output. Whisper effects retain their intended breathiness; musical accompaniment is added after speech cleanup. Short chunk fades prevent boundary clicks, and peaks are kept below clipping with a constant gain adjustment. Voices processed by the earlier reference noise fix are restored from their original takes when those backups match the current recordings; all versions are retained for rollback. Previously generated clips keep their original audio.

**Getting a clean clone.** The model copies your recording very faithfully, including its room echo, distance from the mic and any processing. So the *Natural* take matters most:
- Sit close to the Mac (about 30 cm), in a quiet room, and talk at your normal volume.
- Keep the Mac's mic mode on **Standard**. Voice Isolation (Control Center › Mic Mode) makes clones sound processed and scratchy, and the app warns you when it's on.
- Read the whole Natural line. It's about 15 s, which is the most the model uses.

**Microphone:** the app picks the Mac's built-in mic by default. AirPods and other Bluetooth mics record in low-quality call mode, which makes a worse clone. Switch mics from the picker under the orb.

## How singing and rapping work

IndexTTS2 can only speak. So the engine first speaks each lyric line in your cloned voice. Then `perform.py`:

1. Finds the syllables (pYIN pitch tracking, split at loudness dips).
2. Re-times each syllable with TD-PSOLA. This keeps your formants, so it still sounds like you.
3. For singing, moves each syllable onto a melody note, with glide and vibrato. The key is picked from your speaking pitch.

Rap keeps your natural pitch and snaps the syllables onto a 16th-note grid over a synthesised beat. It sounds like tuned or auto-tuned singing, not a trained singer.

## Files

| File | What it does |
|---|---|
| `Sources/VoiceCloner/App.swift` | App entry, root view, boot and welcome screens |
| `EnrollmentView.swift` | Guided recording, progress, quality feedback, optional deliveries and completion |
| `StudioView.swift` | Native voice library, editor, settings inspector, recent clips and recordings sheet |
| `DesignSystem.swift` | Adaptive surfaces, native actions, microphone control and shared layout components |
| `Effects.swift` | Glowing orb, Siri wave, window-edge glow and success check |
| `AppModel.swift` | App state; hands-free recording (voice activity detection, auto-stop) |
| `Audio.swift` | Mic capture with device choice, streaming playback, WAV encoding |
| `EngineClient.swift` / `EngineProcess.swift` | HTTP client for the engine; starts and stops the engine |
| `Catalog.swift` | Styles, colors, example lines and the six enrollment phrases |
| `Snapshots.swift` | `--snapshot <dir>` renders 17 native window previews in light/dark and compact layouts; `--selftest <wav>` tests the audio pipeline |
| `Sources/Alter/*` | ALTER, the terminal version: diffing truecolor renderer, logo and wave visuals, screens. Shares the engine, audio and catalog code via `Shared-*.swift` symlinks |
| `../alter` | Launcher: builds ALTER if needed and runs it |
| `../VoiceEngine/indextts2/cloner_server.py` | Engine API on 127.0.0.1:7863: voices, takes, streaming `/speak` |
| `../VoiceEngine/indextts2/perform.py` | Sing, rap, whisper and robot DSP |

Only clone your own voice, or a voice you have clear permission to use.
