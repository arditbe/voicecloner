"""Voice Cloner engine: clone any voice recorded on the Mac mic, then speak, sing or rap with it.

    ./cloner.sh            → http://127.0.0.1:7863/health   (used by the VoiceCloner Swift app)

Binds to 127.0.0.1 only and blocks every other outbound connection. The model stays loaded;
all MLX work runs on one worker thread, one job at a time.

Voices live in data/cloned-voices/<id>/ : voice.json plus one prepared WAV and one speaker
cache (.npz) per recorded "take" (natural, happy, angry, sad, whisper, hype). The natural take
gives the timbre; an emotional take, when recorded, gives that emotion in the person's own way.

POST /speak streams framed audio (same framing as voice_server.py):

    frame := uint32 json_len · json (UTF-8) · uint32 pcm_len · pcm (float32 LE, mono, 22.05 kHz)

Frame types: {"type":"status", message} · {"type":"chunk", index, audio_seconds, since_start}
· {"type":"done", wav, seconds, status} · {"type":"error", message}.
"""
from __future__ import annotations

import argparse
import asyncio
import hashlib
import json
import queue
import random
import re
import shutil
import struct
import subprocess
import threading
import time
import uuid
from dataclasses import asdict
from datetime import datetime, timezone
from pathlib import Path

from environment import ROOT, block_outbound_connections, configure

configure()

import numpy as np
import scipy.signal as sps
import soundfile as sf
import uvicorn
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import FileResponse, StreamingResponse
from pydantic import BaseModel, Field

import perform
from audio_cleanup import (CLEANUP_VERSION, OUTPUT_PROCESSING_VERSION, clean_speech,
                           limit_peaks, reduce_background_rumble)

SR = 22050
VOICES = ROOT / "data/cloned-voices"
OUTPUTS = ROOT / "outputs/cloner"
TAKES = ["natural", "happy", "angry", "sad", "whisper", "hype"]
MAX_UPLOAD = 25 * 1024 * 1024
# Takes are leveled to this loudness. The model copies the reference's loudness, and louder
# references (-20 dBFS, the first version) made emotional lines overshoot and clip (crackle).
TAKE_LEVEL_DB = -28.0
TAKE_PEAK = 0.7
OUTPUT_GAIN = 2.0   # +6 dB after the vocoder
WARM_TEXT = "Your moonlight picnic starts soon, so bring a blanket."

# Emotion vector order: happy, angry, sad, afraid, disgusted, melancholic, surprised, calm.
STYLES = {
    "natural":   dict(label="Natural",   take="natural", vector=None),
    "happy":     dict(label="Happy",     take="happy",   vector=[.75, 0, 0, 0, 0, 0, 0, 0]),
    "angry":     dict(label="Angry",     take="angry",   vector=[0, .8, 0, 0, 0, 0, 0, 0]),
    "sad":       dict(label="Sad",       take="sad",     vector=[0, 0, .55, 0, 0, .3, 0, 0]),
    "excited":   dict(label="Excited",   take="hype",    vector=[.5, 0, 0, 0, 0, 0, .3, 0]),
    "scared":    dict(label="Scared",    take=None,      vector=[0, 0, 0, .7, 0, 0, .15, 0]),
    "calm":      dict(label="Calm",      take=None,      vector=[0, 0, 0, 0, 0, 0, 0, .8]),
    "surprised": dict(label="Surprised", take=None,      vector=[.15, 0, 0, 0, 0, 0, .65, 0]),
    "sinister":  dict(label="Sinister",  take=None,      vector=[0, .2, 0, 0, .2, 0, 0, .45]),
    "flirty":    dict(label="Flirty",    take=None,      vector=[.45, 0, 0, 0, 0, 0, 0, .35]),
    "sarcastic": dict(label="Sarcastic", take=None,      vector=[.2, 0, 0, 0, .4, 0, 0, .2]),
    "whisper":   dict(label="Whisper",   take="whisper", vector=[0, 0, 0, .15, 0, 0, 0, .55], effect="whisper"),
    "robot":     dict(label="Robot",     take="natural", vector=[0, 0, 0, 0, 0, 0, 0, .6], effect="robot"),
    "sing":      dict(label="Sing",      take="happy",   vector=[.35, 0, 0, 0, 0, 0, 0, .35], effect="sing"),
    "rap":       dict(label="Rap",       take="hype",    vector=[.3, .35, 0, 0, 0, 0, .1, 0], effect="rap"),
}
ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}$")


