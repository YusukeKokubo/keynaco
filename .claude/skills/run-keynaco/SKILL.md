---
name: run-keynaco
description: |
  keynaco をビルドしてインストールし、動作確認する。
  「run」「start」「build」「動作確認」「smoke test」「スクリーンショット」と言ったとき、
  またはコード変更後に実際に動くか確認したいときに使う。
---

# keynaco の起動と動作確認

keynaco は macOS の IME（Input Method Editor）。通常のアプリと異なりシステムに登録して動く。
動作確認は `scripts/with_sandbox.sh` で行う。普段使いの IME とは別のプロセスを、別の Bundle ID・別のデータ置き場で起動するため、インストールも入力ソースの切り替えも要らない。

## 動作確認（agent path）

smoke test スクリプトで基本動作を確認する:

```bash
./scripts/with_sandbox.sh python3 .claude/skills/run-keynaco/smoke.py
```

確認内容:
1. デバッグソケット接続（`$TMPDIR/keynaco-debug.sock`）
2. バイナリが HEAD と一致しているか（stale チェック）
3. 基本変換:「kanzi」→ スペースで候補表示 → 「かんじ」が composedHiragana に入るか
4. Enter 確定で `inserted` が空でないか
5. Space で候補窓: 組成中に Space → `candidateVisible=true` かつ候補非空

```
commit: 76a5fa7 (HEAD 一致)
OK: 全 smoke test 通過
```

詳細な IME 動作調査は `keynaco-ime-sandbox` スキルを使う。

## デバッグソケットの直接操作

次のようなスクリプトを `./scripts/with_sandbox.sh python3 <script>` で実行する。

```python
import socket, json, os

SOCKET_PATH = os.path.join(os.environ.get("TMPDIR", "/tmp"), "keynaco-debug.sock")
sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
sock.connect(SOCKET_PATH)
buf = b""

def send(cmd):
    global buf
    sock.sendall((json.dumps(cmd, ensure_ascii=False) + "\n").encode())
    while b"\n" not in buf:
        buf += sock.recv(4096)
    line, buf = buf.split(b"\n", 1)
    return json.loads(line)

send({"reset": True})
r = send({"type_string": "kanzi", "then": "space", "fields": ["candidates"]})
print(r["candidates"][:5])
```

## テスト実行

コアロジック（`KeynacoCore` SPM パッケージ）:
```bash
cd Core && swift test
```

アプリ全体:
```bash
xcodebuild test -scheme keynaco -destination "platform=macOS"
```

## Gotchas

**入力欄は模擬**  
sandbox は IMK を通らないため、アプリごとの違い（Chrome や Electron での marked text の扱い等）は確かめられない。

**候補1位は文脈・履歴によって変わる**  
smoke test では特定の候補を1位と決め打ちしない。

**`spctl -a` で "rejected" になるのは正常**  
Development 署名のため Gatekeeper は拒否するが、動作に問題はない。
