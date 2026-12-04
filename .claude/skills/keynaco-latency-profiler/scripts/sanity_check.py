#!/usr/bin/env python3
"""keynaco のログ・データに「ありえん値」が出とらんか点検する。

速度の集計（analyze.py）とは別に、数字の大小ではなく「起きてはいけない状態」を拾う。
どれも実際に長く気づかれなかった不具合から作った点検:

- 左文脈が同じ文を 2 回並べている（2026-11 から 1 か月、fetch の 7 割で発生）
- AzooKey の学習が止まっている（`.pause` が残り 2026-05 から半年停止）
- keynaco が起動時に落ちている（デプロイ中の .app から起動して dyld エラー）

使い方:
  python3 sanity_check.py                 # 直近 24 時間
  python3 sanity_check.py --since 7d
  python3 sanity_check.py --from 2026-12-04T00:00 --to 2026-12-04T02:30

異常があれば終了コード 1。
"""
import argparse
import datetime as dt
import json
import pathlib
import re
import sys

DATA = pathlib.Path.home() / "Library/Application Support/keynaco"
CRASH_DIR = pathlib.Path.home() / "Library/Logs/DiagnosticReports"


def parse_window(args):
    now = dt.datetime.now(dt.timezone.utc)
    if args.from_:
        start = dt.datetime.fromisoformat(args.from_).replace(tzinfo=dt.timezone.utc)
    else:
        m = re.fullmatch(r"(\d+)([mhd])", args.since)
        if not m:
            sys.exit(f"--since は 30m / 24h / 7d の形: {args.since}")
        n, unit = int(m.group(1)), m.group(2)
        start = now - dt.timedelta(**{"m": {"minutes": n}, "h": {"hours": n}, "d": {"days": n}}[unit])
    end = dt.datetime.fromisoformat(args.to).replace(tzinfo=dt.timezone.utc) if args.to else now
    return start, end


def in_window(ts_iso, start, end):
    t = dt.datetime.fromisoformat(ts_iso.replace("Z", "+00:00"))
    return start <= t <= end


def is_doubled(text):
    """前半と後半が同じ文（「ああああ」のような 1 文字の繰り返しは本物の入力なので除く）。"""
    if len(text) < 4 or len(text) % 2:
        return False
    half = len(text) // 2
    return text[:half] == text[half:] and len(set(text)) > 1


def check_doubled_left_context(start, end):
    path = DATA / "fetch_log.jsonl"
    if not path.exists():
        return [], "fetch_log.jsonl が無い"
    total, doubled = 0, []
    for line in path.open():
        try:
            row = json.loads(line)
        except json.JSONDecodeError:
            continue
        ctx = row.get("left_context")
        if not ctx or not in_window(row["ts_iso"], start, end):
            continue
        total += 1
        if is_doubled(ctx):
            doubled.append(ctx)
    summary = f"左文脈あり {total} 件中 {len(doubled)} 件が同じ文の 2 回並び"
    problems = [f"{summary}（例: {doubled[0]!r}）"] if doubled else []
    return problems, summary


def check_learning_memory():
    problems = []
    if (DATA / ".pause").exists():
        problems.append("`.pause` が残っとる: AzooKey の学習が止まっとる（`.2` ファイルが無ければ自然には再開しない）")
    if not list(DATA.glob("memory*.loudstxt3")):
        problems.append("学習ファイル memory*.loudstxt3 が無い: 学習が一度も書かれとらんか、消されとる")
    summary = "学習: " + ("異常あり" if problems else "`.pause` 無し・学習ファイルあり")
    return problems, summary


def check_crashes(start, end):
    problems = []
    for f in sorted(CRASH_DIR.glob("keynaco-*.ips")):
        try:
            header_line, body_text = f.read_text().split("\n", 1)
            header, body = json.loads(header_line), json.loads(body_text)
        except (ValueError, OSError):
            continue
        stamp = header.get("timestamp", "")  # 例: 2026-12-03 17:29:43.00 +0900
        try:
            t = dt.datetime.strptime(stamp, "%Y-%m-%d %H:%M:%S.%f %z")
        except ValueError:
            continue
        if not (start <= t <= end):
            continue
        term = body.get("termination") or {}
        reason = "; ".join(term.get("reasons", [])[:1]) or body.get("exception", {}).get("type", "?")
        problems.append(f"{f.name}: {reason[:160]}")
    summary = f"クラッシュ: {len(problems)} 件"
    return problems, summary


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--since", default="24h")
    p.add_argument("--from", dest="from_")
    p.add_argument("--to")
    args = p.parse_args()
    start, end = parse_window(args)
    print(f"期間: {start:%Y-%m-%d %H:%M} 〜 {end:%Y-%m-%d %H:%M} (UTC)")

    checks = [
        check_doubled_left_context(start, end),
        check_learning_memory(),
        check_crashes(start, end),
    ]
    anomalies = []
    for problems, summary in checks:
        print(("✗ " if problems else "✓ ") + summary)
        anomalies += problems
    for a in anomalies:
        print("  - " + a)
    sys.exit(1 if anomalies else 0)


if __name__ == "__main__":
    main()
