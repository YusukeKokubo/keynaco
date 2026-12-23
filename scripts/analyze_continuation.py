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
# 確定した瞬間に先頭を選択済みで出していた版の行には format が無い。結末の意味が違うので数えない。
FORMAT = 2
LABELS = {
    "accepted": "一番上を選んで確定",
    "accepted_other": "2 番目以降を選んで確定",
    "dismissed": "選んだあとに取り消し",
    "typed_match": "選ばずに、続きの読みを打った",
    "typed_other": "選ばずに、別の文字・句読点を打った",
    "ignored_enter": "選ばずに Enter",
    "passed_through": "選ばずに、ほかのキー",
    "focus_lost": "選ばないままフォーカス移動",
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
    records = [r for r in records if r["ts"] >= since]
    current = [r for r in records if r.get("format") == FORMAT]
    counts = Counter(r["outcome"] for r in current)
    total = sum(counts.values())
    print(f"続きを出した回数: {total}（前の版の {len(records) - total} 行は除いた）")
    for outcome in [*LABELS, *sorted(counts.keys() - LABELS.keys())]:
        n = counts[outcome]
        print(f"  {outcome:<15} {n:>5}  {n / total if total else 0:>6.1%}  {LABELS.get(outcome, '')}")


if __name__ == "__main__":
    main()
