"""Performance effects on top of cloned speech: sing, rap, whisper, robot.

IndexTTS2 only speaks, so singing and rapping are built afterwards from speech in the
cloned voice:

* every line is analysed into syllables (voiced runs split at loudness dips, pYIN pitch);
* TD-PSOLA re-times each syllable and, for singing, moves its pitch onto a melody note
  (with glide and vibrato). PSOLA keeps the formants, so it still sounds like the voice;
* singing gets a pad/bass/arp backing in a key picked from the voice's own pitch, plus
  reverb; rapping is quantised onto a 16th-note grid over a synthesised boom-bap beat.

Whisper replaces the vocal-fold buzz with noise through the voice's own LPC envelope.
Robot flattens the pitch to one note and adds a metallic comb.
Everything is mono float32 at 22,050 Hz, like the engine.
"""
from __future__ import annotations

import math
import re
from dataclasses import dataclass

import numpy as np
import scipy.signal as sps

SR = 22050
HOP = 256                      # analysis frame hop (same as the engine's mel hop)
UNV = 110                      # grain spacing in unvoiced parts (5 ms)
MAJOR = [0, 2, 4, 5, 7, 9, 11]
MINOR = [0, 2, 3, 5, 7, 8, 10]


# --------------------------------------------------------------------------- analysis

def f0_track(x: np.ndarray) -> np.ndarray:
    """Per-frame f0 in Hz (0 = unvoiced), frame i centred at sample i * HOP."""
    import librosa
    if len(x) < 2048:
        x = np.pad(x, (0, 2048 - len(x)))
    f0, voiced, _ = librosa.pyin(x, fmin=60, fmax=750, sr=SR, frame_length=1024, hop_length=HOP)
    f0 = np.where(voiced & np.isfinite(f0), f0, 0.0)
    v = f0 > 0
    # fill 1–2 frame holes, drop 1–2 frame blips
    for i in range(1, len(v) - 2):
        if not v[i] and v[i - 1] and (v[i + 1] or v[i + 2]):
            nxt = f0[i + 1] if v[i + 1] else f0[i + 2]
            f0[i] = 0.5 * (f0[i - 1] + nxt)
    v = f0 > 0
    runs = _runs(v)
    for a, b in runs:
        if b - a < 3:
            f0[a:b] = 0
    return f0


def _runs(mask: np.ndarray) -> list[tuple[int, int]]:
    """Contiguous True runs as [start, end)."""
    if not len(mask):
        return []
    d = np.diff(np.concatenate([[0], mask.astype(np.int8), [0]]))
    return list(zip(np.flatnonzero(d == 1), np.flatnonzero(d == -1)))


def frame_rms(x: np.ndarray) -> np.ndarray:
    import librosa
    return librosa.feature.rms(y=x, frame_length=1024, hop_length=HOP, center=True)[0]


def median_f0(x: np.ndarray) -> float:
    f0 = f0_track(x)
    voiced = f0[f0 > 0]
    return float(np.median(voiced)) if len(voiced) else 0.0


def trim_silence(x: np.ndarray, pad: float = 0.04) -> np.ndarray:
    if not len(x):
        return x
    rms = frame_rms(x)
    thresh = max(1e-3, float(np.max(rms)) * 0.03)
    loud = np.flatnonzero(rms > thresh)
    if not len(loud):
        return x
    a = max(0, int(loud[0] * HOP - pad * SR))
    b = min(len(x), int((loud[-1] + 1) * HOP + pad * SR))
    return x[a:b]


@dataclass
class Unit:
    """One syllable: voiced nucleus [va, vb) in samples, with its consonant lead-in."""
    lead: int    # first sample of the consonant before the nucleus
    va: int
    vb: int
    tail: int    # last sample to keep after the nucleus (only differs for the last unit)


