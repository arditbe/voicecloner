"""Convert existing IndexTTS2 weights and cache local references. No training."""
import json
import subprocess
from pathlib import Path

from environment import ROOT, configure, block_outbound_connections

configure()
block_outbound_connections()

from local_hf import configure_local_hub


def main():
    manifest = configure_local_hub()
    output = ROOT / "models-mlx-8bit"
    required = ["gpt.safetensors", "s2mel.safetensors", "bigvgan.safetensors", "vq2emb.safetensors", "config.json", "config.yaml", "tokenizer.model"]
    if not all((output / name).is_file() for name in required):
        from mlx_indextts.convert_v2 import convert_model
        convert_model(ROOT / "models", output, quantize_bits=8)
    from mlx_indextts import IndexTTSv2
    import mlx.core as mx
    mx.set_default_device(mx.gpu)
    model = IndexTTSv2(str(output), device="mps")
    cache_dir = ROOT / "data/speaker-cache-mlx"
    cache_dir.mkdir(parents=True, exist_ok=True)
    refs = json.loads((ROOT / "data/references/manifest.json").read_text())
    record = {"model_revision": manifest["core"]["revision"], "quantization_bits": 8,
              "backend_revision": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT / "vendor/mlx-indextts2", text=True).strip(),
              "references": {}}
    previous = cache_dir / "manifest.json"
    old = json.loads(previous.read_text()) if previous.is_file() else {}
    for entry in refs:
        target = cache_dir / (entry["id"] + ".npz")
        cached = old.get("references", {}).get(entry["id"], {})
        if (not target.is_file() or cached.get("prepared_sha256") != entry["prepared_sha256"]
                or old.get("model_revision") != record["model_revision"]
                or old.get("backend_revision") != record["backend_revision"]):
            print("Precomputing reference:", entry["id"], flush=True)
            model.save_speaker(str(ROOT / entry["file"]), str(target))
        record["references"][entry["id"]] = {"file": str(target.relative_to(ROOT)),
                                                "prepared_sha256": entry["prepared_sha256"]}
    previous.write_text(json.dumps(record, indent=2) + "\n")
    (output / "local-provenance.json").write_text(json.dumps({k: v for k, v in record.items() if k != "references"}, indent=2) + "\n")
    print("MLX weights and all six speaker/emotion caches are ready.", flush=True)


if __name__ == "__main__":
    main()
