#!/usr/bin/env python3
"""候補サジェスト整理後のデバッグソケット回帰（passive/explicit Space・機能語 dismiss）。

前提: Debug ビルドの keynaco が起動し、$TMPDIR/keynaco-debug.sock で待ち受けていること。

  ./scripts/test_candidate_cleanup_sandbox.sh
"""
from __future__ import annotations

import json
import socket
import sys

from sandbox_client import SOCKET_PATH, die, preflight, send, verify_build


CANDIDATE_CLEANUP_SUITE: dict = {
    "before_each": [{"reset": True}],
    "test_suite": [
        {
            "name": "builtin-no-visible-whileTyping",
            "cmds": [{"type_string": "no"}],
            "assert_not": {"candidateVisible": True},
        },
        {
            "name": "builtin-ha-enter-hiragana",
            "cmds": [{"type_string": "ha"}, {"key": "enter"}],
            "assert_contains": {"inserted": "は"},
        },
        {
            "name": "space-from-hidden-starts-explicit",
            "cmds": [{"type_string": "kanzi"}, {"key": "space"}],
            "assert": {"candidateVisible": True, "isExplicitlySelected": True},
        },
        {
            "name": "passive-space-rebuilds-explicit",
            "cmds": [
                {"type_string": "ai"},
                {"wait_azoo_key": {"timeoutMs": 3000}},
                {"key": "space"},
            ],
            "assert": {"isExplicitlySelected": True, "selectedRow": 0},
        },
        {
            "name": "explicit-second-space-advances-row",
            "cmds": [
                {"type_string": "kanzi"},
                {"key": "space"},
                {"key": "space"},
            ],
            "assert": {"selectedRow": 1, "isExplicitlySelected": True},
        },
    ],
}


def print_results(suite: dict) -> int:
    summary = suite.get("summary", {})
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    print()
    failed = 0
    for scenario in suite.get("results", []):
        ok = scenario.get("ok", False)
        name = scenario.get("name", "?")
        mark = "PASS" if ok else "FAIL"
        print(f"[{mark}] {name}")
        if not ok:
            failed += 1
            for line in scenario.get("compactFailures", []):
                print(f"       {line}")
            state = scenario.get("lastState") or {}
            print(
                f"       candidateVisible={state.get('candidateVisible')!r} "
                f"isExplicitlySelected={state.get('isExplicitlySelected')!r} "
                f"selectedRow={state.get('selectedRow')!r}"
            )
    total = summary.get("total", 0)
    passed = summary.get("passed", 0)
    print(f"\nCandidate cleanup sandbox suite: {passed}/{total} passed")
    return failed


def main() -> None:
    head = preflight()
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        sock.connect(SOCKET_PATH)
    except ConnectionRefusedError:
        die("ERROR: connection refused — keynaco debug socket not listening")

    buf = bytearray()
    verify_build(head, send(sock, buf, {"state": True}))
    failed = print_results(send(sock, buf, CANDIDATE_CLEANUP_SUITE))
    sock.close()

    if failed:
        print(f"\nFAILED: {failed} scenario(s)")
        raise SystemExit(1)
    print("\nOK: candidate cleanup sandbox regression passed")


if __name__ == "__main__":
    main()
