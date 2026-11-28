#!/bin/zsh
set -euo pipefail
APP_DIR="${0:A:h}"
cd "$APP_DIR"
MLX_COMMIT="a7666367b8551656a2029ad75f259cb5e4936b3b"
export UV_CACHE_DIR="$APP_DIR/.cache/uv"
export UV_PYTHON_DOWNLOADS=never
export PYTHONUNBUFFERED=1
export PYTHONPYCACHEPREFIX="$APP_DIR/.cache/pycache"
if [[ ! -f models/download-manifest.json ]]; then
  print -u2 'Run ./setup.sh first to finish the official model download.'
  exit 1
fi
if [[ ! -d vendor/mlx-indextts2/.git ]]; then
  git clone --filter=blob:none https://github.com/vanch007/mlx-indextts2.git vendor/mlx-indextts2
fi
if [[ "$(git -C vendor/mlx-indextts2 rev-parse HEAD)" != "$MLX_COMMIT" ]]; then
  git -C vendor/mlx-indextts2 fetch --depth 1 origin "$MLX_COMMIT"
  git -C vendor/mlx-indextts2 checkout --detach "$MLX_COMMIT"
fi
(cd vendor/mlx-indextts2; "$APP_DIR/.bootstrap/bin/uv" sync --frozen --python /opt/homebrew/bin/python3.11 --extra v2 --no-dev)
.bootstrap/bin/uv pip install --python vendor/mlx-indextts2/.venv/bin/python \
  'gradio==5.45.0' 'transformers==4.52.1' 'huggingface_hub==0.36.2'
vendor/mlx-indextts2/.venv/bin/python prepare_mlx.py
print 'MLX setup complete. Start ALTER from the project folder: ./alter (terminal), ./alter-web (browser) or VoiceCloner/build-app.sh --open (Mac app)'
