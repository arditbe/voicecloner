"""Signal and API regressions for noise cleanup; no model download or GPU required."""
import json
import struct
import sys
import tempfile
import threading
import unittest
from dataclasses import dataclass
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import numpy as np
import soundfile as sf
from fastapi.testclient import TestClient

from audio_cleanup import CLEANUP_VERSION, SR, clean_speech, limit_peaks, reduce_background_rumble
import cloner_server as server


def noisy_speech():
    t = np.arange(SR * 3) / SR
    voice = 0.15 * np.sin(2 * np.pi * 180 * t) + 0.05 * np.sin(2 * np.pi * 540 * t)
    voice[(t < 0.5) | (t > 2.5)] = 0
    noise = np.random.default_rng(9).normal(0, 0.002, len(t))
    return (voice + noise + 0.001 * np.sin(2 * np.pi * 150 * t)).astype(np.float32)


class CleanupTests(unittest.TestCase):
    def test_hum_is_reduced_under_words_without_dulling_voice(self):
        t = np.arange(SR * 3) / SR
        voice = 0.15 * np.sin(2 * np.pi * 220 * t) + 0.035 * np.sin(2 * np.pi * 440 * t)
        voice += 0.01 * np.sin(2 * np.pi * 5000 * t)
        voice[(t < 0.5) | (t > 2.5)] = 0
        hum = 0.004 * np.sin(2 * np.pi * 150 * t) + 0.002 * np.sin(2 * np.pi * 330 * t)
        x = (voice + hum).astype(np.float32)
        y = reduce_background_rumble(x)
        speech = (t >= 0.8) & (t < 2.2)

        def amplitude(audio, frequency):
            return abs(np.mean(audio[speech] * np.exp(-2j * np.pi * frequency * t[speech]))) * 2

        for frequency in (150, 330):
            self.assertLess(amplitude(y, frequency), amplitude(x, frequency) * 0.6)
        for frequency in (220, 440, 5000):
            self.assertLess(abs(amplitude(y, frequency) / amplitude(x, frequency) - 1), 0.005)
        self.assertEqual(len(y), len(x))
        self.assertTrue(np.isfinite(y).all())

    def test_hum_reduction_skips_audio_without_a_clear_noise_sample(self):
        t = np.arange(SR) / SR
        x = (0.0002 * np.sin(2 * np.pi * 100 * t)).astype(np.float32)
        np.testing.assert_array_equal(reduce_background_rumble(x), x)
        for count in (0, 10, 100, 2048):
            x = np.zeros(count, dtype=np.float32)
            np.testing.assert_array_equal(reduce_background_rumble(x), x)

    def test_output_hum_reduction_never_runs_on_voice_references(self):
        with patch.object(server, "reduce_background_rumble", side_effect=AssertionError("Reference changed")):
            audio, metrics = server.prepare_take(noisy_speech(), "natural")
        self.assertGreater(len(audio), SR * 2)
        self.assertEqual(metrics["cleanup_version"], CLEANUP_VERSION)

    def test_speech_texture_is_preserved_between_edge_fades(self):
        x = noisy_speech()
        y = clean_speech(x)
        # Includes breath/noise and quiet consonants: suppressing these may change
        # the speaker's texture even if overall RMS stays the same.
        np.testing.assert_array_equal(y[SR // 100:-SR // 100], x[SR // 100:-SR // 100])
        self.assertEqual(len(x), len(y))
        self.assertEqual(y.dtype, np.float32)

    def test_soft_continuous_speech_is_not_mistaken_for_noise(self):
        t = np.arange(SR) / SR
        for frequency in (100, 5000):
            x = (0.0002 * np.sin(2 * np.pi * frequency * t)).astype(np.float32)
            y = clean_speech(x)
            self.assertGreater(np.std(y[SR // 10:-SR // 10]), 0.9 * np.std(x))

    def test_chunk_edges_silence_and_short_buffers(self):
        for count in (0, 1, 2, 3, 10, 100, 1024, 3072):
            x = np.zeros(count, dtype=np.float32)
            np.testing.assert_array_equal(clean_speech(x), x)
        y = clean_speech(np.ones(SR, dtype=np.float32) * 0.1)
        self.assertEqual((y[0], y[-1]), (0, 0))
        with self.assertRaises(ValueError):
            clean_speech(np.array([0, np.nan], dtype=np.float32))

    def test_peak_control_avoids_clipping_and_waveshaping(self):
        t = np.arange(SR) / SR
        x = (1.8 * np.sin(2 * np.pi * 180 * t)).astype(np.float32)
        y = limit_peaks(x)
        self.assertLessEqual(float(np.max(np.abs(y))), 0.960001)
        # The middle stays sinusoidal, rather than acquiring saturation harmonics.
        middle = slice(SR // 10, -SR // 10)
        self.assertGreater(np.corrcoef(x[middle], y[middle])[0, 1], 0.99999)
        np.testing.assert_array_equal(limit_peaks(x * 0.1), x * 0.1)

    def test_refresh_keeps_originals_and_is_idempotent(self):
        class Native:
            calls = 0

            def save_speaker(self, wav, cache):
                self.calls += 1
                Path(cache).write_bytes(b"speaker cache")

        with tempfile.TemporaryDirectory() as tmp:
            store = server.Store(Path(tmp))
            voice = store.create("Test voice")
            folder = store.path(voice["id"])
            wav, cache = folder / "natural-original.wav", folder / "natural-original.npz"
            sf.write(wav, noisy_speech(), SR, subtype="PCM_16")
            cache.write_bytes(b"original cache")
            original_audio = wav.read_bytes()
            voice["takes"]["natural"] = {"wav": wav.name, "npz": cache.name,
                                          "level_target": server.TAKE_LEVEL_DB, "recorded": "original take"}
            (folder / "voice-before-cleanup-v1.json").write_text(json.dumps(voice))
            processed = json.loads(json.dumps(voice))
            processed["takes"]["natural"].update(wav="processed.wav", npz="processed.npz", cleanup_version=1)
            sf.write(folder / "processed.wav", noisy_speech() * 0.5, SR)
            (folder / "processed.npz").write_bytes(b"processed cache")
            store.save(processed)
            native = Native()
            server.refresh_saved_takes(native, store)
            refreshed = store.load(voice["id"])
            self.assertEqual(refreshed["takes"]["natural"]["cleanup_version"], CLEANUP_VERSION)
            self.assertEqual(refreshed["takes"]["natural"]["wav"], wav.name)
            self.assertEqual(refreshed["takes"]["natural"]["npz"], cache.name)
            self.assertEqual(wav.read_bytes(), original_audio)
            self.assertEqual(cache.read_bytes(), b"original cache")
            backup = folder / f"voice-before-cleanup-v{CLEANUP_VERSION}.json"
            self.assertEqual(json.loads(backup.read_text()), processed)
            server.refresh_saved_takes(native, store)
            self.assertEqual(native.calls, 0)
            self.assertEqual(store.load(voice["id"]), refreshed)

    def test_restore_does_not_replace_a_newer_recording(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = server.Store(Path(tmp))
            voice = store.create("Test voice")
            folder = store.path(voice["id"])
            old = {"wav": "old.wav", "npz": "old.npz", "recorded": "old",
                   "level_target": server.TAKE_LEVEL_DB}
            new = {"wav": "new.wav", "npz": "new.npz", "recorded": "new",
                   "level_target": server.TAKE_LEVEL_DB, "cleanup_version": 1}
            for stem in ("old", "new"):
                sf.write(folder / f"{stem}.wav", noisy_speech(), SR)
                (folder / f"{stem}.npz").write_bytes(b"cache")
            (folder / "voice-before-cleanup-v1.json").write_text(json.dumps({"takes": {"natural": old}}))
            voice["takes"]["natural"] = new
            store.save(voice)
            server.refresh_saved_takes(None, store)
            self.assertEqual(store.load(voice["id"])["takes"]["natural"]["wav"], "new.wav")

    def test_live_stream_and_saved_file_use_identical_clean_audio(self):
        @dataclass
        class Settings:
            diffusion_steps: int = 8

        class Synth:
            should_stop = None

            def stream(self, *args, **kwargs):
                self.settings = kwargs
                for _ in range(2):
                    yield noisy_speech(), {}

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            store = server.Store(root / "voices")
            voice = store.create("Test voice")
            voice["takes"]["natural"] = {"npz": "unused.npz", "wav": "original.wav"}
            store.save(voice)
            ready = threading.Event()
            ready.set()
            worker = SimpleNamespace(ready=ready, error=None, synth=Synth(),
                                     jobs=SimpleNamespace(put=lambda job: job()))
            with patch.dict(sys.modules, {"fast_mlx": SimpleNamespace(PRESETS={"quality": Settings()})}), \
                    patch.object(server, "OUTPUTS", root / "outputs"):
                response = TestClient(server.build_app(worker, store)).post(
                    "/speak", json={"voice_id": voice["id"], "text": "A clean test line.", "seed": 42,
                                    "reduce_noise": False})
            self.assertEqual(response.status_code, 200)
            raw, offset, audio, done = response.content, 0, [], None
            while offset < len(raw):
                length, = struct.unpack_from("<I", raw, offset)
                offset += 4
                meta = json.loads(raw[offset:offset + length])
                offset += length
                size, = struct.unpack_from("<I", raw, offset)
                offset += 4
                pcm = raw[offset:offset + size]
                offset += size
                self.assertNotEqual(meta["type"], "error", meta)
                if meta["type"] == "chunk":
                    audio.append(np.frombuffer(pcm, dtype="<f4"))
                elif meta["type"] == "done":
                    done = meta
            self.assertIsNotNone(done)
            saved, sr = sf.read(done["wav"], dtype="float32")
            self.assertEqual(sr, SR)
            self.assertEqual(worker.synth.settings["diffusion_steps"], 25)
            self.assertEqual(worker.synth.settings["prompt_seconds"], 0)
            self.assertEqual(worker.synth.settings["first_chunk_tokens"], 120)
            np.testing.assert_allclose(saved, np.concatenate(audio), atol=1 / 32768)
            for chunk in audio:
                np.testing.assert_array_equal(chunk[SR // 100:-SR // 100],
                                              noisy_speech()[SR // 100:-SR // 100])
            self.assertEqual(len(audio), 2)
            self.assertTrue(all(a[0] == 0 and a[-1] == 0 for a in audio))


if __name__ == "__main__":
    unittest.main()
