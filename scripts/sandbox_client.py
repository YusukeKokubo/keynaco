"""IME デバッグソケット（`$TMPDIR/keynaco-debug.sock`）回帰スクリプト共通の送受信・前提チェック。"""

from __future__ import annotations

import json
import os
import socket
import subprocess
import sys

SOCKET_PATH = os.path.join(os.environ.get("TMPDIR", "/tmp"), "keynaco-debug.sock")
REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def die(message: str, code: int = 1) -> None:
    print(message, file=sys.stderr)
    raise SystemExit(code)


def send(sock: socket.socket, buf: bytearray, cmd: dict) -> dict:
    sock.sendall((json.dumps(cmd, ensure_ascii=False) + "\n").encode())
    while b"\n" not in buf:
        chunk = sock.recv(65536)
        if not chunk:
            die("ERROR: debug socket closed")
        buf += chunk
    line, rest = buf.split(b"\n", 1)
    buf.clear()
    buf.extend(rest)
    return json.loads(line)


def preflight() -> str:
    """keynaco が起動中か確認し、HEAD の short hash を返す。"""
    if subprocess.run(["pgrep", "-x", "keynaco"], capture_output=True).returncode != 0:
        die(
            "ERROR: keynaco is not running.\n"
            "  Build & install Debug build, then switch input source to keynaco."
        )

    dirty = subprocess.check_output(
        ["git", "status", "--porcelain", "Core/Sources", "keynaco/"],
        cwd=REPO_ROOT,
        text=True,
    ).strip()
    if dirty:
        print("WARNING: uncommitted changes in Core/ or keynaco/ — binary may differ from HEAD")

    return subprocess.check_output(
        ["git", "rev-parse", "--short", "HEAD"], cwd=REPO_ROOT, text=True
    ).strip()


def verify_build(head: str, state: dict) -> None:
    commit = state.get("buildInfo", {}).get("commit", "unknown")
    built_at = state.get("buildInfo", {}).get("builtAt", "?")
    print(f"HEAD={head}  running={commit}  builtAt={built_at}")
    if commit in ("unknown", "") or commit != head:
        die(
            f"ERROR: stale keynaco binary (running={commit}, HEAD={head}).\n"
            "  Run /deploy debug to rebuild (Release builds have no debug socket)."
        )
