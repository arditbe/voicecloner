#!/bin/zsh
set -euo pipefail
APP_DIR="${0:A:h}"
cd "$APP_DIR"
PYTHON="/opt/homebrew/bin/python3.11"
INDEX_COMMIT="d9e41aac89fd00b3d71497fddb287b7f24613712"
if [[ ! -x "$PYTHON" ]]; then
  print -u2 'Python 3.11 is required. Install it with: brew install python@3.11'
  exit 1
fi
if ! command -v ffmpeg >/dev/null; then
  print -u2 'FFmpeg is required. Install it with: brew install ffmpeg'
  exit 1
fi
mkdir -p .cache vendor outputs
export UV_CACHE_DIR="$APP_DIR/.cache/uv"
export PIP_CACHE_DIR="$APP_DIR/.cache/pip"
export UV_PYTHON_DOWNLOADS=never
export PIP_DISABLE_PIP_VERSION_CHECK=1
export PYTHONUNBUFFERED=1
export PYTHONPYCACHEPREFIX="$APP_DIR/.cache/pycache"
if [[ ! -x .bootstrap/bin/python ]]; then
  "$PYTHON" -m venv .bootstrap
fi
if [[ ! -x .bootstrap/bin/uv ]]; then
  .bootstrap/bin/python -m pip install uv==0.13.9
fi
if [[ ! -d vendor/index-tts/.git ]]; then
  git clone --filter=blob:none https://github.com/index-tts/index-tts.git vendor/index-tts
fi
if [[ "$(git -C vendor/index-tts rev-parse HEAD)" != "$INDEX_COMMIT" ]]; then
  git -C vendor/index-tts fetch --depth 1 origin "$INDEX_COMMIT"
  git -C vendor/index-tts checkout --detach "$INDEX_COMMIT"
fi
(cd vendor/index-tts; "$APP_DIR/.bootstrap/bin/uv" sync --frozen --python "$PYTHON" --extra webui --no-dev)
.bootstrap/bin/uv pip install --python .bootstrap/bin/python huggingface_hub==0.36.0
.bootstrap/bin/python setup_models.py
print 'Models downloaded. Next: ./setup_mlx.sh'
