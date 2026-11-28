#!/bin/zsh
# ALTER voice engine → http://127.0.0.1:7863 (started automatically by the app, the terminal and the web launcher)
set -euo pipefail
export ALTER_BACKEND=mlx
exec "${0:A:h}/run-python.sh" cloner_server.py "$@"
