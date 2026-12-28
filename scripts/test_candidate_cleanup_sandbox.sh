#!/usr/bin/env bash
# 候補サジェスト整理後のデバッグソケット回帰。リポジトリ root から実行。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
exec "$ROOT/scripts/with_sandbox.sh" python3 "$ROOT/scripts/test_candidate_cleanup_sandbox.py" "$@"
