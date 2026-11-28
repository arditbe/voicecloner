"""Route the MLX port's auxiliary-model lookups to already downloaded files."""
import json
import os
from pathlib import Path

from environment import ROOT


def configure_local_hub():
    manifest = json.loads((ROOT / "models/download-manifest.json").read_text())
    os.environ["INDEXTTS_W2V_BERT_DIR"] = manifest["w2v_bert"]["path"]
    routes = {
        ("amphion/MaskGCT", "semantic_codec/model.safetensors"): manifest["semantic_codec"]["path"],
        ("funasr/campplus", "campplus_cn_common.bin"): manifest["campplus"]["path"],
        ("nvidia/bigvgan_v2_22khz_80band_256x", "bigvgan_generator.pt"):
            str(Path(manifest["bigvgan"]["path"]) / "bigvgan_generator.pt"),
    }
    import huggingface_hub
    original = huggingface_hub.hf_hub_download

    def local_download(repo_id, filename, *args, **kwargs):
        key = (repo_id, filename)
        if key in routes:
            path = Path(routes[key])
            if not path.is_file():
                raise FileNotFoundError(f"Missing local model: {path}")
            return str(path)
        kwargs["local_files_only"] = True
        return original(repo_id, filename, *args, **kwargs)

    huggingface_hub.hf_hub_download = local_download
    return manifest