def frame(meta: dict, pcm: bytes = b"") -> bytes:
    head = json.dumps(meta).encode()
    return struct.pack("<I", len(head)) + head + struct.pack("<I", len(pcm)) + pcm


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


# --------------------------------------------------------------------------- voice store

class Store:
    def __init__(self, root: Path):
        self.root = root
        self.root.mkdir(parents=True, exist_ok=True)
        self.lock = threading.Lock()

    def path(self, voice_id: str) -> Path:
        if not ID_RE.match(voice_id or ""):
            raise HTTPException(404, "Unknown voice.")
        return self.root / voice_id

    def load(self, voice_id: str) -> dict:
        file = self.path(voice_id) / "voice.json"
        if not file.is_file():
            raise HTTPException(404, "Unknown voice.")
        return json.loads(file.read_text())

    def save(self, voice: dict):
        folder = self.path(voice["id"])
        folder.mkdir(parents=True, exist_ok=True)
        tmp = folder / "voice.json.tmp"
        tmp.write_text(json.dumps(voice, indent=2) + "\n")
        tmp.replace(folder / "voice.json")

    def all(self) -> list[dict]:
        voices = []
        for file in self.root.glob("*/voice.json"):
            try:
                voices.append(json.loads(file.read_text()))
            except (OSError, json.JSONDecodeError):
                continue
        return sorted(voices, key=lambda v: v.get("created", ""), reverse=True)

    def create(self, name: str) -> dict:
        slug = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")[:40] or "voice"
        voice = {"id": f"{slug}-{uuid.uuid4().hex[:6]}", "name": name.strip()[:60] or "My voice",
                 "created": now_iso(), "takes": {}, "pitch_hz": 0.0}
        with self.lock:
            self.save(voice)
        return voice

    def public(self, voice: dict) -> dict:
        return {"id": voice["id"], "name": voice["name"], "created": voice["created"],
                "pitch_hz": voice.get("pitch_hz", 0.0),
                "takes": {k: {f: t[f] for f in ("seconds", "level_db", "snr_db", "warnings", "recorded")}
                          for k, t in voice["takes"].items()},
                "ready": bool(voice["takes"])}


# --------------------------------------------------------------------------- take preparation

def decode(raw: bytes, folder: Path) -> np.ndarray:
    tmp = folder / f"upload-{uuid.uuid4().hex[:8]}.bin"
    tmp.write_bytes(raw)
    try:
        result = subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-i", str(tmp), "-vn", "-ac", "1",
                                 "-ar", str(SR), "-f", "f32le", "pipe:1"], capture_output=True, timeout=60)
    finally:
        tmp.unlink(missing_ok=True)
    if result.returncode != 0:
        raise HTTPException(422, "That recording could not be read.")
    return np.frombuffer(result.stdout, dtype="<f4").copy()


