"""Low-latency streaming synthesis on top of the MLX IndexTTS2 port.

Same pretrained weights and references as runtime_mlx.py; only the inference
schedule changes:

* text is split into chunks and each chunk's audio is yielded as soon as it is
  ready (a short first chunk keeps time-to-first-audio low);
* the S2Mel diffusion prompt uses only the most energetic few seconds of the
  reference mel instead of the full ~11 s excerpt (speaker conditioning for the
  GPT stage still uses the whole reference);
* diffusion steps and classifier-free guidance are configurable;
* speaker/emotion conditioning is cached per (voice, emotion, strength);
* vocoder inputs are padded to fixed length buckets so the compiled BigVGAN
  graph is reused instead of retraced for every new length.
"""
from __future__ import annotations

import time
from dataclasses import dataclass, replace

import numpy as np
import mlx.core as mx

from mlx_indextts import generate_v2 as g2
from mlx_indextts.generate import compress_silence

def _fast_upsample(self, x: mx.array) -> mx.array:
    """Polyphase form of UpSample1d (ratio 2, symmetric 12-tap Kaiser-sinc).

    Mathematically identical to the depthwise conv_transpose1d it replaces, but
    uses shifted slices + scalar multiply-adds, which MLX fuses and runs far
    faster than grouped convolutions on Apple GPUs.
    """
    length = x.shape[-1]
    xp = mx.pad(x, ((0, 0), (0, 0), (self.pad, self.pad)), mode="edge")
    taps = self._taps
    half = self.kernel_size // 2           # 6
    base_even = self.pad_left // 2         # 7
    even = sum(xp[:, :, base_even - j: base_even - j + length] * taps[2 * j + 1] for j in range(half))
    odd = sum(xp[:, :, base_even + 1 - j: base_even + 1 - j + length] * taps[2 * j] for j in range(half))
    out = mx.stack([even, odd], axis=-1).reshape(x.shape[0], x.shape[1], 2 * length)
    return out * self.ratio


def _fast_downsample(self, x: mx.array) -> mx.array:
    """Strided-slice form of DownSample1d (ratio 2, symmetric 12-tap filter)."""
    length = x.shape[-1]
    xp = mx.pad(x, ((0, 0), (0, 0), (self.pad_left, self.pad_right)), mode="edge")
    out_len = (length + self.pad_left + self.pad_right - self.kernel_size) // self.ratio + 1
    span = (out_len - 1) * self.ratio + 1
    return sum(xp[:, :, k: k + span: self.ratio] * self._taps[k] for k in range(self.kernel_size))


def install_fast_vocoder_kernels() -> bool:
    """Patch the BigVGAN anti-alias resamplers. Call before the vocoder's first use."""
    from mlx_indextts.models import activations as act
    up, down = act.UpSample1d, act.DownSample1d
    if getattr(up, "_fast_installed", False):
        return True
    probe_up, probe_down = up(2, 12), down(2, 12)
    if probe_up.ratio != 2 or probe_up.kernel_size != 12 or probe_up.pad_left != 15:
        return False  # different geometry than this polyphase form supports
    filt = np.array(probe_up._filter).reshape(-1)
    if not np.allclose(filt, filt[::-1]):
        return False  # polyphase form assumes a symmetric filter
    taps = [float(v) for v in filt]
    up._taps = taps
    down._taps = [float(v) for v in np.array(probe_down._filter).reshape(-1)]
    up._orig_call, down._orig_call = up.__call__, down.__call__
    up.__call__, down.__call__ = _fast_upsample, _fast_downsample
    up._fast_installed = True
    return True


SAMPLE_RATE = 22050
HOP = 256
FRAMES_PER_SECOND = SAMPLE_RATE / HOP  # ≈ 86.1 mel frames per second
SENTENCE_END = {".", "!", "?", "▁.", "▁?", "▁!"}
SOFT_BREAK = {",", "▁,", ";", "▁;", ":", "▁:", "-", "▁-"}


