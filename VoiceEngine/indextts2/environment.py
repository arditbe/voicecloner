"""Project-local caches and an inference-time loopback-only network guard."""
from __future__ import annotations

import ipaddress
import os
import socket
from pathlib import Path

ROOT = Path(__file__).resolve().parent


def configure(offline: bool = True):
    paths = {
        "HF_HOME": ROOT / ".cache/huggingface",
        "TORCH_HOME": ROOT / ".cache/torch",
        "XDG_CACHE_HOME": ROOT / ".cache",
        "MPLCONFIGDIR": ROOT / ".cache/matplotlib",
        "NUMBA_CACHE_DIR": ROOT / ".cache/numba",
        "NLTK_DATA": ROOT / ".cache/nltk_data",
        "GRADIO_TEMP_DIR": ROOT / "data/gradio-temp",
    }
    for key, path in paths.items():
        path.mkdir(parents=True, exist_ok=True)
        os.environ[key] = str(path)
    os.environ.update(GRADIO_ANALYTICS_ENABLED="False", HF_HUB_DISABLE_TELEMETRY="1",
                      HF_HUB_DISABLE_IMPLICIT_TOKEN="1", DO_NOT_TRACK="1",
                      PYTORCH_ENABLE_MPS_FALLBACK="1", TOKENIZERS_PARALLELISM="false")
    if offline:
        os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1")


def block_outbound_connections():
    """Keep localhost HTTP working and reject Python IPv4/IPv6 remote connects."""
    original_connect = socket.socket.connect
    original_connect_ex = socket.socket.connect_ex

    def check(sock, address):
        if sock.family not in (socket.AF_INET, socket.AF_INET6):
            return
        host = address[0]
        allowed = host == "localhost"
        try:
            allowed = allowed or ipaddress.ip_address(host).is_loopback
        except ValueError:
            pass
        if not allowed:
            raise PermissionError("Remote connections are disabled during inference. Run setup separately for missing assets.")

    def connect(sock, address):
        check(sock, address)
        return original_connect(sock, address)

    def connect_ex(sock, address):
        check(sock, address)
        return original_connect_ex(sock, address)

    socket.socket.connect = connect
    socket.socket.connect_ex = connect_ex
