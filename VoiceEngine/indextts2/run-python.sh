#!/bin/zsh
set -euo pipefail
APP_DIR="${0:A:h}"
cd "$APP_DIR"
SCRIPT="$1"
shift
BACKEND="${ALTER_BACKEND:-auto}"
for (( i=1; i <= $#; i++ )); do
  case "${argv[i]}" in
    --backend) BACKEND="${argv[i+1]}" ;;
    --backend=*) BACKEND="${argv[i]#*=}" ;;
  esac
done
if [[ "$BACKEND" == auto ]]; then
  if [[ -f data/speaker-cache-mlx/manifest.json ]]; then BACKEND=mlx; else BACKEND=torch; fi
fi
if [[ "$BACKEND" == mlx ]]; then
  PYTHON="$APP_DIR/vendor/mlx-indextts2/.venv/bin/python"
else
  PYTHON="$APP_DIR/vendor/index-tts/.venv/bin/python"
fi
if [[ ! -x "$PYTHON" ]]; then
  print -u2 "The $BACKEND environment is missing. Run ./setup.sh, then ./setup_mlx.sh."
  exit 1
fi
export ALTER_BACKEND="$BACKEND"
export PYTHONUNBUFFERED=1
export PYTHONPYCACHEPREFIX="$APP_DIR/.cache/pycache"
export PYTORCH_ENABLE_MPS_FALLBACK=1
exec "$PYTHON" "$APP_DIR/$SCRIPT" "$@"