@dataclass(frozen=True)
class FastSettings:
    diffusion_steps: int = 10
    cfg_rate: float = 0.7
    prompt_seconds: float = 4.0      # 0 = use the full reference mel
    first_chunk_tokens: int = 24     # short opener so audio starts quickly
    chunk_tokens: int = 70
    chunk_growth: float = 1.6
    vocoder_bucket_frames: int = 64  # 0 = no padding (retrace per length)
    gap_ms: int = 60                 # silence between chunks
    temperature: float = 0.8
    top_p: float = 0.8
    top_k: int = 30
    repetition_penalty: float = 10.0
    max_mel_tokens: int = 1500


PRESETS = {
    # Speaker similarity to the reference (CAMPPlus cosine, 4 clips each; two real excerpts of
    # the same speaker score 0.64 against each other) and measured RTF on an M1 Max:
    "turbo": FastSettings(diffusion_steps=8, cfg_rate=0.0, prompt_seconds=3.0,      # sim 0.61 · RTF ≈ 0.44
                          first_chunk_tokens=12, chunk_growth=2.0),
    "realtime": FastSettings(diffusion_steps=8, cfg_rate=0.7, prompt_seconds=5.0,   # sim 0.68 · RTF ≈ 0.55
                             first_chunk_tokens=12, chunk_growth=1.6),
    "fast": FastSettings(diffusion_steps=10, cfg_rate=0.7, prompt_seconds=5.0,      # sim 0.71 · RTF ≈ 0.62
                         first_chunk_tokens=20, chunk_growth=1.4),
    "quality": FastSettings(diffusion_steps=16, cfg_rate=0.7, prompt_seconds=0.0,   # sim 0.75 · RTF ≈ 0.9
                            first_chunk_tokens=40, chunk_tokens=120, chunk_growth=1.1),
}


def _is_word_start(token: str) -> bool:
    return token.startswith("▁")


def split_chunks(tokens: list[str], first_limit: int, limit: int, growth: float = 2.0) -> list[list[str]]:
    """Split tokens into chunks: sentence boundaries first, then soft breaks, then word starts.

    Chunk caps grow by `growth` from `first_limit` up to `limit` (12 → 24 → 48 → 70 …
    for 2.0). With an RTF below 1/growth each chunk is ready before the previous one
    finishes playing, so a short opener does not cause a stall later.
    """
    chunks: list[list[str]] = []
    i = 0
    while i < len(tokens):
        cap = min(limit, int(first_limit * growth ** len(chunks)))
        rest = tokens[i:]
        if len(rest) <= cap:
            chunks.append(rest)
            break
        window = rest[:cap + 1]
        cut = 0
        for kinds in (SENTENCE_END, SOFT_BREAK):
            for j in range(len(window) - 1, 0, -1):
                if window[j] in kinds:
                    cut = j + 1
                    break
            if cut:
                break
        if not cut:  # no punctuation: break before a word start
            for j in range(cap, 1, -1):
                if _is_word_start(rest[j]):
                    cut = j
                    break
        if not cut:
            cut = cap
        chunks.append(rest[:cut])
        i += cut
    # Merge a tiny trailing chunk into its predecessor.
    if len(chunks) > 1 and len(chunks[-1]) < 4:
        tail = chunks.pop()
        chunks[-1] = chunks[-1] + tail
    return chunks


class Cancelled(Exception):
    """Raised inside generation when `StreamingSynth.should_stop()` returns True."""