def syllables(x: np.ndarray, f0: np.ndarray) -> list[Unit]:
    """Voiced runs, split at loudness valleys into syllable nuclei."""
    rms = frame_rms(x)
    n = min(len(rms), len(f0))
    rms, f0 = rms[:n], f0[:n]
    smooth = np.convolve(rms, np.ones(3) / 3, mode="same")
    segs: list[tuple[int, int]] = []
    for a, b in _runs(f0 > 0):
        cuts = [a]
        for i in range(a + 6, b - 6):
            if smooth[i] <= smooth[i - 1] and smooth[i] < smooth[i + 1]:
                left, right = smooth[cuts[-1]:i].max(), smooth[i:b].max()
                if smooth[i] < 0.72 * min(left, right) and i - cuts[-1] >= 6:
                    cuts.append(i)
        cuts.append(b)
        segs += [(cuts[k], cuts[k + 1]) for k in range(len(cuts) - 1)]
    units: list[Unit] = []
    max_lead = int(0.22 * SR)
    prev_end = 0
    for a, b in segs:
        va, vb = a * HOP, min(len(x), b * HOP)
        lead = max(prev_end, va - max_lead)
        units.append(Unit(lead, va, vb, vb))
        prev_end = vb
    if units:
        units[-1].tail = min(len(x), units[-1].vb + int(0.2 * SR))
    return units


# --------------------------------------------------------------------------- PSOLA

def _lowpass(x, hz):
    sos = sps.butter(4, hz, btype="low", fs=SR, output="sos")
    return sps.sosfiltfilt(sos, x)


def pitch_marks(x: np.ndarray, f0: np.ndarray):
    """Pitch-synchronous analysis marks (voiced) and fixed 5 ms marks (unvoiced)."""
    guide = _lowpass(x, 900) if len(x) > 64 else x
    n = len(x)
    marks, periods, voiced = [], [], []
    t = 0.0
    last_voiced = False
    while t < n:
        fi = min(int(round(t / HOP)), len(f0) - 1)
        hz = f0[fi] if fi >= 0 else 0
        if hz > 0:
            period = SR / hz
            span = period * (0.5 if not last_voiced else 0.25)
            lo, hi = int(max(0, t - span)), int(min(n, t + span + 1))
            c = lo + int(np.argmax(guide[lo:hi])) if hi > lo + 1 else int(t)
            if marks and c <= marks[-1] + period * 0.5:
                c = int(marks[-1] + period)
            if c >= n:
                break
            marks.append(c); periods.append(period); voiced.append(True)
            t = c + period
            last_voiced = True
        else:
            marks.append(int(t)); periods.append(float(UNV)); voiced.append(False)
            t += UNV
            last_voiced = False
    return np.array(marks, dtype=np.int64), np.array(periods), np.array(voiced, dtype=bool)


_HANN: dict[int, np.ndarray] = {}


def _hann(half: int) -> np.ndarray:
    w = _HANN.get(half)
    if w is None:
        w = _HANN[half] = np.hanning(2 * half + 1).astype(np.float32)
    return w


