#!/usr/bin/env python3
"""continuation_log.jsonl（確定直後の続き）の結末ごとの件数と割合を出す。

使い方:
  python3 scripts/analyze_continuation.py            # 全期間
  python3 scripts/analyze_continuation.py --days 7   # 直近 7 日
  python3 scripts/analyze_continuation.py --file <path>
"""
import argparse
import json
import pathlib
import time
from collections import Counter

LOG = pathlib.Path.home() / "Library/Application Support/keynaco/continuation_log.jsonl"
LABELS = {
    "accepted": "一番上を Enter で確定",
    "accepted_other": "選び直して確定",
    "dismissed": "Escape・Backspace で消した",
    "typed_match": "続きの読みを打った",
    "typed_other": "別の文字・句読点を打った",
    "passed_through": "Shift+Enter・Space・Cmd 系など",
    "focus_lost": "フォーカス移動",
}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--days", type=float)
    parser.add_argument("--file", type=pathlib.Path, default=LOG)
    args = parser.parse_args()
    if not args.file.exists():
        print(f"ログがまだ無い: {args.file}")
        return
    since = (time.time() - args.days * 86400) * 1000 if args.days else 0
    records = [json.loads(line) for line in args.file.read_text().splitlines() if line.strip()]
    counts = Counter(r["outcome"] for r in records if r["ts"] >= since)
    total = sum(counts.values())
    print(f"続きを出した回数: {total}")
    for outcome in [*LABELS, *sorted(counts.keys() - LABELS.keys())]:
        n = counts[outcome]
        print(f"  {outcome:<15} {n:>5}  {n / total if total else 0:>6.1%}  {LABELS.get(outcome, '')}")


if __name__ == "__main__":
    main()