def prepare_take(x: np.ndarray, kind: str) -> tuple[np.ndarray, dict]:
    """Clean a mic take for cloning: trim silence, cut ≤15 s at a pause, level it, check quality."""
    if len(x) < SR // 2:
        raise HTTPException(422, "I didn't catch that. Try again and read the whole line.")
    clip_frac = float(np.mean(np.abs(x) > 0.985))
    sos = sps.butter(2, 70, btype="high", fs=SR, output="sos")
    x = sps.sosfilt(sos, x).astype(np.float32)
    hop = SR // 50  # 20 ms frames
    frames = x[: len(x) // hop * hop].reshape(-1, hop)
    db = 20 * np.log10(np.sqrt(np.mean(frames ** 2, axis=1)) + 1e-9)
    noise_db = max(-90.0, float(np.percentile(db, 10)))   # digital silence would give ~-180 dB
    loud_db = float(np.percentile(db, 97))
    speech = db > max(noise_db + 9, loud_db - 32, -62)
    if speech.sum() < 10:
        raise HTTPException(422, "I couldn't hear you. Check the mic and speak a little louder.")
    first, last = int(np.flatnonzero(speech)[0]), int(np.flatnonzero(speech)[-1])
    a, b = max(0, first - 8), min(len(speech), last + 9)          # keep 160 ms either side
    if (b - a) * hop > 15 * SR:                                     # model reads ≤15 s: cut at a pause
        window = speech[a + 450: a + 750]                           # between 9 s and 15 s
        quiet = [i for i in range(len(window) - 8) if not window[i:i + 8].any()]
        b = a + 450 + quiet[-1] + 4 if quiet else a + 740
    y = x[a * hop: b * hop].copy()
    sp = speech[a:b]
    speech_seconds = float(sp.sum() * hop / SR)
    level = float(20 * np.log10(np.sqrt(np.mean(frames[a:b][sp] ** 2)) + 1e-9))
    snr = level - noise_db
    if speech_seconds < 2.0:
        raise HTTPException(422, "That was too short. Read the whole line out loud.")
    y = clean_speech(y)
    gain = float(np.clip(10 ** ((TAKE_LEVEL_DB - level) / 20), 0.05, 12))
    peak = float(np.max(np.abs(y))) * gain
    if peak > TAKE_PEAK:
        gain *= TAKE_PEAK / peak
    y *= gain
    fi, fo = int(0.015 * SR), int(0.025 * SR)
    y[:fi] *= np.linspace(0, 1, fi)
    y[-fo:] *= np.linspace(1, 0, fo)
    warnings = []
    if clip_frac > 0.002:
        warnings.append("Some of it distorted. Move back a little or speak a bit softer.")
    if snr < 18:
        warnings.append("There's background noise. A quieter room will clone better.")
    if level < -40 and kind != "whisper":
        warnings.append("You're quiet. Move closer to the mic.")
    if speech_seconds < 4:
        warnings.append("A longer take (5–12 s) clones better.")
    metrics = {"seconds": round(len(y) / SR, 2), "speech_seconds": round(speech_seconds, 2),
               "level_db": round(level, 1), "snr_db": round(snr, 1), "clipped": round(clip_frac, 4),
               "warnings": warnings, "recorded": now_iso(), "level_target": TAKE_LEVEL_DB,
               "cleanup_version": CLEANUP_VERSION}
    return y.astype(np.float32), metrics


# --------------------------------------------------------------------------- engine

def install_unclipped_vocoder():
    """BigVGAN v2 (MLX) hard-clips its output to ±1, which crackles on loud lines.
    Same network, minus that final clamp; peaks are gain-limited afterwards instead.
    Must run before the vocoder's first (compiled) call."""
    import mlx.core as mx
    from mlx_indextts.models import bigvgan_v2 as bv
    if getattr(bv.BigVGANV2, "_unclipped", False):
        return

    def call(self, x):
        x = self.conv_pre(x.transpose(0, 2, 1)).transpose(0, 2, 1)
        for i in range(self.num_upsamples):
            x = self.ups[i](x.transpose(0, 2, 1)).transpose(0, 2, 1)
            xs = None
            for j in range(self.num_kernels):
                r = self.resblocks[i * self.num_kernels + j](x)
                xs = r if xs is None else xs + r
            x = xs / self.num_kernels
        x = self.activation_post(x)
        x = self.conv_post(x.transpose(0, 2, 1)).transpose(0, 2, 1)
        return mx.tanh(x) if self.use_tanh else x

    bv.BigVGANV2.__call__ = call
    bv.BigVGANV2._unclipped = True


def make_synth(native):
    from fast_mlx import StreamingSynth

    class ClonerSynth(StreamingSynth):
        def _vocode(self, mel, bucket):
            # References sit at -28 dBFS for headroom; bring speech back up to a normal
            # listening level with constant gain rather than saturation or compression.
            return limit_peaks(super()._vocode(mel, bucket) * OUTPUT_GAIN)

    return ClonerSynth(native)


def refresh_saved_takes(native, store: "Store"):
    """Restore references from before spectral cleanup; retain every version for rollback."""
    for file in sorted(store.root.glob("*/voice.json")):
        voice = json.loads(file.read_text())
        backup = file.with_name("voice-before-cleanup-v1.json")
        originals = json.loads(backup.read_text()).get("takes", {}) if backup.is_file() else {}
        changed = []
        for kind, take in list(voice["takes"].items()):
            if (take.get("level_target") == TAKE_LEVEL_DB
                    and take.get("cleanup_version") == CLEANUP_VERSION):
                continue
            source = take
            original = originals.get(kind)
            # A later re-recording must never be replaced by a stale backup.
            if (take.get("cleanup_version") == 1 and original
                    and original.get("recorded") == take.get("recorded")
                    and (file.parent / original["wav"]).is_file()):
                source = original
            old_wav = file.parent / source["wav"]
            if not old_wav.is_file():
                continue
            source_cache = file.parent / source["npz"]
            if source.get("level_target") == TAKE_LEVEL_DB and source_cache.is_file():
                voice["takes"][kind] = {**source, "cleanup_version": CLEANUP_VERSION}
                changed.append(kind)
                continue
            x, sr = sf.read(old_wav, dtype="float32")
            if sr != SR:
                raise ValueError(f"Unexpected reference sample rate: {old_wav.name} ({sr})")
            rms = perform.active_rms(x)
            if rms <= 0:
                continue
            gain = min(10 ** (TAKE_LEVEL_DB / 20) / rms, TAKE_PEAK / max(float(np.abs(x).max()), 1e-6))
            stem = f"{kind}-{uuid.uuid4().hex[:8]}"
            wav, npz = file.parent / f"{stem}.wav", file.parent / f"{stem}.npz"
            sf.write(wav, (x * gain).astype(np.float32), sr, subtype="PCM_16")
            try:
                native.save_speaker(str(wav), str(npz))
            except Exception:
                wav.unlink(missing_ok=True)
                npz.unlink(missing_ok=True)
                raise
            changed.append(kind)
            voice["takes"][kind] = {**source, "wav": wav.name, "npz": npz.name, "level_target": TAKE_LEVEL_DB,
                                    "cleanup_version": CLEANUP_VERSION,
                                    "sha256": hashlib.sha256(wav.read_bytes()).hexdigest()}
        if changed:
            with store.lock:
                current = json.loads(file.read_text())
                backup = file.with_name(f"voice-before-cleanup-v{CLEANUP_VERSION}.json")
                if not backup.exists():
                    backup.write_text(json.dumps(current, indent=2) + "\n")
                current["takes"] = voice["takes"]
                store.save(current)
            print(f"Preserved original vocal texture for {len(changed)} take(s) of {voice['name']}.", flush=True)


def synthesis_settings(profile: str) -> dict:
    from fast_mlx import PRESETS
    settings = asdict(PRESETS[profile])
    if profile == "quality":
        # Match the native model's 25-step setting and retain full phrases and
        # reference context, rather than short streaming fragments.
        settings.update(diffusion_steps=25, prompt_seconds=0.0, first_chunk_tokens=120,
                        chunk_tokens=120, chunk_growth=1.0, vocoder_bucket_frames=0)
    return settings

class Worker:
    """Owns the MLX model; runs every job on one thread."""

    def __init__(self, warm: bool, store: "Store"):
        self.store = store
        self.jobs: queue.Queue = queue.Queue()
        self.ready = threading.Event()
        self.stage = "Starting"
        self.error: str | None = None
        self.native = None
        self.synth = None
        threading.Thread(target=self._run, args=(warm,), daemon=True, name="mlx-worker").start()

    def _run(self, warm: bool):
        try:
            started = time.perf_counter()
            self.stage = "Loading the voice model"
            from local_hf import configure_local_hub
            configure_local_hub()
            import mlx.core as mx
            mx.set_default_device(mx.gpu)
            from fast_mlx import install_fast_vocoder_kernels
            install_fast_vocoder_kernels()
            install_unclipped_vocoder()
            from mlx_indextts import IndexTTSv2
            self.native = IndexTTSv2(str(ROOT / "models-mlx-8bit"), device="mps")
            self.synth = make_synth(self.native)
            print(f"Model loaded in {time.perf_counter() - started:.1f}s.", flush=True)
            if warm:
                self.stage = "Warming up speech"
                ref = next((p for p in [ROOT / "data/speaker-cache-mlx/cheerful-1.npz",
                                        ROOT / "data/references/cheerful-1.wav"] if p.is_file()), None)
                if ref is None:
                    voices = sorted(VOICES.glob("*/natural-*.npz"))
                    ref = voices[0] if voices else None
                if ref is not None:
                    for name in ("quality", "realtime"):
                        for _ in self.synth.stream(WARM_TEXT, str(ref), seed=1, **synthesis_settings(name)):
                            pass
                self.stage = "Warming up voice capture"
                self.native._ensure_pytorch_modules()   # first take would otherwise wait for these
                tone = (0.1 * np.sin(2 * np.pi * 180 * np.arange(SR) / SR)).astype(np.float32)
                perform.f0_track(tone)                    # compiles pYIN once
                perform.whisper(np.tile(tone, 2))         # compiles LPC once
            self.stage = "Tuning up your voices"
            refresh_saved_takes(self.native, self.store)
            print(f"Ready after {time.perf_counter() - started:.1f}s.", flush=True)
            self.stage = "Ready"
        except Exception as exc:
            self.error = f"{type(exc).__name__}: {exc}"
            self.stage = "Failed"
            print("Voice engine failed to start:", self.error, flush=True)
        self.ready.set()
        while True:
            self.jobs.get()()

    def run(self, fn):
        """Run fn on the worker thread and await its result."""
        loop = asyncio.get_running_loop()
        future: asyncio.Future = loop.create_future()

        def job():
            try:
                result = fn()
                loop.call_soon_threadsafe(future.set_result, result)
            except BaseException as exc:  # noqa: BLE001 — handed back to the request
                loop.call_soon_threadsafe(future.set_exception, exc)

        self.jobs.put(job)
        return future


class SpeakRequest(BaseModel):
    voice_id: str
    text: str = Field(min_length=1, max_length=2000)
    style: str = "natural"
    intensity: float = Field(default=0.8, ge=0, le=1)
    profile: str = "quality"
    seed: int | None = Field(default=None, ge=0, le=2 ** 31 - 1)
    melody: str = "pop"
    bpm: int | None = Field(default=None, ge=50, le=180)
    harmony: bool = True
    backing: bool = True
    reduce_noise: bool = True


class NewVoice(BaseModel):
    name: str = Field(min_length=1, max_length=60)


def build_app(worker: Worker, store: Store) -> FastAPI:
    app = FastAPI(title="Voice Cloner engine", docs_url=None, redoc_url=None, openapi_url=None)

    def require_ready():
        if not worker.ready.is_set():
            raise HTTPException(503, f"{worker.stage}…")
        if worker.error:
            raise HTTPException(503, worker.error)

    @app.get("/health")
    async def health():
        from fast_mlx import PRESETS
        return {"ready": worker.ready.is_set() and worker.error is None, "loading": not worker.ready.is_set(),
                "stage": worker.stage, "error": worker.error, "sample_rate": SR,
                "styles": [{"id": k, "label": v["label"], "effect": v.get("effect")} for k, v in STYLES.items()],
                "takes": TAKES, "profiles": list(PRESETS),
                "melodies": [{"id": k, "label": v["label"], "bpm": v["bpm"]} for k, v in perform.MELODIES.items()]}

    @app.get("/voices")
    async def list_voices():
        return {"voices": [store.public(v) for v in store.all()]}

    @app.post("/voices")
    async def create_voice(body: NewVoice):
        return store.public(store.create(body.name))

    @app.patch("/voices/{voice_id}")
    async def rename_voice(voice_id: str, body: NewVoice):
        with store.lock:
            voice = store.load(voice_id)
            voice["name"] = body.name.strip()[:60]
            store.save(voice)
        return store.public(voice)

    @app.delete("/voices/{voice_id}")
    async def delete_voice(voice_id: str):
        folder = store.path(voice_id)
        if not (folder / "voice.json").is_file():
            raise HTTPException(404, "Unknown voice.")
        shutil.rmtree(folder)
        return {"deleted": voice_id}

    @app.get("/voices/{voice_id}/takes/{kind}")
    async def take_audio(voice_id: str, kind: str):
        voice = store.load(voice_id)
        take = voice["takes"].get(kind)
        if not take:
            raise HTTPException(404, "No such take.")
        return FileResponse(store.path(voice_id) / take["wav"], media_type="audio/wav")

    @app.post("/voices/{voice_id}/takes/{kind}")
    async def add_take(voice_id: str, kind: str, request: Request):
        require_ready()
        if kind not in TAKES:
            raise HTTPException(422, "Unknown take.")
        store.load(voice_id)
        raw = await request.body()
        if not raw or len(raw) > MAX_UPLOAD:
            raise HTTPException(413, "Recording is empty or too large.")
        folder = store.path(voice_id)
        audio = await asyncio.to_thread(decode, raw, folder)
        audio, metrics = await asyncio.to_thread(prepare_take, audio, kind)
        stem = f"{kind}-{uuid.uuid4().hex[:8]}"
        wav = folder / f"{stem}.wav"
        sf.write(wav, audio, SR, subtype="PCM_16")
        npz = folder / f"{stem}.npz"
        try:
            await worker.run(lambda: worker.native.save_speaker(str(wav), str(npz)))
        except Exception as exc:
            wav.unlink(missing_ok=True)
            raise HTTPException(500, f"Could not learn this take: {type(exc).__name__}: {exc}") from exc
        pitch = await asyncio.to_thread(perform.median_f0, audio) if kind == "natural" else None
        with store.lock:
            voice = store.load(voice_id)
            old = voice["takes"].get(kind)
            voice["takes"][kind] = {"wav": wav.name, "npz": npz.name,
                                    "sha256": hashlib.sha256(wav.read_bytes()).hexdigest(), **metrics}
            if pitch:
                voice["pitch_hz"] = round(pitch, 1)
            store.save(voice)
        if old:
            for name in (old.get("wav"), old.get("npz")):
                if name:
                    (folder / name).unlink(missing_ok=True)
        return {"voice": store.public(voice), "take": kind, **metrics}

    @app.post("/speak")
    async def speak(req: SpeakRequest):
        require_ready()
        if req.style not in STYLES:
            raise HTTPException(422, "Unknown style.")
        from fast_mlx import PRESETS
        if req.profile not in PRESETS:
            raise HTTPException(422, "Unknown speed profile.")
        voice = store.load(req.voice_id)
        if not voice["takes"]:
            raise HTTPException(422, "This voice has no recordings yet.")
        folder = store.path(req.voice_id)
        style = STYLES[req.style]
        speaker_take = voice["takes"].get("natural") or next(iter(voice["takes"].values()))
        speaker = str(folder / speaker_take["npz"])
        emotion_take = voice["takes"].get(style["take"]) if style["take"] else None
        emotion = str(folder / emotion_take["npz"]) if emotion_take else None
        if emotion == speaker:
            emotion = None
        vector = style["vector"]
        if vector is not None and emotion:
            vector = [v * 0.5 for v in vector]  # their own take carries most of the emotion
        intensity = float(req.intensity)
        seed = req.seed if req.seed is not None else random.randrange(2 ** 31)
        effect = style.get("effect")
        settings = synthesis_settings(req.profile)

        loop = asyncio.get_running_loop()
        frames: asyncio.Queue = asyncio.Queue()
        cancelled = threading.Event()

        def put(item):
            loop.call_soon_threadsafe(frames.put_nowait, item)

        def status(message):
            put(frame({"type": "status", "message": message}))

        def say(text, overrides=None):
            for audio, info in worker.synth.stream(text, speaker, emotion=emotion, emo_alpha=intensity,
                                                   emo_vector=vector, seed=seed,
                                                   **{**settings, **(overrides or {})}):
                if req.reduce_noise and effect != "whisper":
                    audio = reduce_background_rumble(audio)
                yield clean_speech(audio), info

        def job():
            worker.synth.should_stop = cancelled.is_set
            started = time.perf_counter()
            parts: list[np.ndarray] = []
            try:
                if effect in ("sing", "rap"):
                    lines = perform.split_lines(req.text, 10 if effect == "sing" else 14)
                    if not lines:
                        raise ValueError("Write at least one line.")
                    whole = {"first_chunk_tokens": 160, "chunk_tokens": 160, "chunk_growth": 1.0, "gap_ms": 0}
                    spoken = []
                    for n, line in enumerate(lines):
                        status(f"Voicing line {n + 1} of {len(lines)}")
                        audio = [a for a, _ in say(line, whole)]
                        if cancelled.is_set():
                            return
                        if audio:
                            spoken.append(np.concatenate(audio))
                    if not spoken:
                        raise RuntimeError("No audio generated.")
                    if effect == "sing":
                        hz = float(voice.get("pitch_hz") or perform.median_f0(spoken[0]))
                        mixed = perform.sing(spoken, req.melody, req.bpm, hz, req.harmony, req.backing, status)
                    else:
                        mixed = perform.rap(spoken, req.bpm, req.backing, status)
                    status("Mixing")
                    mixed = limit_peaks(mixed)
                    for i in range(0, len(mixed), SR):
                        if cancelled.is_set():
                            return
                        piece = mixed[i:i + SR]
                        parts.append(piece)
                        put(frame({"type": "chunk", "index": len(parts) - 1, "audio_seconds": len(piece) / SR,
                                   "since_start": time.perf_counter() - started}, piece.astype("<f4").tobytes()))
                else:
                    status("Speaking")
                    for index, (audio, info) in enumerate(say(req.text)):
                        if cancelled.is_set():
                            return
                        if effect == "whisper":
                            audio = perform.whisper(audio, seed + index)
                        elif effect == "robot":
                            audio = perform.robot(audio, 0.0, seed + index)
                        audio = limit_peaks(audio)
                        parts.append(audio)
                        put(frame({"type": "chunk", "index": index, "audio_seconds": len(audio) / SR,
                                   "since_start": time.perf_counter() - started}, audio.astype("<f4").tobytes()))
                if not parts:
                    raise RuntimeError("No audio generated.")
                total = np.concatenate(parts)
                OUTPUTS.mkdir(parents=True, exist_ok=True)
                stem = datetime.now().strftime("%Y%m%d-%H%M%S") + f"-{req.voice_id}-{req.style}"
                wav = OUTPUTS / f"{stem}.wav"
                sf.write(wav, total, SR, subtype="PCM_16")
                elapsed = time.perf_counter() - started
                record = {"text": req.text, "voice_id": req.voice_id, "voice_name": voice["name"], "style": req.style,
                          "intensity": intensity, "profile": req.profile, "seed": seed, "melody": req.melody,
                          "bpm": req.bpm, "harmony": req.harmony, "backing": req.backing,
                          "cleanup_version": CLEANUP_VERSION,
                          "output_processing_version": OUTPUT_PROCESSING_VERSION,
                          "reduce_noise": req.reduce_noise,
                          "diffusion_steps": settings["diffusion_steps"], "voice_reference": speaker_take["wav"],
                          "seconds": len(total) / SR, "generation_seconds": elapsed, "created": now_iso()}
                wav.with_suffix(".json").write_text(json.dumps(record, indent=2) + "\n")
                put(frame({"type": "done", "wav": str(wav), "seconds": len(total) / SR, "seed": seed,
                           "status": f"{len(total) / SR:.1f}s audio in {elapsed:.1f}s"}))
            except Exception as exc:
                if not cancelled.is_set() and type(exc).__name__ != "Cancelled":
                    put(frame({"type": "error", "message": f"{type(exc).__name__}: {exc}"}))
            finally:
                worker.synth.should_stop = None
                put(None)

        worker.jobs.put(job)

        async def body():
            try:
                while (item := await frames.get()) is not None:
                    yield item
            finally:
                cancelled.set()

        return StreamingResponse(body(), media_type="application/octet-stream", headers={"Cache-Control": "no-store"})

    return app


def main():
    parser = argparse.ArgumentParser(description="Voice Cloner engine (127.0.0.1 only)")
    parser.add_argument("--port", type=int, default=7863)
    parser.add_argument("--warmup", action=argparse.BooleanOptionalAction, default=True)
    args = parser.parse_args()
    block_outbound_connections()
    store = Store(VOICES)
    worker = Worker(args.warmup, store)
    print(f"Voice Cloner engine: http://127.0.0.1:{args.port}/health", flush=True)
    uvicorn.run(build_app(worker, store), host="127.0.0.1", port=args.port, log_level="warning")


if __name__ == "__main__":
    main()
