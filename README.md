<p align="center">
  <img src="docs/screenshots/terminal-boot.png" width="860" alt="ALTER starting up in the terminal: the ALTER logo over falling green characters, with a boot log reporting the engine, model, voices and microphone">
</p>

<h1 align="center">ALTER</h1>

<p align="center">
  <b>Clone your voice on your own Mac, then make it say, sing or rap anything.</b><br>
  Terminal console · web app · native macOS app · 100% offline<br>
  <sub>Made by Ardit · open source</sub>
</p>

ALTER learns a voice from six short lines you read into the microphone, or from recordings you already have, like voice memos, a podcast or the sound of a video. Then it speaks any text in that voice in 11 moods, sings it to a melody, raps it over a beat, whispers it, or turns it into a robot. All three versions run on the same local engine, built on the [IndexTTS2](https://github.com/index-tts/index-tts) model running on Apple Silicon through MLX. Your recordings never leave your computer.

> [!IMPORTANT]
> **Only clone your own voice, or the voice of someone who has said yes.** Don't use ALTER for deepfakes, impersonation or fraud. Read [Responsible use](#responsible-use) before you start.

**Contents:** [The three versions](#the-three-versions) · [What it can do](#what-it-can-do) · [How it works](#how-it-works) · [Requirements](#requirements) · [Install](#install) · [Using ALTER](#using-alter) · [Editing the code](#editing-the-code) · [Engine API](#engine-api) · [Troubleshooting](#troubleshooting) · [Responsible use](#responsible-use) · [Credits and license](#credits-and-license)

---

## The three versions

### 1. Terminal: `./alter`

A voice console in green phosphor. Type a line and press Enter to hear it in your voice. Everything else is a `/command`, with a menu, tab completion and history, like a shell. A live oscilloscope draws the real voice: yours in green, your clone's in cyan.

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/terminal-console.png" alt="The ALTER console with the command menu open"><br><sub>Type <code>/</code> for the command menu. The prompt shows the voice and mood.</sub></td>
    <td width="50%"><img src="docs/screenshots/terminal-recording.png" alt="Recording a take: the oscilloscope follows the microphone"><br><sub>Hands-free setup: it hears when you start and stop reading.</sub></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/terminal-synthesizing.png" alt="Cyan character rain while the voice engine makes a sung line"><br><sub>While a line is being made, the scope fills with rain.</sub></td>
    <td><img src="docs/screenshots/terminal-clone.png" alt="Cloning from a dropped audio file: the whole file as a waveform with the chosen 14 seconds lit"><br><sub>Drag a recording into the window to clone the voice in it.</sub></td>
  </tr>
</table>

### 2. Web: `./alter-web`

An ultramarine page with a live 3D landscape built from the voice's frequency spectrum: white for you, yellow for your alter. The ALTER wordmark stretches wider as anyone talks, using the variable width of the Anybody font.

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/web-singing.png" alt="The studio while the cloned voice sings: a yellow mountain range of ridgelines above the lyrics"><br><sub>Your alter singing. The landscape is its real spectrum.</sub></td>
    <td width="50%"><img src="docs/screenshots/web-thinking.png" alt="Yellow ridges sweeping across the landscape while the engine works"><br><sub>Type the line, pick a mood, press Speak.</sub></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/web-recording.png" alt="Recording the Natural take in the browser, with a white landscape from the microphone"><br><sub>Recording in the browser, with voice processing switched off for a clean take.</sub></td>
    <td><img src="docs/screenshots/web-import.png" alt="Clone from recordings: two files with waveforms, each with a highlighted 14-second selection"><br><sub>Clone from recordings: drag the highlight, listen, then clone.</sub></td>
  </tr>
</table>

### 3. Mac app: `VoiceCloner.app`

A native SwiftUI app styled like a recording booth. The script is laid out like a screenplay, with the mood as a stage direction. A glass orb shows the voice as a slowly turning 3D knot of light, drawn from the real audio.

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/mac-studio.png" alt="The studio: voices on the left, the script with the direction (furious) in the middle, the orb and clips on the right"><br><sub>The studio: voices, script, moods, clips.</sub></td>
    <td width="50%"><img src="docs/screenshots/mac-recording.png" alt="Recording the Angry take, with the orb drawing the live voice"><br><sub>Recording the six takes, with one lamp per take.</sub></td>
  </tr>
</table>

## What it can do

| | Terminal | Web | Mac app |
|---|:-:|:-:|:-:|
| Clone a voice from the mic (six lines, hands-free) | ✓ | ✓ | ✓ |
| Clone from audio or video files | ✓ | ✓ | |
| 11 moods: natural, happy, angry, sad, excited, scared, calm, surprised, sinister, flirty, sarcastic | ✓ | ✓ | ✓ |
| Sing (5 melodies, harmony, backing music), rap (beat, tempo), whisper, robot | ✓ | ✓ | ✓ |
| Speech starts playing while the rest is still being made | ✓ | ✓ | ✓ |
| Several voices, re-record single takes | ✓ | ✓ | ✓ |
| Clip history | `/clips`, `/play` | drawer with download | list with drag and drop |
| Live voice visual | oscilloscope | 3D spectrum landscape | orb with voice knot |

- **Hands-free setup.** The mic opens, ALTER measures the room's noise floor, starts recording when you start reading and stops after a pause. Each take is checked for length, level, distortion and background noise.
- **Moods that sound like you.** Natural is the voice itself. Happy, Angry, Sad, Whisper and Hype takes teach it how *you* sound in those moods. Moods without a take use the model's built-in emotion control.
- **Cloning from recordings.** ALTER reads the whole file, up to 30 minutes, and lights up the clearest 14 seconds of one person talking. It skips singing, music beds and steady noise, because talking rises and falls with every syllable and those don't. You can move the pick and listen before cloning.
- **Local only.** The engine listens on `127.0.0.1` and blocks outgoing network connections while it runs.

## How it works

```mermaid
flowchart LR
    subgraph fronts["Front ends: pick one"]
        T["ALTER terminal<br/>./alter<br/>Swift, 24-bit color"]
        M["Mac app<br/>VoiceCloner.app<br/>SwiftUI"]
        W["ALTER web<br/>./alter-web<br/>HTML, Canvas, Web Audio"]
    end
    S["serve.py<br/>127.0.0.1:7870<br/>static files, /api proxy,<br/>clip list, ffmpeg decode"]
    subgraph engine["Voice engine: Python, 127.0.0.1:7863"]
        API["cloner_server.py<br/>FastAPI"]
        PREP["Take prep<br/>trim, level, checks"]
        TTS["IndexTTS2<br/>MLX 8-bit on the GPU"]
        VOC["BigVGAN vocoder<br/>+ soft limiter"]
        CLEAN["audio_cleanup.py<br/>hum reduction"]
        PERF["perform.py<br/>sing, rap, whisper, robot"]
    end
    VOICES[("data/cloned-voices<br/>your takes")]
    CLIPS[("outputs/cloner<br/>clips")]
    T -- HTTP --> API
    M -- HTTP --> API
    W --> S
    S -- "/api/*" --> API
    API --> PREP --> VOICES
    API --> TTS --> VOC --> CLEAN --> PERF --> CLIPS
    VOICES -.->|voice + mood reference| TTS
```

What happens when you press Enter:

```mermaid
sequenceDiagram
    participant You
    participant App as Terminal, web or Mac app
    participant Engine as Engine (cloner_server.py)
    participant Model as IndexTTS2 on MLX
    You->>App: text + mood
    App->>Engine: POST /speak
    Engine->>Model: speaker = your Natural take<br/>emotion = your mood take + emotion vector
    loop each chunk of the line
        Model-->>Engine: speech tokens → mel → BigVGAN → audio
        Engine-->>App: frame (float32 PCM, 22.05 kHz)
        App-->>You: plays while the rest is made
    end
    Engine-->>App: done: saved to outputs/cloner/*.wav
```

**Singing and rapping.** IndexTTS2 can only speak, so the engine first speaks each lyric line in your voice. `perform.py` then finds the syllables (pYIN pitch tracking), re-times them with TD-PSOLA, which keeps your formants so it still sounds like you, and moves them onto a melody (sing) or a 16th-note grid over a synthesized beat (rap). Expect tuned or auto-tuned singing, not a trained singer.

## Requirements

| | |
|---|---|
| **Computer** | A Mac with Apple Silicon (M1 or newer). The engine runs on Apple's MLX, so Intel Macs, Windows and Linux aren't supported. |
| **macOS** | 14 Sonoma or newer. Developed and tested on an M1 Max with 64 GB of memory. |
| **Memory** | 16 GB or more recommended. |
| **Disk** | About 12 GB: around 8 GB of model weights and 3 GB of Python environments. |
| **Tools** | Xcode Command Line Tools (Swift 6), [Homebrew](https://brew.sh), Python 3.11, ffmpeg, git |
| **Terminal version** | Any terminal with 24-bit color: iTerm2, Ghostty, kitty, WezTerm, Warp, the VS Code terminal, or Terminal.app on macOS 26 and newer. Use a window at least 104 columns wide for the side panels; 140×40 looks best. |
| **Web version** | A current browser on the same Mac (tested in Chrome). The page is served from `127.0.0.1`. |
| **Microphone** | The Mac's built-in mic gives the cleanest clone. Bluetooth headsets record in low-quality call mode. |

## Install

```sh
# 1. Tools
xcode-select --install
brew install python@3.11 ffmpeg git

# 2. Get ALTER
git clone https://github.com/arditbe/voicecloner.git
cd voicecloner

# 3. Download the voice model and build its Python environments (once, about 12 GB)
cd VoiceEngine/indextts2
./setup.sh        # IndexTTS2 weights and helper models from Hugging Face
./setup_mlx.sh    # the MLX port, and an 8-bit copy of the model for Apple Silicon
cd ../..
```

Then start the version you want. Each one starts the engine if it isn't already running:

```sh
./alter                                    # terminal (builds itself on first run)
./alter-web                                # browser: opens http://127.0.0.1:7870
cd VoiceCloner && ./build-app.sh --open    # Mac app: builds VoiceCloner.app and opens it
```

The first start takes 15–60 seconds while the model loads. The first time you record, macOS asks to let your terminal, browser or the app use the microphone.

## Using ALTER

### Terminal

Type anything and press Enter: it's spoken in your voice. Tab and Shift+Tab change the mood.

| Type | What happens |
|---|---|
| `Hello there` + Enter | say it in the current mood |
| `/angry I've had it` | say one line in a mood. Moods: `/natural /happy /angry /sad /excited /scared /calm /surprised /sinister /flirty /sarcastic`. Alone, a mood command switches the mood. |
| `/sing line one / line two` | sing it; separate lyric lines with ` / ` or paste them |
| `/rap bar one / bar two` · `/whisper …` · `/robot …` | rap over a beat, whisper, robot voice |
| `/new [name]` | clone your voice with the mic: read six short lines |
| `/clone <file>` | clone a voice from an audio or video file. Tab completes paths. You can also just drag the file into the window. |
| `/add <mood> <file>` | teach the current voice a mood from a file |
| `/redo <mood>` | re-record one take with the mic |
| `/voices` · `/use 2` · `/rename <name>` · `/delete` | manage voices |
| `/clips` · `/play [n]` · `/finder [n]` | list, replay or show clips in Finder |
| `/quality best\|fast\|realtime` · `/melody pop` · `/tempo 96` · `/mic [n]` | settings |
| `/help` · `/clear` · `/quit` | |

Keys: Esc stops playback, ↑↓ brings back earlier lines, PgUp/PgDn scroll the log, Ctrl+L clears it, Ctrl+C quits.

While recording: Enter = done talking, `s` skip, `r` redo, Tab switches microphone, Esc cancels. While choosing part of a file: `←→` move, `⇧←→` or `[` `]` jump 5 s, Space listens, Enter clones.

### Web

1. Run `./alter-web`.
2. First time: name your voice and read the six lines, or click **Clone from recordings instead** and drop in files.
3. In the studio, type in the big text field, pick a mood, and press **Speak** (or ⌘↵). Sing and Rap show melody, tempo, harmony and music options.
4. **Clips** lists everything you've made, with play and download. The voice menu (top right) switches voices, re-records takes, and creates new voices from the mic or from recordings.

### Mac app

1. Build and open it: `cd VoiceCloner && ./build-app.sh --open`. You can then drag `VoiceCloner.app` into Applications or the Dock.
2. **Record a new voice**: name it, check that the orb reacts to your mic, then read the six lines.
3. In the studio, write the line, click a mood, and press **Speak** (⌘↩). Use **Takes** to replay or re-record individual takes. Drag clips from the list into any app.

### Tips for a clean clone

- Sit about 30 cm from the Mac in a quiet room and talk normally. The clone copies everything: room echo, distance, background noise.
- Set the Mac's **Mic Mode to Standard** (Control Center › Mic Mode). Voice Isolation makes clones sound processed.
- Read the whole Natural line (about 15 seconds, the most the model uses). Natural matters most.
- From recordings: choose a part where only one person talks, with no music under it.

## Editing the code

```
voicecloner/
├── alter                     terminal launcher (rebuilds when sources change)
├── alter-web                 web launcher (starts serve.py, which starts the engine)
├── VoiceCloner/              Swift package: the Mac app and the terminal app
│   ├── Package.swift
│   ├── build-app.sh          builds VoiceCloner.app
│   └── Sources/
│       ├── VoiceCloner/      SwiftUI Mac app
│       │   ├── App.swift, StudioView.swift, EnrollmentView.swift   screens
│       │   ├── DesignSystem.swift, Effects.swift                   colors, buttons, voice orb
│       │   ├── AppModel.swift                                      state, hands-free recording
│       │   ├── Audio.swift                                         mic capture, playback, WAV
│       │   ├── EngineClient.swift, EngineProcess.swift             talks to and starts the engine
│       │   └── Catalog.swift                                       moods, sample lines, setup lines
│       └── Alter/            terminal app; Shared-*.swift are symlinks to the Mac app's
│           ├── AlterApp.swift    console: commands, prompt, panels, log
│           ├── Import.swift      cloning from files: decode, pick the best 14 s
│           ├── Visuals.swift     palette, logo, oscilloscope, rain
│           └── Canvas.swift, Terminal.swift   cell renderer, raw-mode terminal, keys
├── VoiceWeb/
│   ├── serve.py              local server: page, /api proxy, clip list, ffmpeg fallback
│   └── public/               index.html, style.css, app.js, fonts/ (no build step)
├── VoiceEngine/indextts2/    Python engine
│   ├── cloner_server.py      HTTP API, voices and takes, streaming /speak, moods
│   ├── perform.py            sing, rap, whisper, robot
│   ├── audio_cleanup.py      hum reduction and output cleanup
│   ├── fast_mlx.py           streaming MLX synthesis, quality presets
│   └── setup.sh, setup_mlx.sh, setup_models.py, prepare_mlx.py   one-time setup
└── docs/screenshots/
```

### Where to change things

| To change… | Edit |
|---|---|
| A mood, or add a new one | `STYLES` in `cloner_server.py` (emotion vector: happy, angry, sad, afraid, disgusted, melancholic, surprised, calm), plus `Catalog.swift` (Mac app and terminal) and `STYLES` in `VoiceWeb/public/app.js` |
| The lines people read during setup | `EnrollStep.all` in `Catalog.swift`, `TAKES` in `app.js` |
| Terminal colors, logo, commands | `Pal` and `Logo` in `Visuals.swift`; `commands` and `run(_:)` in `AlterApp.swift` |
| The web look | the `:root` color tokens in `style.css`; the landscape is `terrain` in `app.js` |
| The Mac app look | `Booth` in `DesignSystem.swift`; the orb is `VoiceOrb` in `Effects.swift` |
| Speed and quality | `PRESETS` in `fast_mlx.py` |
| Melodies, beats, tuning | `MELODIES`, `beat_track` and `sing` in `perform.py` |
| How takes are leveled and checked | `prepare_take` and `TAKE_LEVEL_DB` in `cloner_server.py` |
| How files are scanned for the best part | `analyze` in `Import.swift` (terminal) and in `app.js` (web) |
| Ports | engine `--port` in `cloner_server.py` and `EngineClient.port`; web `ALTER_WEB_PORT` (default 7870) |

### After editing

| Part | How to see your change |
|---|---|
| Terminal | run `./alter`; it rebuilds when a source file is newer than the binary |
| Mac app | `cd VoiceCloner && ./build-app.sh --open` |
| Web page | reload the browser tab. Restart `./alter-web` after changing `serve.py`. |
| Engine | quit whichever front end started it and start one again |

### Checks

```sh
cd VoiceEngine/indextts2 && ./run-python.sh test_audio_cleanup.py     # engine tests, no model needed
VoiceCloner/.build/release/alter --snapshot /tmp/alter-shots         # render every terminal screen to PNG
VoiceCloner/VoiceCloner.app/Contents/MacOS/VoiceCloner --snapshot /tmp/app-shots   # same for the Mac app
VoiceCloner/VoiceCloner.app/Contents/MacOS/VoiceCloner --selftest some-voice.wav   # full round trip against a running engine
```

## Engine API

The engine listens on `http://127.0.0.1:7863` (the web server forwards `/api/*` to it).

| Method and path | Does |
|---|---|
| `GET /health` | `{ready, stage, error, melodies, styles}` |
| `GET /voices` · `POST /voices {name}` | list or create voices |
| `PATCH /voices/{id} {name}` · `DELETE /voices/{id}` | rename or delete a voice |
| `GET /voices/{id}/takes/{kind}` · `POST /voices/{id}/takes/{kind}` | play or upload a take (body: any audio file); `kind` is `natural`, `happy`, `angry`, `sad`, `whisper` or `hype` |
| `POST /speak` | JSON `{voice_id, text, style, intensity, profile, melody, bpm, harmony, backing, reduce_noise}`. Streams frames: `uint32 json length, json, uint32 pcm length, float32 PCM mono 22.05 kHz`. Frame types are `status`, `chunk`, `done` and `error`. |

## Troubleshooting

| Problem | Fix |
|---|---|
| Stuck on "engine starting" | Look at `~/Library/Logs/VoiceCloner/engine.log`. If it says an environment is missing, run `setup.sh` and `setup_mlx.sh` again. |
| "isn't sending any sound" or no recording | Allow the microphone for your terminal, browser or the app in System Settings › Privacy & Security › Microphone. Then pick the built-in mic. |
| The clone sounds processed or scratchy | Set Mic Mode to Standard, don't use a Bluetooth mic, and re-record Natural closer to the Mac in a quiet room. |
| The terminal looks broken | Use a terminal with 24-bit color and make the window bigger. |
| Port already in use | Another copy of the engine or the web server is running; the launchers reuse it. Quit the other copy to restart it. |

## Responsible use

ALTER is built for cloning **your own voice**, or a voice whose owner has given you clear permission. Good uses include your own videos and projects, accessibility, prototyping, and creative work with people who agreed to take part.

**Do not use ALTER to:**

- impersonate a real person, living or dead, without their consent;
- make deepfakes: audio meant to make anyone believe a person said something they didn't;
- defraud, scam or manipulate anyone, including fake calls and voice messages or getting past voice authentication;
- harass, threaten, defame or embarrass someone, or put their voice in sexual or abusive content;
- spread misinformation, including political or news content in someone else's voice.

**When you share audio made with ALTER, say that it's synthetic.** Laws about voice cloning, consent, deepfakes and personality rights differ between countries and keep changing; you are responsible for following the ones that apply to you.

ALTER asks you to confirm permission before it clones from a file and reminds you on every new-voice screen, but those are reminders, not enforcement. The software is provided "as is", without warranty of any kind, and the authors accept no responsibility for how it is used (see [LICENSE](LICENSE)).

## Credits and license

ALTER's own code is released under the [Apache License 2.0](LICENSE). It builds on these projects, which have their own licenses. Check them before you redistribute model weights or use ALTER commercially.

- [IndexTTS2](https://github.com/index-tts/index-tts) by bilibili: the voice model
- [mlx-indextts2](https://github.com/vanch007/mlx-indextts2): the MLX port used for Apple Silicon
- The helper models `setup.sh` downloads: BigVGAN (NVIDIA), MaskGCT semantic codec (Amphion), CAMPPlus (FunASR) and w2v-BERT 2.0 (Meta)
- [Anybody](https://github.com/Etcetera-Type-Co/Anybody) by Etcetera Type Co., SIL Open Font License 1.1 ([`VoiceWeb/public/fonts/OFL.txt`](VoiceWeb/public/fonts/OFL.txt))
- [FastAPI](https://fastapi.tiangolo.com), [MLX](https://github.com/ml-explore/mlx), SwiftUI and AVFoundation

<p align="center"><sub>ALTER · made by Ardit</sub></p>
