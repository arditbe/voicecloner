"""Preserve voice references; optionally reduce low background rumble in generated audio."""
from __future__ import annotations

import numpy as np
import scipy.ndimage as ndi
import scipy.signal as sps

SR = 22050
CLEANUP_VERSION = 2
OUTPUT_PROCESSING_VERSION = 3


def reduce_background_rumble(x: np.ndarray) -> np.ndarray:
    """Reduce low background energy in output, protecting strong voice harmonics.

    Learn the noise floor from real pauses in this generated chunk. Never run on
    a voice reference: changing conditioning can change the generated identity.
    Without a clear quiet/speech separation, leave the audio untouched.
    """
    y = np.asarray(x, dtype=np.float32).copy()
    if not np.isfinite(y).all():
        raise ValueError("Audio contains non-finite samples.")
    size, hop = 2048, 256
    if len(y) < size * 3:
        return y
    frequencies, times, spectrum = sps.stft(y, fs=SR, nperseg=size, noverlap=size - hop)
    power = np.abs(spectrum) ** 2
    levels = np.sqrt(np.sum(power, axis=0) * (4 / 3))
    interior = (times * SR >= size / 2) & (times * SR <= len(y) - size / 2)
    interior_levels = levels[interior]
    active = float(np.percentile(interior_levels, 90))
    floor = float(np.percentile(interior_levels, 25))
    if active <= 1e-6 or floor > active * 0.08:
        return y
    quiet = interior & (levels <= floor)
    if np.count_nonzero(quiet) < 8:
        return y
    noise = np.median(power[:, quiet], axis=1) * 1.4
    noise = ndi.gaussian_filter1d(noise, sigma=0.75)[:, None]
    fraction = 1.5 * noise / np.maximum(power, 1e-20)
    gain = np.clip(1 - fraction, 0.18, 1.0)
    gain[fraction < 0.02] = 1.0
    # Smoothing only lifts suppression: strong voice bins keep their full gain,
    # even when adjacent bins contain rumble. Avoid isolated spectral holes.
    gain = np.maximum(gain, ndi.gaussian_filter(gain, sigma=(0.75, 1.25)))
    # Leave the upper spectrum (breath and consonant detail) completely alone.
    band = np.clip((1400 - frequencies) / 500, 0, 1)[:, None]
    gain = 1 - (1 - gain) * band
    _, reduced = sps.istft(spectrum * gain, fs=SR, nperseg=size, noverlap=size - hop)
    return reduced[:len(y)].astype(np.float32)


def limit_peaks(x: np.ndarray, ceiling: float = 0.96) -> np.ndarray:
    """Use one gain for the clip, preserving waveform shape and speech dynamics."""
    x = np.asarray(x, dtype=np.float32)
    if not x.size:
        return x.copy()
    if not np.isfinite(x).all():
        raise ValueError("Audio contains non-finite samples.")
    peak = float(np.max(np.abs(x)))
    return (x * min(1.0, ceiling / max(peak, 1e-12))).astype(np.float32)


def clean_speech(x: np.ndarray) -> np.ndarray:
    """Fade chunk edges without filtering, denoising, gating, or changing pitch."""
    y = np.asarray(x, dtype=np.float32).copy()
    if not y.size:
        return y
    if not np.isfinite(y).all():
        raise ValueError("Audio contains non-finite samples.")
    # Independently generated chunks may start or end away from zero. A 4 ms
    # cosine fade prevents the discontinuity from becoming a playback click.
    fade = min(round(0.004 * SR), len(y) // 2)
    if fade > 1:
        ramp = np.sin(np.linspace(0, np.pi / 2, fade)) ** 2
        y[:fade] *= ramp
        y[-fade:] *= ramp[::-1]
    elif len(y) <= 2:
        y[:] = 0
    return y.astype(np.float32)
