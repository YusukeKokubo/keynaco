keynaco をビルドしてインストールする。

引数: $ARGUMENTS

- 引数なし → **Release**（普段使い。最適化あり・デバッグソケットなし）
- `debug` → **Debug**（`/keynaco-ime-sandbox`・`scripts/test_*_sandbox.sh`・`debug_ime.py` を使うとき。検証が終わったら引数なしで Release に戻す）

Debug ビルドはデバッグソケット・IME Sandbox・毎キーのスナップショット通知が常駐し、普段使いで起動しっぱなしにすると劣化しうる（`IMESandboxWindow` のイベント蓄積で 150ms/key 超になった実績あり）。latency/input/fetch/divergence ログは Release でも記録される。

## 手順

```bash
./scripts/deploy.sh          # 引数なし
./scripts/deploy.sh debug    # debug
```

最後に `installed Release (<commit>), pid <pid>` が出れば完了。ビルドエラーがあれば修正して再実行する。

インストール（再署名・コピー・プロセス再起動）は scheme の post-action が行い、`KEYNACO_INSTALL=YES` を渡したビルドでだけ動く。素の `xcodebuild build` / `xcodebuild test` は普段使いの IME に触らない。

## 注意

- **シェルから `/Library/Input Methods/keynaco.app` へ直接 `cp` しない**。`Operation not permitted` で途中まで消えた壊れた .app が残る。コピーは xcodebuild の post-action の中でだけ通る
- ACL が無いと `scripts/deploy.sh` は止まる。表示される `sudo chmod +a ...` をユーザーに別ターミナルで一度だけ実行してもらう（`-R` は付けない。既存 Apple 製 IME の内部バイナリへの変更が Operation not permitted で失敗する）
- `project.yml` は存在しない（`xcodegen` は不要）。`keynaco.xcodeproj` を直接使用する
- 初回インストール後はログアウト→ログインが必要（TIS キャッシュ更新のため）
- インストールで IME プロセスが入れ替わると、Slack など一部のアプリは古い IME への接続を握ったまま入力を受け付けなくなることがある。そのアプリを再起動すれば戻る（keynaco の不具合ではない。2026-12-03 に Slack で発生）
