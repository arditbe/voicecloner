"""Fetch official pretrained IndexTTS-2 weights; never reads user audio."""
from __future__ import annotations

import json
import os
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent
MODELS = ROOT / "models"
os.environ.update(HF_HOME=str(ROOT / ".cache/huggingface"),
                  HF_HUB_DISABLE_TELEMETRY="1", HF_HUB_DISABLE_IMPLICIT_TOKEN="1",
                  HF_HUB_DISABLE_XET="1", DO_NOT_TRACK="1")

from huggingface_hub import HfApi, hf_hub_download, snapshot_download

CORE = ["config.yaml", "bpe.model", "gpt.pth", "s2mel.pth",
        "wav2vec2bert_stats.pt", "feat1.pt", "feat2.pt"]


def snapshot(repo: str, dest: Path, files: list[str]) -> dict:
    revision = HfApi(token=False).model_info(repo).sha
    snapshot_download(repo, revision=revision, local_dir=str(dest),
                      allow_patterns=files, max_workers=3, token=False)
    return {"repo": repo, "revision": revision, "path": str(dest)}


def single(repo: str, remote: str, target: Path) -> dict:
    revision = HfApi(token=False).model_info(repo).sha
    downloaded = Path(hf_hub_download(repo, remote, revision=revision,
                      local_dir=str(MODELS / ".downloads" / repo.replace("/", "--")), token=False))
    target.parent.mkdir(parents=True, exist_ok=True)
    if not target.exists():
        os.link(downloaded, target)
    return {"repo": repo, "revision": revision, "path": str(target)}


def w2v() -> dict:
    cache = Path.home() / ".cache/huggingface/hub/models--facebook--w2v-bert-2.0"
    ref = cache / "refs/main"
    if ref.is_file():
        revision = ref.read_text().strip()
        candidate = cache / "snapshots" / revision
        weights = list(candidate.glob("*.safetensors")) + list(candidate.glob("pytorch_model*.bin"))
        if (candidate / "config.json").is_file() and any(p.stat().st_size > 100_000_000 for p in weights):
            print("Reusing existing read-only w2v-BERT model:", candidate, flush=True)
            return {"repo": "facebook/w2v-bert-2.0", "revision": revision,
                    "path": str(candidate), "reused_cache": True}
    return snapshot("facebook/w2v-bert-2.0", MODELS / "hf_cache/w2v-bert-2.0",
                    ["config.json", "preprocessor_config.json", "model.safetensors"])


def main():
    MODELS.mkdir(parents=True, exist_ok=True)
    with ThreadPoolExecutor(max_workers=4) as pool:
        futures = {
            "core": pool.submit(snapshot, "IndexTeam/IndexTTS-2", MODELS, CORE),
            "semantic_codec": pool.submit(single, "amphion/MaskGCT", "semantic_codec/model.safetensors", MODELS / "hf_cache/semantic_codec_model.safetensors"),
            "campplus": pool.submit(single, "funasr/campplus", "campplus_cn_common.bin", MODELS / "hf_cache/campplus_cn_common.bin"),
            "bigvgan": pool.submit(snapshot, "nvidia/bigvgan_v2_22khz_80band_256x", MODELS / "hf_cache/bigvgan", ["config.json", "bigvgan_generator.pt"]),
            "w2v_bert": pool.submit(w2v),
        }
        manifest = {}
        for name, future in futures.items():
            manifest[name] = future.result()
            print("Ready:", name, flush=True)
    (MODELS / "download-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print("All pretrained models ready.", flush=True)


if __name__ == "__main__":
    main()
