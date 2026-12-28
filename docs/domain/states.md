# keynaco 状態遷移

状態の定義と遷移条件のみ。各状態のキー動作詳細は `InputHandler+*.swift` と対応するテスト（`Tests/InputHandler*.swift`）が正本。

## 状態一覧

| 状態 | 条件 |
|------|------|
| **ASCII** | `isAsciiMode = true` |
| **待機** | `isAsciiMode = false`、組成空、特殊モードなし |
| **組成中** | `composedHiragana` または `pendingRomaji` が非空 |
| **候補サジェスト中** | 組成中 + 候補窓表示 + `isExplicitlySelected = false`（`.passive`） |
| **候補選択中** | 組成中 + `isExplicitlySelected = true`（`.explicit`。↑↓ / Tab / Space リビルド後）|
| **括弧モード** | `CandidateSession.isBracketMode`（`InputHandler.candidateSession`。組成空で `[`/`(`/`!`/`?`/`/`/`.`/`,` 等の記号キーを入力） |
| **続きモード** | `CandidateSession.isContinuationMode`（組成空。確定直後に、その語の続きを候補窓に出す。Tab・↓ で選ぶまでは marked text に出さず、どの行も選択中にしない） |

## 状態遷移図

```mermaid
stateDiagram-v2
    [*] --> 待機

    待機 --> ASCII : 英数キー (102)
    ASCII --> 待機 : かなキー (104)

    待機 --> 組成中 : かな系キー入力
    組成中 --> 組成中 : かな系キー入力（蓄積）
    組成中 --> 待機 : Enter（確定）
    組成中 --> 待機 : Escape（クリア）
    組成中 --> ASCII : 英数キー（確定してから遷移）

    組成中 --> 候補サジェスト中 : 打鍵中サジェスト（`.whileTyping`）
    候補サジェスト中 --> 候補サジェスト中 : 打鍵継続
    候補サジェスト中 --> 候補選択中 : Space / ↑↓（explicit 開始）
    候補サジェスト中 --> 待機 : Enter / Escape

    組成中 --> 候補選択中 : Space（候補非表示時）/ ↑↓
    候補選択中 --> 候補選択中 : ↑↓ キー（移動）
    候補選択中 --> 待機 : Enter（選択候補を確定）
    候補選択中 --> 候補選択中 : Space（次候補。`isExplicitlySelected=true` のみ）
    候補選択中 --> 待機 : →（組成テキストをひらがなのまま確定）
    候補選択中 --> 待機 : Escape（クリア。再変換中は元の語に戻す）
    待機 --> 候補選択中 : Control+Shift+R（カーソル左の、最近確定した語を再変換）

    待機 --> 括弧モード : 記号キー（`[`/`(`/`!`/`?`/`/`/`.`/`,` 等）
    括弧モード --> 括弧モード : ↑↓ / Space / Tab（候補移動）
    括弧モード --> 待機 : Enter（選択候補を確定）
    括弧モード --> 待機 : Escape / Backspace（キャンセル）
    括弧モード --> 組成中 : その他キー（選択候補を確定してから通常入力）

    組成中 --> 続きモード : Enter / F6-F10（続きがある語の確定）
    続きモード --> 続きモード : Tab / ↓（続きを選ぶ。選んだあとは ↑↓ / Tab で移動）
    続きモード --> 待機 : Tab / ↓ 以外（選んでいなければ続きを消し、続きが無いときと同じ処理）
    続きモード --> 待機 : Enter（選んだ続きを確定）
    続きモード --> 待機 : Escape / Backspace（選んだ続きを消す）
    続きモード --> 組成中 : かな系キー入力（選んだ続きは確定してから通常入力）
    続きモード --> 括弧モード : 記号キー（選んだ続きは確定してから）
```

**Space の補足**: 候補窓表示中でも `isExplicitlySelected=false`（`.passive`）なら Space は次候補ではなく explicit リビルド。↑↓ / Tab で explicit 移行後の Space のみ次候補。

## キー処理パイプライン（候補・marked text）

`InputEngine.keyDown` が `InputController` / sandbox / benchmark 共通の唯一の keyDown 経路。左文脈の解決 → `handle()` → 非同期 fetch の世代判定 → 候補 apply と marked text 同期 → IMK キャッシュ更新 → 候補ウィンドウ描画 → debounce 付き fetch 予約までを 1 か所で行い、AzooKey の非同期結果も同じ engine が `candidateSession` に適用する。ホストが差し込むのは `InputEngine.Environment` の 3 点（左文脈の取り方・IMK surrounding・候補ウィンドウ描画）だけ。

`InputHandler` はキー → `CandidateAction` を返し、セッション・divergence ログは `KeyDownResult` で呼び出し側に渡る。

```mermaid
flowchart LR
    KD[keyDown] --> LC[Environment.resolveLeftContext]
    LC --> H[InputHandler.handle]
    H --> ST[scheduler.settleKeyDown]
    ST --> ACA[applyCandidateAction]
    ACA --> MT[syncMarkedText]
    MT --> IMK[IMK client]
    ACA --> CW[Environment.renderCandidates]
    CW --> SC[scheduler.schedule]
    SC -. 非同期到着 .-> AR[AsyncCandidateArrival]
    AR --> CW
```

## キー分岐モード（`KeyDispatchMode`）

`KeyDispatch.route` が使う操作モードの簡略版。上記「状態一覧」の粗いグルーピングに対応するが、候補サジェスト中（`.passive`）と候補選択中（`.explicit`）はどちらも `.candidatePanel`。明示選択の有無は `CandidateContext` 側で扱う。

| `KeyDispatchMode` | 導出条件（`KeyDispatchInput.make`） |
|-------------------|-----------------------------------|
| `.bracket` | `CandidateSession.isBracketMode` |
| `.ascii` | `isAsciiMode` |
| `.candidatePanel` | 候補窓表示中（`candidateVisible`） |
| `.composing` | 組成中（読み or pending ローマ字が非空）かつ上記以外 |
| `.idle` | 待機 |

## 主要な語彙と対応するコード概念

| 用語 | コード上の名前 | 意味 |
|------|--------------|------|
| 読み全体 | `CompositionState.composingText` | `composedHiragana + pendingRomaji`。ユーザーが打っている途中の読み。マークドテキストの表示にも使う |
| 確定テキスト | `CompositionState.finalizedText` | Enter 確定時に送出するテキスト。pending "n" は "ん" に強制変換 |
| ひらがな部分 | `CompositionState.composedHiragana` | ローマ字変換済み部分。AzooKey へ渡す読みはこちら |
| 未確定ローマ字 | `CompositionState.pendingRomaji` | まだひらがなに変換されていないローマ字（例: `k`・`sh` 途中） |
| 候補フェーズ | `CandidatePanelInteraction` | `isVisible × isExplicitlySelected` から導出される3状態（`.hidden` / `.passive` / `.explicit`）。パネルの表示有無と操作種別を一元化する |
| 行セクション | `CandidateRowSection` | 候補行の UI 区分（`.fixed` / `.history` / `.dictionary`）。`ScoredCandidate.Source`（`CandidateRow.source`）から導出。Shift+Delete 可否と区切り線描画の基準 |
| 構築トリガー | `CandidateListTrigger` | `buildCandidateList(for:azooKey:)` の呼び出し起因（`.whileTyping` / `.explicit`）。候補フェーズとは別概念 |
| キー分岐モード | `KeyDispatchMode` | `KeyDispatch.route` の分岐用。`.passive` / `.explicit` はどちらも `.candidatePanel` |
| 候補先行表示 | `AzooKeyCachePeek` | AzooKey の非同期変換結果が届く前に、直前のキャッシュ（完全一致 or 短い読みの prefix）を暫定候補として即時表示する仕組み。完全一致ヒット時は非同期リクエストを省略する |
| 候補ランキング | `azooKeyApiOrder` | Zenzai（zenz-v3）が推論した候補の並び順。AzooKey が候補テキストを生成し、Zenzai がその順位を決める。keynaco 側では `CandidateScoreBuilder` が AzooKey rank スコアと exact 履歴の Zenzai tie-break に使う |

## 候補フェーズの詳細

`CandidatePanelInteraction` は `CandidateSession.panelInteraction` プロパティで導出する。

| フェーズ | `isVisible` | `isExplicitlySelected` | 文字キーの挙動 |
|----------|-------------|------------------------|--------------|
| `.hidden` | false | false | 通常入力 |
| `.passive` | true | false | 通常入力（サジェスト表示のみ） |
| `.explicit` | true | true | 先に選択候補を確定してから入力 |

`.passive` に遷移するのは `.whileTyping` トリガーの `buildCandidateList` 経由のみ。Space（候補非表示時）・↑↓ は `.explicit` で開始する。候補窓が `.passive` のまま表示中に Space を押すと explicit リビルド（次候補ではない）。

## 候補リストのセクション構造

候補列は `CandidateScoreBuilder` のスコア降順で flatten される。各行の `ScoredCandidate.Source`（`CandidateRow.source`）が正本。

| 行セクション | 判定（`CandidateRowMetadata.section(for:)`） | Shift+Delete |
|-------------|---------------------------------------------|-------------|
| `.fixed` | `hiraganaBuiltin` / `hiraganaPreferred` | 不可 |
| `.history` | `historyExact` / `historyPrefix` | 可 |
| `.dictionary` | 上記以外（`userDict`・`azooKey`・`number`・`dateTime`・`continuation` 等） | 不可 |

スコアの概略（詳細は `CandidateScoreBuilder` の `///`）:

| source | スコア目安 |
|--------|-----------|
| ユーザー辞書 exact | 50 |
| ユーザー辞書 prefix（読みの途中で出す登録語） | スコアで並べない。打鍵中は 2 行目以降、Space では末尾 |
| ひらがな builtin bonus | 80 |
| ひらがな preferred bonus | 100 |
| 履歴（DB スコア + 表示 floor） | DB 値、最低 AzooKey rank 0 超 |
| AzooKey rank *n* | `10 / (1 + n)` |
| 数値 / 日時 | 5 |

`fixedEnd` は先頭から連続する hiragana preferred 行数（Zenzai プロモート診断用）。sandbox / Debug JSON では `candidateEntries[].section` を見る。

## 注意点

- **`isAsciiMode` はインスタンス**: `InputHandler` ごとに保持。アプリ切替後も同一 `handler` インスタンスならモードを維持
- **キー動作詳細**: 各状態の細かいキー動作（Backspace の挙動・候補選択中の `.` `,` での組成追加など）は `InputHandler+*.swift` および対応テストを参照。ここに書くと drift する