class StreamingSynth:
    def __init__(self, native, settings: FastSettings | None = None):
        self.native = native
        self.should_stop = None  # optional callable; checked every 16 GPT tokens and between chunks
        self.settings = settings or FastSettings()
        self._cond_cache: dict = {}
        self._prompt_cache: dict = {}

    # ----- conditioning -------------------------------------------------
    def _features(self, path: str):
        return self.native._mlx_reference_features(self.native._process_reference_audio(path))

    def _conditioning(self, voice: str, emotion: str | None, emo_alpha: float, emo_vector):
        key = (voice, emotion, round(float(emo_alpha), 4), tuple(emo_vector) if emo_vector is not None else None)
        hit = self._cond_cache.get(key)
        if hit is not None:
            return hit
        n = self.native
        ref_data = n._process_reference_audio(voice)
        spk = n._mlx_reference_features(ref_data)
        emo = self._features(emotion) if emotion else spk
        ref_alpha = max(0.0, min(1.0, emo_alpha)) if emotion else 1.0
        base = spk["emotion_vec"] + ref_alpha * (emo["emotion_vec"] - spk["emotion_vec"])
        if emo_vector is not None:
            weights = g2.normalize_emotion_input(list(emo_vector))
            scale = max(0.0, min(1.0, emo_alpha))
            if scale != 1.0:
                weights = {k: v * scale for k, v in weights.items()}
            mat = mx.array(n._compute_emotion_vector(weights, ref_data["style"], use_random=False).cpu().numpy())
            total = sum(weights.get(c, 0.0) for c in g2.EMOTION_CATEGORIES)
            emo_vec = mat if total >= 1.0 else mat + (1.0 - total) * base
        else:
            emo_vec = base
        cond = n.gpt.prepare_conditioning_latents(spk["speech_cond"], emo_vec, batch_size=1)
        mx.eval(cond)
        self._cond_cache[key] = (cond, spk)
        return cond, spk

    def _prompt(self, voice: str, spk: dict, seconds: float):
        """Pick the most energetic `seconds` window of the reference mel for the diffusion prompt."""
        key = (voice, seconds)
        hit = self._prompt_cache.get(key)
        if hit is not None:
            return hit
        ref_mel, prompt_cond = spk["ref_mel"], spk["prompt_condition"]
        total = ref_mel.shape[-1]
        n = int(round(seconds * FRAMES_PER_SECOND))
        if seconds <= 0 or n >= total:
            out = (ref_mel, prompt_cond)
        else:
            energy = np.array(ref_mel[0].mean(axis=0))
            sums = np.convolve(energy, np.ones(n), mode="valid")
            start = int(np.argmax(sums))
            out = (ref_mel[:, :, start:start + n], prompt_cond[:, start:start + n, :])
            mx.eval(*out)
        self._prompt_cache[key] = out
        return out

    # ----- GPT decoding ---------------------------------------------------
    def _forward(self, x: mx.array, kv: list, pos: int) -> mx.array:
        """GPT-2 forward with preallocated KV buffers and fused attention."""
        model = self.native.gpt.gpt
        B, L, D = x.shape
        H = model.num_heads
        hd = D // H
        mask = "causal" if L > 1 else None
        for block, (kbuf, vbuf) in zip(model.h, kv):
            attn = block.attn
            q, k, v = mx.split(attn.c_attn(block.ln_1(x)), 3, axis=-1)
            kvt = kbuf.dtype
            q = q.reshape(B, L, H, hd).transpose(0, 2, 1, 3).astype(kvt)
            kbuf[:, :, pos:pos + L, :] = k.reshape(B, L, H, hd).transpose(0, 2, 1, 3).astype(kvt)
            vbuf[:, :, pos:pos + L, :] = v.reshape(B, L, H, hd).transpose(0, 2, 1, 3).astype(kvt)
            o = mx.fast.scaled_dot_product_attention(q, kbuf[:, :, :pos + L, :], vbuf[:, :, :pos + L, :],
                                                     scale=attn.scale, mask=mask).astype(x.dtype)
            x = x + attn.c_proj(o.transpose(0, 2, 1, 3).reshape(B, L, D))
            x = x + block.mlp(block.ln_2(x))
        return model.ln_f(x)

    KV_BUCKET = 128
    KV_DTYPE = None  # None = same as activations (fp32); mx.float16 halves KV bandwidth

    def _decode_step(self, s: FastSettings):
        """Compiled single-token GPT step + sampling over fixed-size KV buffers.

        Shapes stay constant within a KV bucket (the attention mask hides unused
        slots), so MLX traces once per bucket size and then replays a fused graph
        instead of dispatching ~400 small kernels per token. The random state is
        threaded through explicitly so sampling can live inside the graph.
        """
        key = (s.temperature, s.top_k, s.top_p, s.repetition_penalty)
        cache = self.__dict__.setdefault("_compiled_steps", {})
        if key in cache:
            return cache[key]
        model, gpt = self.native.gpt.gpt, self.native.gpt
        H = model.num_heads
        vocab = gpt.mel_head.weight.shape[0]
        positions = mx.arange(vocab)

        def core(x, pos, seen, *kv_flat):
            B, L, D = x.shape
            hd = D // H
            cap = kv_flat[0].shape[2]
            kvt = kv_flat[0].dtype
            mask = mx.where(mx.arange(cap) <= pos[0], 0.0, float("-inf")).astype(kvt)[None, None, None, :]
            out = []
            for i, block in enumerate(model.h):
                attn = block.attn
                q, k, v = mx.split(attn.c_attn(block.ln_1(x)), 3, axis=-1)
                q = q.reshape(B, L, H, hd).transpose(0, 2, 1, 3).astype(kvt)
                kbuf = mx.slice_update(kv_flat[2 * i], k.reshape(B, L, H, hd).transpose(0, 2, 1, 3).astype(kvt), pos, axes=(2,))
                vbuf = mx.slice_update(kv_flat[2 * i + 1], v.reshape(B, L, H, hd).transpose(0, 2, 1, 3).astype(kvt), pos, axes=(2,))
                o = mx.fast.scaled_dot_product_attention(q, kbuf, vbuf, scale=attn.scale, mask=mask).astype(x.dtype)
                x = x + attn.c_proj(o.transpose(0, 2, 1, 3).reshape(B, L, D))
                x = x + block.mlp(block.ln_2(x))
                out += [kbuf, vbuf]
            logits = gpt.mel_head(gpt.final_norm(model.ln_f(x)))[:, 0, :]
            tok = self._sample_logits(logits, seen, s)
            seen = mx.logical_or(seen, positions[None, :] == tok[:, None])
            return (tok, seen, *out)

        state = [mx.random.state]
        cache[key] = mx.compile(core, inputs=state, outputs=state)
        return cache[key]

    def _sample(self, hidden: mx.array, seen: mx.array, s: FastSettings) -> mx.array:
        gpt = self.native.gpt
        return self._sample_logits(gpt.mel_head(gpt.final_norm(hidden[:, -1:, :]))[:, 0, :], seen, s)

    def _sample_logits(self, logits: mx.array, seen: mx.array, s: FastSettings) -> mx.array:
        """Repetition penalty → temperature → top-k → top-p → sample, all on the GPU.

        Same distribution as UnifiedVoiceV2._sample: the penalty hits each previously
        generated token once, and top-p is evaluated within the top-k candidates
        (everything else is already -inf after top-k).
        """
        logits = logits.astype(mx.float32)
        if s.repetition_penalty != 1.0:
            pen = mx.where(logits > 0, logits / s.repetition_penalty, logits * s.repetition_penalty)
            logits = mx.where(seen, pen, logits)
        if s.temperature == 0:
            return mx.argmax(logits, axis=-1)
        logits = logits / s.temperature
        k = min(s.top_k, logits.shape[-1]) if s.top_k > 0 else logits.shape[-1]
        idx = mx.argpartition(-logits, kth=k - 1, axis=-1)[:, :k]
        vals = mx.take_along_axis(logits, idx, axis=-1)
        order = mx.argsort(-vals, axis=-1)
        vals = mx.take_along_axis(vals, order, axis=-1)
        idx = mx.take_along_axis(idx, order, axis=-1)
        if s.top_p < 1.0:
            cum = mx.cumsum(mx.softmax(vals, axis=-1), axis=-1)
            drop = mx.concatenate([mx.zeros((vals.shape[0], 1), dtype=mx.bool_), (cum > s.top_p)[:, :-1]], axis=-1)
            vals = mx.where(drop, float("-inf"), vals)
        choice = mx.random.categorical(vals, axis=-1)
        return mx.take_along_axis(idx, choice[:, None], axis=-1)[:, 0]

    def _gpt_codes(self, cond, token_ids, s: FastSettings) -> tuple[list[int], mx.array]:
        gpt = self.native.gpt
        model = gpt.gpt
        text_tokens = mx.array([token_ids], dtype=mx.int32)
        input_emb, _ = gpt.prepare_inputs(cond, text_tokens)
        start = gpt.mel_embedding(mx.array([[gpt.start_mel_token]], dtype=mx.int32))
        start = start + gpt.mel_pos_embedding.get_fixed_embedding(0)
        emb = mx.concatenate([input_emb, start], axis=1)
        D = emb.shape[-1]
        H = model.num_heads
        bucket = self.KV_BUCKET
        prefix = emb.shape[1]
        capacity = -(-(prefix + bucket // 2) // bucket) * bucket
        dtype = self.KV_DTYPE or emb.dtype
        kv = [(mx.zeros((1, H, capacity, D // H), dtype=dtype), mx.zeros((1, H, capacity, D // H), dtype=dtype))
              for _ in model.h]
        vocab = gpt.mel_head.weight.shape[0]
        positions = mx.arange(vocab)
        compiled = self._decode_step(s)

        def mark(seen, tok):
            return mx.logical_or(seen, positions[None, :] == tok[:, None])

        seen = mx.zeros((1, vocab), dtype=mx.bool_)
        tok = self._sample(self._forward(emb, kv, 0), seen, s)   # prefill (uncompiled, causal)
        seen = mark(seen, tok)
        flat = [b for pair in kv for b in pair]
        mx.async_eval(tok, seen, *flat)
        pos = prefix
        codes: list[int] = []
        stop = gpt.stop_mel_token
        for n in range(s.max_mel_tokens):
            if pos >= flat[0].shape[2]:  # grow KV buffers by one bucket (new trace, cached afterwards)
                pad = mx.zeros((1, H, bucket, D // H), dtype=dtype)
                flat = [mx.concatenate([b, pad], axis=2) for b in flat]
            # Queue step n+1 on the GPU before reading token n back to Python.
            # Same position rule as the reference loop: token n is fed at mel position n + 2.
            x = gpt.mel_embedding(tok[:, None]) + gpt.mel_pos_embedding.get_fixed_embedding(n + 2)
            nxt, nseen, *new_flat = compiled(x, mx.array([pos], dtype=mx.int32), seen, *flat)
            mx.async_eval(nxt, nseen, *new_flat)
            value = tok.item()
            if value == stop:
                break
            if n % 16 == 15 and self.should_stop is not None and self.should_stop():
                raise Cancelled()
            codes.append(value)
            tok, seen, flat, pos = nxt, nseen, new_flat, pos + 1
        return compress_silence(codes), text_tokens

    # ----- one chunk ----------------------------------------------------

    def _vocode(self, mel: mx.array, bucket: int) -> np.ndarray:
        frames = mel.shape[-1]
        if bucket > 0:
            padded = -(-frames // bucket) * bucket
            if padded > frames:
                floor = mx.min(mel)
                pad = mx.full((mel.shape[0], mel.shape[1], padded - frames), floor, dtype=mel.dtype)
                mel = mx.concatenate([mel, pad], axis=2)
        audio = self.native.bigvgan_mlx(mel)
        mx.eval(audio)
        return np.array(audio[0, 0, :frames * HOP])

    def _chunk_audio(self, cond, spk, prompt, token_ids, s: FastSettings, timings: dict):
        n = self.native
        t0 = time.perf_counter()
        codes, text_tokens = self._gpt_codes(cond, token_ids, s)
        t1 = time.perf_counter()
        timings["gpt"] += t1 - t0
        timings["mel_tokens"] += len(codes)
        if not codes:
            return None
        ref_mel, prompt_cond = prompt
        codes_mx = mx.array([codes], dtype=mx.int32)
        latent = n.s2mel_mlx.gpt_layer(n.gpt.forward_latent(cond, text_tokens, codes_mx))
        S = n._vq2emb_forward(codes_mx).transpose(0, 2, 1) + latent
        target = mx.array([int(len(codes) * 1.72)])
        regulated, *_ = n.s2mel_mlx.length_regulator(S, target, n_quantizers=3)
        mu = mx.concatenate([prompt_cond, regulated], axis=1)
        mel = n.s2mel_mlx.cfm.inference(mu=mu, x_lens=mx.array([mu.shape[1]]), prompt=ref_mel,
                                        style=spk["style"], f0=None, n_timesteps=s.diffusion_steps,
                                        temperature=1.0, inference_cfg_rate=s.cfg_rate)
        mel = mel[:, :, ref_mel.shape[-1]:]
        mx.eval(mel)
        t2 = time.perf_counter()
        timings["s2mel"] += t2 - t1
        audio = self._vocode(mel, s.vocoder_bucket_frames)
        timings["vocoder"] += time.perf_counter() - t2
        peak = float(np.abs(audio).max()) if audio.size else 0.0
        if peak > 1.0:
            audio = audio / peak
        return np.clip(audio, -0.99, 0.99).astype(np.float32)

    # ----- public -------------------------------------------------------
    def stream(self, text: str, voice: str, emotion: str | None = None, emo_alpha: float = 0.7,
               emo_vector=None, seed: int | None = None, **overrides):
        """Yield (audio_chunk: float32 ndarray @22.05 kHz, info: dict) as each chunk finishes."""
        s = replace(self.settings, **overrides) if overrides else self.settings
        if seed is not None:
            mx.random.seed(int(seed))
        started = time.perf_counter()
        cond, spk = self._conditioning(voice, emotion, emo_alpha, emo_vector)
        prompt = self._prompt(voice, spk, s.prompt_seconds)
        tokens = self.native.tokenizer.tokenize(text)
        chunks = split_chunks(tokens, s.first_chunk_tokens, s.chunk_tokens, s.chunk_growth)
        gap = np.zeros(int(SAMPLE_RATE * s.gap_ms / 1000), dtype=np.float32)
        for index, chunk in enumerate(chunks):
            if self.should_stop is not None and self.should_stop():
                raise Cancelled()
            timings = {"gpt": 0.0, "s2mel": 0.0, "vocoder": 0.0, "mel_tokens": 0}
            t = time.perf_counter()
            audio = self._chunk_audio(cond, spk, prompt, self.native.tokenizer.convert_tokens_to_ids(chunk), s, timings)
            if audio is None:
                continue
            if index < len(chunks) - 1 and gap.size:
                audio = np.concatenate([audio, gap])
            yield audio, {"index": index, "chunks": len(chunks), "text_tokens": len(chunk), "total_tokens": len(tokens),
                          "seconds": time.perf_counter() - t, "since_start": time.perf_counter() - started,
                          "audio_seconds": len(audio) / SAMPLE_RATE, **timings}

    def synthesize(self, text: str, voice: str, **kwargs) -> tuple[np.ndarray, list[dict]]:
        parts, infos = [], []
        for audio, info in self.stream(text, voice, **kwargs):
            parts.append(audio)
            infos.append(info)
        if not parts:
            raise RuntimeError("No audio generated")
        return np.concatenate(parts), infos
