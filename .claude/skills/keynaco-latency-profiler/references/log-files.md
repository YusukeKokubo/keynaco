# in-process 計測ログの一覧

Instruments によるプロファイリングは IME では実用的でない（UI にフォーカスが奪われ自然な打鍵ができない）。in-process 記録が唯一の実用手段で、Claude Code からそのまま読んで分析できる。

いずれも `~/Library/Application Support/keynaco/` 配下。

| ログ | 内容 |
|------|------|
| `latency_log.jsonl` | 変換レイテンシ・キャッシュヒット率（セッション単位）。このスキルの主な分析対象 |
| `input_log.jsonl` | 確定ごとの入力品質（`key_count`・`bs_count`・`composition_ms`・`was_explicit`）。バッファ 10 件 or `deactivateServer` でフラッシュ |
| `divergence_log.jsonl` | Zenzai が推した Z1 と実確定が食い違ったケースだけ 1 行記録。`was_explicit=false` なら自動表示中の素通り事故、`true` なら Z1 精度の改善余地（カタカナ偏向など）。バッファ 10 件 or `deactivateServer` でフラッシュ |
| `continuation_log.jsonl` | 確定直後に出した続きの結末。出すたびに 1 行（`format`・`outcome`・`shown_count`）。打った文字・読み・続きの表記は入れない。集計は `scripts/analyze_continuation.py`。バッファ 10 件 or `deactivateServer` でフラッシュ |
| `reconversion_log.jsonl` | 再変換キー（Control+Shift+R）を押した結末。押すたびに 1 行（`outcome`）。読みと表記は入れない。値の意味は `ReconversionOutcome` の `///`。1 件ごとに書く |

`continuation_log` の `outcome` の値: `accepted`（Tab・↓ で一番上を選んで確定）/ `accepted_other`（2 番目以降を選んで確定）/ `dismissed`（選んだあと Escape・Backspace）/ `typed_match`（選ばずに、続きの読みに合う文字）/ `typed_other`（選ばずに、それ以外の文字・句読点）/ `ignored_enter`（選ばずに Enter）/ `passed_through`（選ばずに、ほかのキー）/ `focus_lost`（選ばないままフォーカス移動）。`typed_*` は最初のかなが決まるか組成が終わった時点で記録する。`format` が無い行は、確定した瞬間に先頭を選択済みで出していた版（2026-12-22）のもので、結末の意味が違うので混ぜて数えない。

バッファのフラッシュ条件があるため、直近の打鍵が反映されとらんことがある。サンプル数が足りんときは `deactivateServer` を経由させる（入力ソースを切り替える）か、しばらく打ってから読み直す。