def psola(x, marks, periods, voiced, out_len, knots_out, knots_in, target=None, seed=0) -> np.ndarray:
    """Overlap-add re-synthesis.

    knots_out/knots_in: piecewise-linear map from output sample time to input sample time.
    target(t_out) -> Hz (0 keeps the original pitch). Unvoiced grains come from the mapped
    position with a little jitter so stretched noise does not buzz.
    """
    rng = np.random.default_rng(seed)
    y = np.zeros(out_len + 4096, dtype=np.float32)
    n = len(x)
    ts = 0.0
    while ts < out_len:
        ti = float(np.interp(ts, knots_out, knots_in))
        k = int(np.searchsorted(marks, ti))
        if k >= len(marks) or (k > 0 and ti - marks[k - 1] < marks[k] - ti):
            k -= 1
        k = max(0, min(k, len(marks) - 1))
        if voiced[k]:
            m, period = int(marks[k]), float(periods[k])
            hz = target(ts) if target is not None else 0.0
            step = SR / hz if hz > 0 else period
            half = int(period)
            gain = math.sqrt(step / period)
        else:
            m = int(ti + rng.integers(-UNV // 2, UNV // 2 + 1))
            step, half, gain = float(UNV), UNV, 1.0
        a, b = m - half, m + half + 1
        grain = np.zeros(2 * half + 1, dtype=np.float32)
        sa, sb = max(0, a), min(n, b)
        if sb > sa:
            grain[sa - a: sb - a] = x[sa:sb]
        grain *= _hann(half) * gain
        o = int(ts) - half
        oa, ob = max(0, o), o + len(grain)
        if ob > 0:
            y[oa:ob] += grain[oa - o:]
        ts += max(step, 16.0)
    return y[:out_len]


# --------------------------------------------------------------------------- music

def midi_hz(m: float) -> float:
    return 440.0 * 2 ** ((m - 69) / 12)


def hz_midi(hz: float) -> float:
    return 69 + 12 * math.log2(hz / 440.0)


def degree_semitone(deg: int, scale) -> int:
    octave, idx = divmod(deg, 7)
    return 12 * octave + scale[idx]


MELODIES = {
    # chords: scale degrees of each bar's chord root; rhythm: note lengths (beats) per bar;
    # contour: melody scale degrees (0 = tonic), strong beats snap to the bar's chord tones.
    "pop": dict(label="Pop", scale=MAJOR, bpm=100, beats=4, chords=[0, 4, 5, 3],
                rhythm=[1, .5, .5, 1, .5, .5],
                contour=[2, 2, 3, 4, 4, 3, 4, 4, 5, 4, 2, 1, 2, 2, 3, 2, 1, 0, 1, 1, 2, 1, 0, -1]),
    "ballad": dict(label="Ballad", scale=MAJOR, bpm=72, beats=4, chords=[0, 5, 3, 4],
                   rhythm=[1.5, .5, 1, 1],
                   contour=[4, 3, 2, 0, 2, 3, 4, 5, 4, 2, 3, 1, 2, 1, 0, -1]),
    "lullaby": dict(label="Lullaby", scale=MAJOR, bpm=84, beats=3, chords=[0, 3, 4, 0],
                    rhythm=[1, 1, 1],
                    contour=[4, 2, 4, 3, 1, 3, 1, 2, 4, 2, 1, 0]),
    "soul": dict(label="Soul", scale=MINOR, bpm=80, beats=4, chords=[0, 5, 2, 6],
                 rhythm=[.5, .5, 1, .5, .5, 1],
                 contour=[0, 2, 4, 4, 3, 2, 2, 4, 5, 4, 2, 0, 0, 2, 4, 6, 4, 4, 4, 3, 1, 1, 0, -1]),
    "anthem": dict(label="Anthem", scale=MAJOR, bpm=116, beats=4, chords=[0, 3, 5, 4],
                   rhythm=[1, 1, 1, 1],
                   contour=[4, 4, 5, 4, 3, 3, 4, 3, 2, 2, 3, 4, 7, 6, 5, 4]),
}


def _chord_tones(root_deg: int) -> list[int]:
    tones = []
    for octave in (-14, -7, 0, 7, 14):
        tones += [root_deg + octave, root_deg + 2 + octave, root_deg + 4 + octave]
    return sorted(tones)


def melody_slots(preset: dict, bars: int) -> list[tuple[float, float, int, int]]:
    """(start_beat, length_beats, scale_degree, bar_index) for every note slot of `bars` bars."""
    slots = []
    j = 0
    for bar in range(bars):
        chord = preset["chords"][bar % len(preset["chords"])]
        beat = 0.0
        for length in preset["rhythm"]:
            deg = preset["contour"][j % len(preset["contour"])]
            if abs(beat - round(beat)) < 1e-6 and round(beat) % 2 == 0:  # strong beat: chord tone
                deg = min(_chord_tones(chord), key=lambda t: (abs(t - deg), t))
            slots.append((bar * preset["beats"] + beat, length, deg, bar))
            beat += length
            j += 1
    return slots


# --------------------------------------------------------------------------- synths

def _env(n, attack, release):
    e = np.ones(n, dtype=np.float32)
    a = min(n, max(1, int(attack * SR)))
    e[:a] = np.linspace(0, 1, a, dtype=np.float32)
    r = min(n, max(1, int(release * SR)))
    e[n - r:] *= np.linspace(1, 0, r, dtype=np.float32)
    return e


def _tone(hz, seconds, harmonics=(1, .5, .25, .12), detune=0.0):
    t = np.arange(int(seconds * SR)) / SR
    out = np.zeros_like(t)
    for h, amp in enumerate(harmonics, 1):
        if hz * h >= SR / 2:
            break
        out += amp * np.sin(2 * np.pi * hz * h * (1 + detune) * t)
        if detune:
            out += amp * np.sin(2 * np.pi * hz * h * (1 - detune) * t + 1.3)
    return out.astype(np.float32)


def backing_track(preset: dict, root_midi: int, bars: int, bpm: float) -> np.ndarray:
    """Soft pad + bass + plucked arpeggio following the preset's chords."""
    spb = 60.0 / bpm
    bar_s = preset["beats"] * spb
    total = int((bars * bar_s + 2.5) * SR)
    mix = np.zeros(total, dtype=np.float32)
    scale = preset["scale"]
    for bar in range(bars):
        root = preset["chords"][bar % len(preset["chords"])]
        start = int(bar * bar_s * SR)
        tones = [root_midi - 12 + degree_semitone(root + k, scale) for k in (0, 2, 4)]
        # pad: chord, slow attack, overlaps into the next bar
        pad_len = bar_s + 0.6
        for m in tones:
            p = _tone(midi_hz(m), pad_len, (1, .35, .12), detune=0.0025)
            p *= _env(len(p), 0.35, 0.6) * 0.05
            mix[start:start + len(p)] += p[:total - start]
        # bass: root, one note per half bar
        for half in range(2):
            bs = start + int(half * bar_s / 2 * SR)
            b = _tone(midi_hz(tones[0] - 12), bar_s / 2, (1, .3, .1))
            b *= _env(len(b), 0.01, 0.2) * np.exp(-np.linspace(0, 2.5, len(b))).astype(np.float32) * 0.16
            mix[bs:bs + len(b)] += b[:total - bs]
        # arp: eighth notes over chord tones an octave up
        steps = int(preset["beats"] * 2)
        for s in range(steps):
            m = tones[[0, 1, 2, 1][s % 4]] + 12
            ps = start + int(s * spb / 2 * SR)
            a = _tone(midi_hz(m), 0.5, (1, .4, .2, .1))
            a *= np.exp(-np.linspace(0, 7, len(a))).astype(np.float32) * 0.045
            mix[ps:ps + len(a)] += a[:total - ps]
    return _lowpass_f(mix, 5000)


def _lowpass_f(x, hz):
    sos = sps.butter(2, hz, btype="low", fs=SR, output="sos")
    return sps.sosfilt(sos, x).astype(np.float32)


def _highpass(x, hz, order=2):
    sos = sps.butter(order, hz, btype="high", fs=SR, output="sos")
    return sps.sosfilt(sos, x).astype(np.float32)


def _bandpass(x, lo, hi):
    sos = sps.butter(2, [lo, hi], btype="band", fs=SR, output="sos")
    return sps.sosfilt(sos, x).astype(np.float32)


def _drums(seed=0):
    rng = np.random.default_rng(seed)
    t = np.arange(int(0.45 * SR)) / SR
    sweep = 45 + 85 * np.exp(-t * 28)
    kick = np.sin(2 * np.pi * np.cumsum(sweep) / SR) * np.exp(-t * 7.5)
    kick[:60] += np.linspace(.6, 0, 60)  # click
    t2 = np.arange(int(0.25 * SR)) / SR
    snare = _bandpass(rng.standard_normal(len(t2)).astype(np.float32), 1200, 9000) * np.exp(-t2 * 17) * 1.4
    snare += 0.5 * np.sin(2 * np.pi * 190 * t2) * np.exp(-t2 * 30)
    t3 = np.arange(int(0.06 * SR)) / SR
    hat = _highpass(rng.standard_normal(len(t3)).astype(np.float32), 7000, 4) * np.exp(-t3 * 70) * 0.9
    t4 = np.arange(int(0.3 * SR)) / SR
    ohat = _highpass(rng.standard_normal(len(t4)).astype(np.float32), 6500, 4) * np.exp(-t4 * 12) * 0.6
    return [d.astype(np.float32) for d in (kick, snare, hat, ohat)]


def beat_track(bars: int, bpm: float, swing: float = 0.12, seed=0) -> np.ndarray:
    """Boom-bap: kick, snare on 2 & 4, swung hats, 808 bass on a minor progression."""
    kick, snare, hat, ohat = _drums(seed)
    step = 60.0 / bpm / 4
    total = int((bars * 16 * step + 1.0) * SR)
    mix = np.zeros(total, dtype=np.float32)
    rng = np.random.default_rng(seed + 1)
    kicks = [[0, 7, 10], [0, 3, 10, 13]]
    roots = [45, 41, 43, 40]  # A, F, G, E (A minor-ish), in MIDI
    for bar in range(bars):
        for s in range(16):
            at = (bar * 16 + s) * step + (swing * step if s % 2 else 0)
            i = int(at * SR)

            def put(sample, gain):
                end = min(total, i + len(sample))
                mix[i:end] += sample[:end - i] * gain

            if s in kicks[bar % 2]:
                put(kick, 0.9)
                hz = midi_hz(roots[(bar // 2) % len(roots)] - 12)
                n = int(min(0.9, (16 - s) * step) * SR)
                tt = np.arange(n) / SR
                b = np.tanh(2.2 * np.sin(2 * np.pi * hz * tt)) * np.exp(-tt * 2.8) * 0.33
                put(b.astype(np.float32), 1.0)
            if s in (4, 12):
                put(snare, 0.55)
            if s % 2 == 0:
                put(hat, 0.22 + 0.1 * rng.random())
            elif s == 15 and bar % 2:
                put(ohat, 0.18)
            elif rng.random() < 0.18:
                put(hat, 0.1)
    return mix


def reverb(x: np.ndarray, seconds=1.6, wet=0.25, seed=3) -> np.ndarray:
    rng = np.random.default_rng(seed)
    n = int(seconds * SR)
    ir = rng.standard_normal(n).astype(np.float32) * np.exp(-np.linspace(0, 7, n)).astype(np.float32)
    ir = _lowpass_f(ir, 4500)
    ir[: int(0.012 * SR)] = 0  # pre-delay
    ir /= np.sqrt(np.sum(ir ** 2)) + 1e-9
    tail = sps.fftconvolve(x, ir).astype(np.float32)
    out = np.zeros(len(tail), dtype=np.float32)
    out[: len(x)] += x * (1 - wet * 0.4)
    out += tail * wet
    return out


def compress(x: np.ndarray, threshold_db=-20.0, ratio=3.0, makeup_db=4.0) -> np.ndarray:
    env = np.sqrt(sps.lfilter([0.002], [1, -0.998], x.astype(np.float64) ** 2) + 1e-10)
    level = 20 * np.log10(env)
    over = np.maximum(0, level - threshold_db)
    gain = 10 ** ((-over * (1 - 1 / ratio) + makeup_db) / 20)
    return (x * gain).astype(np.float32)


def master(x: np.ndarray, peak=0.92) -> np.ndarray:
    m = float(np.max(np.abs(x))) if len(x) else 0
    if m > 1e-6:
        x = x * (peak / m) if m > peak else x
    return np.tanh(x * 1.05).astype(np.float32) / np.float32(math.tanh(1.05))


def active_rms(x: np.ndarray) -> float:
    """RMS over the parts that have sound, so pauses between lines don't skew levels."""
    if len(x) < 512:
        return float(np.sqrt(np.mean(x ** 2))) if len(x) else 0.0
    r = np.sqrt(np.mean(x[: len(x) // 512 * 512].reshape(-1, 512) ** 2, axis=1))
    live = r[r > max(1e-4, float(r.max()) * 0.05)]
    return float(np.sqrt(np.mean(live ** 2))) if len(live) else 0.0


def soft_limit(x: np.ndarray, knee: float = 0.8, ceiling: float = 0.98) -> np.ndarray:
    """Round off peaks above `knee` so they never pass `ceiling` (no flat-topped clipping)."""
    a = np.abs(x)
    over = a > knee
    if not over.any():
        return x
    y = x.copy()
    span = ceiling - knee
    y[over] = np.sign(x[over]) * (knee + span * np.tanh((a[over] - knee) / span))
    return y


def match_rms(y: np.ndarray, ref: np.ndarray) -> np.ndarray:
    ry, rr = active_rms(y), active_rms(ref)
    return (y * (rr / ry)).astype(np.float32) if ry > 1e-6 else y


# --------------------------------------------------------------------------- lyrics

def split_lines(text: str, max_words: int, limit: int = 24) -> list[str]:
    lines = [l.strip() for l in text.splitlines() if l.strip()]
    out: list[str] = []
    for line in lines:
        words = line.split()
        if len(words) <= max_words:
            out.append(line)
            continue
        phrases = re.split(r"(?<=[,.!?;:])\s+", line)
        current: list[str] = []
        for phrase in phrases:
            pw = phrase.split()
            while len(pw) > max_words:  # a very long phrase: break by word count
                if current:
                    out.append(" ".join(current)); current = []
                out.append(" ".join(pw[:max_words])); pw = pw[max_words:]
            if len(current) + len(pw) > max_words and current:
                out.append(" ".join(current)); current = []
            current += pw
        if current:
            out.append(" ".join(current))
    return out[:limit]


# --------------------------------------------------------------------------- sing

def sing_line(x: np.ndarray, slots, start_beat: float, spb: float, root_midi: int, scale,
              humanize=0.12, seed=0) -> tuple[np.ndarray, np.ndarray, int]:
    """Fit one spoken line onto melody slots starting at start_beat.

    Returns (lead vocal, harmony vocal, number of slots used). Audio is placed relative to
    the start of the song timeline (start_beat * spb seconds), with headroom for lead-ins.
    """
    x = trim_silence(x)
    f0 = f0_track(x)
    units = syllables(x, f0)
    if not units:
        return np.zeros(1, np.float32), np.zeros(1, np.float32), 0
    marks, periods, voiced = pitch_marks(x, f0)
    voice_med = float(np.median(f0[f0 > 0])) if np.any(f0 > 0) else 200.0

    # slots for this line: the run of slots starting at start_beat
    first = next(i for i, s in enumerate(slots) if s[0] >= start_beat - 1e-6)
    use = slots[first:first + len(units)]
    if len(use) < len(units):  # out of slots (should not happen): reuse the last rhythm
        use = use + [use[-1]] * (len(units) - len(use))

    end_beat = start_beat + sum(s[1] for s in use)
    lead_total = np.zeros(int((end_beat * spb + 3) * SR), dtype=np.float32)
    harm_total = np.zeros_like(lead_total)
    notes = [midi_hz(root_midi + degree_semitone(s[2], scale)) for s in use]
    harms = [midi_hz(root_midi + degree_semitone(s[2] + 2, scale)) for s in use]

    for i, u in enumerate(units):
        slot_beat, length, _deg, _bar = use[i]
        slot_t = slot_beat * spb
        lead = u.va - u.lead
        vowel_in = u.vb - u.va
        tail = u.tail - u.vb
        # nucleus lasts until the next syllable's consonant starts (legato), within limits
        next_t = (use[i + 1][0] * spb) if i + 1 < len(units) else slot_t + length * spb
        next_lead = (units[i + 1].va - units[i + 1].lead) / SR if i + 1 < len(units) else 0
        want = max(0.06, next_t - slot_t - min(next_lead, 0.12) - 0.01)
        vowel_out = int(np.clip(want * SR, 0.6 * vowel_in, 7.0 * vowel_in))
        out_len = lead + vowel_out + tail
        knots_out = [0, lead, lead + vowel_out, out_len]
        knots_in = [u.lead, u.va, u.vb, u.tail]
        prev = notes[i - 1] if i else notes[i]

        def make_target(note, prev_note, base_med=voice_med):
            def target(ts):
                if ts < lead or ts > lead + vowel_out:
                    return 0.0
                t = (ts - lead) / SR
                glide = min(1.0, t / 0.05)
                hz = math.exp(math.log(prev_note) + (math.log(note) - math.log(prev_note)) * glide)
                depth = min(1.0, max(0.0, (t - 0.18) / 0.25)) * 0.018  # ~30 cents
                hz *= 1 + depth * math.sin(2 * math.pi * 5.4 * t)
                if humanize:
                    fi = int(np.interp(ts, knots_out, knots_in) / HOP)
                    if 0 <= fi < len(f0) and f0[fi] > 0:
                        hz *= (f0[fi] / base_med) ** humanize
                return hz
            return target

        seg = psola(x, marks, periods, voiced, out_len, knots_out, knots_in, make_target(notes[i], prev), seed + i)
        hseg = psola(x, marks, periods, voiced, out_len, knots_out, knots_in,
                     make_target(harms[i], harms[i - 1] if i else harms[i]), seed + 100 + i)
        at = int(slot_t * SR) - lead + int(0.5 * SR)  # +0.5 s headroom, removed by the caller
        if at < 0:
            seg, hseg, at = seg[-at:], hseg[-at:], 0
        end = min(len(lead_total), at + len(seg))
        lead_total[at:end] += seg[: end - at]
        harm_total[at:end] += hseg[: end - at]
    return lead_total, harm_total, len(units)


def sing(lines_audio: list[np.ndarray], melody: str, bpm: float | None, voice_hz: float, harmony: bool,
         backing: bool = True, progress=None) -> np.ndarray:
    preset = MELODIES.get(melody, MELODIES["pop"])
    bpm = float(bpm or preset["bpm"])
    spb = 60.0 / bpm
    beats = preset["beats"]
    # key: a little above the speaking pitch, snapped to a semitone so the backing is in tune
    root_midi = int(round(hz_midi(max(80.0, voice_hz)) + 1)) if voice_hz > 0 else 57
    # put the tonic near the bottom of the tune's range (contour mostly 0..5 degrees)
    root_midi -= 3
    slots = melody_slots(preset, 64)
    leads, harms = [], []
    beat = float(beats)  # one bar of intro
    for n, x in enumerate(lines_audio):
        if progress:
            progress(f"Tuning line {n + 1} of {len(lines_audio)}")
        lead, harm, used = sing_line(x, slots, beat, spb, root_midi, preset["scale"], seed=n * 7)
        leads.append((lead, harm))
        if used:
            first = next(i for i, s in enumerate(slots) if s[0] >= beat - 1e-6)
            end = slots[first + used - 1][0] + slots[first + used - 1][1]
        else:
            end = beat
        beat = math.ceil((end + 0.5) / beats - 1e-6) * beats  # next line starts on the next bar
    total_bars = int(beat / beats) + 1
    length = int((total_bars * beats * spb + 3) * SR)
    vocal = np.zeros(length, np.float32)
    harmony_mix = np.zeros(length, np.float32)
    for lead, harm in leads:
        n = min(length, len(lead) - int(0.5 * SR))
        vocal[:n] += lead[int(0.5 * SR): int(0.5 * SR) + n]
        harmony_mix[:n] += harm[int(0.5 * SR): int(0.5 * SR) + n]
    ref = np.concatenate(lines_audio) if lines_audio else vocal
    voice = _highpass(match_rms(vocal, ref), 90)
    if harmony:
        voice = voice + 0.38 * _highpass(match_rms(harmony_mix, ref), 120)
    voice = compress(voice, -22, 2.5, 3)
    voice = reverb(voice, 1.8, 0.28)
    if backing:
        bed = backing_track(preset, root_midi, total_bars, bpm)
        out = np.zeros(max(len(voice), len(bed)), np.float32)
        out[: len(voice)] += voice
        out[: len(bed)] += bed * (active_rms(voice) / (active_rms(bed) + 1e-9)) * 0.45
    else:
        out = voice
    return master(trim_end(out))


def trim_end(x: np.ndarray) -> np.ndarray:
    nz = np.flatnonzero(np.abs(x) > 1e-4)
    return x[: nz[-1] + int(0.05 * SR)] if len(nz) else x


# --------------------------------------------------------------------------- rap

def rap_line(x: np.ndarray, bpm: float, seed=0) -> tuple[np.ndarray, int]:
    """Quantise one spoken line onto a 16th grid. Returns (audio from the bar start, bars used)."""
    x = trim_silence(x)
    f0 = f0_track(x)
    units = syllables(x, f0)
    step = 60.0 / bpm / 4
    bar = 16 * step
    if not units:
        return np.zeros(int(bar * SR), np.float32), 1
    marks, periods, voiced = pitch_marks(x, f0)
    t0 = units[0].lead
    onsets = np.array([(u.va - t0) / SR for u in units])
    natural = (units[-1].vb - t0) / SR
    bars = max(1, int(round(natural / (bar * 0.88))))
    scale = float(np.clip(bars * bar * 0.9 / max(natural, 1e-3), 0.72, 1.35))
    rate = len(units) / max(natural * scale, 1e-3)
    grid = step if rate < 0.95 / step else step / 2
    q, last = [], -1.0
    for o in onsets * scale:
        slot = round(o / grid) * grid
        if slot <= last + 1e-6:
            slot = last + grid
        q.append(slot); last = slot
    lead_room = int(0.25 * SR)
    out = np.zeros(int((bars * bar + 1.5) * SR) + lead_room, np.float32)
    for i, u in enumerate(units):
        lead = u.va - u.lead
        vowel_in = u.vb - u.va
        tail = u.tail - u.vb
        nxt = q[i + 1] if i + 1 < len(units) else q[i] + vowel_in / SR * 1.2
        next_lead = (units[i + 1].va - units[i + 1].lead) / SR if i + 1 < len(units) else 0
        want = nxt - q[i] - min(next_lead, 0.1) - 0.005
        vowel_out = int(np.clip(want * SR, 0.65 * vowel_in, 1.5 * vowel_in))
        out_len = lead + vowel_out + tail
        seg = psola(x, marks, periods, voiced, out_len, [0, lead, lead + vowel_out, out_len],
                    [u.lead, u.va, u.vb, u.tail], None, seed + i)
        at = lead_room + int(q[i] * SR) - lead
        at = max(0, at)
        end = min(len(out), at + len(seg))
        out[at:end] += seg[: end - at]
    out = match_rms(out, x)
    needed_bars = max(bars, int(math.ceil((q[-1] + 0.25) / bar)))
    return out, needed_bars


def rap(lines_audio: list[np.ndarray], bpm: float | None, with_beat: bool = True, progress=None) -> np.ndarray:
    bpm = float(bpm or 90)
    bar = 60.0 / bpm * 4
    lead_room = int(0.25 * SR)
    placed, bar_index = [], 1  # one bar of beat before the first line
    for n, x in enumerate(lines_audio):
        if progress:
            progress(f"Flowing line {n + 1} of {len(lines_audio)}")
        audio, bars = rap_line(x, bpm, seed=n * 11)
        placed.append((bar_index, audio))
        bar_index += bars
    total_bars = bar_index + 1
    length = int((total_bars * bar + 1.5) * SR)
    vocal = np.zeros(length, np.float32)
    for b, audio in placed:
        at = int(b * bar * SR) - lead_room
        end = min(length, at + len(audio))
        vocal[at:end] += audio[: end - at]
    vocal = _highpass(vocal, 100)
    vocal = compress(vocal, -24, 4, 6)
    vocal = np.tanh(vocal * 1.6) / 1.6
    vocal = reverb(vocal, 0.9, 0.08)
    if with_beat:
        beat = beat_track(total_bars, bpm)
        out = np.zeros(max(len(vocal), len(beat)), np.float32)
        out[: len(vocal)] += vocal
        out[: len(beat)] += beat * (active_rms(vocal) / (active_rms(beat) + 1e-9)) * 0.7
    else:
        out = vocal
    return master(trim_end(out))


# --------------------------------------------------------------------------- whisper / robot

def whisper(x: np.ndarray, seed=0) -> np.ndarray:
    """Keep the voice's spectral envelope (LPC), replace the buzz with breath noise."""
    import librosa
    if len(x) < 1024:
        return x
    rng = np.random.default_rng(seed)
    n, hop, order = 512, 128, 22
    pre = np.append(x[0], x[1:] - 0.95 * x[:-1]).astype(np.float32)
    pad = np.pad(pre, (n, n))
    frames = librosa.util.frame(pad, frame_length=n, hop_length=hop).T.copy()
    win = np.hanning(n).astype(np.float32)
    energy = np.sqrt(np.mean((frames * win) ** 2, axis=1))
    live = energy > 1e-5
    coeffs = np.zeros((len(frames), order + 1), dtype=np.float32)
    coeffs[:, 0] = 1
    if live.any():
        coeffs[live] = librosa.lpc(frames[live] * win + 1e-7 * rng.standard_normal((live.sum(), n)),
                                   order=order, axis=-1)
    out = np.zeros(len(pad) + n, dtype=np.float32)
    norm = np.zeros_like(out)
    for i, frame in enumerate(frames):
        a = coeffs[i]
        if not live[i] or not np.all(np.isfinite(a)):
            continue
        resid = sps.lfilter(a, [1.0], frame * win)
        g = float(np.sqrt(np.mean(resid ** 2)))
        noise = rng.standard_normal(n).astype(np.float32) * g
        y = sps.lfilter([1.0], a, noise).astype(np.float32)
        if not np.all(np.isfinite(y)):
            continue
        out[i * hop: i * hop + n] += y * win
        norm[i * hop: i * hop + n] += win ** 2
    out = out[n: n + len(x)] / np.maximum(norm[n: n + len(x)], 1e-3)
    out = sps.lfilter([1.0], [1.0, -0.95], out).astype(np.float32)   # de-emphasis
    out = _highpass(out, 280)
    out = match_rms(out, x) * 0.75
    return soft_limit(out).astype(np.float32)


def robot(x: np.ndarray, hz: float = 0.0, seed=0) -> np.ndarray:
    """One flat pitch (the voice's own median, unless given) plus a short metallic comb."""
    if len(x) < 1024:
        return x
    f0 = f0_track(x)
    if not np.any(f0 > 0):
        return x
    note = hz if hz > 0 else float(np.median(f0[f0 > 0]))
    note = midi_hz(round(hz_midi(note)))
    marks, periods, voiced = pitch_marks(x, f0)
    y = psola(x, marks, periods, voiced, len(x), [0, len(x)], [0, len(x)], lambda t: note, seed)
    d = int(0.0045 * SR)
    comb = y.copy()
    for _ in range(3):
        comb[d:] += 0.45 * comb[:-d]
    t = np.arange(len(y)) / SR
    ring = comb * (0.75 + 0.25 * np.sin(2 * np.pi * 55 * t))
    out = match_rms(0.55 * y + 0.45 * ring.astype(np.float32), x)
    return soft_limit(out).astype(np.float32)
