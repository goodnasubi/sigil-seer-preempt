# sigil-seer-preempt

> **English summary** — A white-hat problem-solving tool where a team of AI agents audits Sigil code from an attacker's viewpoint to find, verify and fix holes before real attackers do. It only ever targets systems under our own control; no hack-back.
>
> Stages 1-5 implemented (scope allowlist and append-only ledger, isolated execution, find-to-PR pipeline, component integration, pre-release verification).
>
> Most documents in this repository are in Japanese. AI agents: start with [llms.txt](llms.txt) for a machine-readable summary (what this is, how to try it, constraints, what to read next). The Japanese text below is authoritative.


AI エージェントのチームが攻撃者の視点で Sigil のコードを先回りして監査し、問題を発見・検証・修正するホワイトハッカー的な問題解決ツール。やられる前に、自分たちのコードの穴を自分たちで見つける。

**対象は自分たちの管理下のシステムだけです。** 他人のシステムには使いません（ハックバックはしません）。範囲の詳細は [docs/concept.md](docs/concept.md) の「範囲」を参照してください。

## 状態

[ADR 0077](https://github.com/goodnasubi/sigil/blob/main/docs/decisions/0077-seer-preempt.md) 決定 6 の段 1〜5 は実装済みで、PR #2・#4・#6・#8・#10 でマージされています。

| 段 | 内容 | 主なファイル |
|---|---|---|
| 1 | 判定と記録の核（許可表・追記専用記録） | `sigil/seer/scope.sigil`・`ledger.sigil` ほか |
| 2 | 隔離実行と試行の上限 | `sigil/seer/isolation.sigil` |
| 3 | 探索 → 再現 → Issue 化 → 修正案 → 別系統レビュー → PR の経路 | `sigil/seer/pipeline.sigil`・`cli.sigil` |
| 4 | 他部品との連携（argus-observe 向けのログ・メトリクス・弱点パターン、orchestra 向けの状態表示） | `sigil/seer/observe.sigil` |
| 5 | 公開前の検証 | `docs/stage5-g3-checklist.md`・`sigil/seertest/verifytest.sigil` |

**次の一歩**: 外部公開の可否（ADR 0020 決定 3 の G3）は所有者の判断待ちです。判断に必要な項目は [docs/stage5-g3-checklist.md](docs/stage5-g3-checklist.md) に整理してあります。ハニーポット・ターピットなど後段の拡張点は、初版に含めておらず、採否も同じ文書にあります。

## 構成

```
sigil/seer/       本体（許可表・記録・隔離・経路・観測・CLI）
sigil/seertest/   段ごとの試験（coretest・isolationtest・pipelinetest・observetest・verifytest）
scripts/          check.sh（検査の入口）、stage3_e2e.sh・stage4_e2e.sh（CLI の通し試験）
docs/             概念と設計方針、段 5 の G3 項目
SIGIL_COMMIT      検査に使う Sigil 処理系のコミット（40 桁）
```

## 試験の実行方法

```
scripts/check.sh
```

`SIGIL_COMMIT` に固定した Sigil のコミットで、次を順に行います。

1. `sigil fmt --check` と `sigil check --root .`（`sigil/` の全ファイル）
2. 段 1〜5 の試験を評価器で実行し、結果が `0` であることを確認
3. 同じ試験をネイティブ出力でも実行し、CLI の通し試験（`scripts/stage3_e2e.sh`・`scripts/stage4_e2e.sh`）を流す

環境変数:

| 変数 | 意味 |
|---|---|
| `SIGIL_SRC` | Sigil のチェックアウト（既定は `../sigil`）。HEAD が `SIGIL_COMMIT` と一致し、未コミットの変更が無いこと。`cargo build --release` で処理系を作る |
| `SIGIL_BIN` | ビルド済みの `sigil` を直接指定する（固定コミットでのビルドは検証しない） |
| `CHECK_EVAL` | `0` で評価器の試験を省く（既定 `1`） |
| `CHECK_NATIVE` | `0` でネイティブ出力の試験を省く、`1` で強制（既定 `auto`。Linux x86-64 と `cc` があれば実行） |

CI（`.github/workflows/ci.yml`）も同じ `scripts/check.sh` を、`SIGIL_COMMIT` のコミットの Sigil で実行します。

## CLI

`sigil build --raw-argv --root sigil seer/cli.sigil main -o seer-preempt` でビルドします。サブコマンドは次のとおりです。使い方の実例は `scripts/stage3_e2e.sh`・`scripts/stage4_e2e.sh` にあります。

| サブコマンド | 役割 |
|---|---|
| `scope-check` | 対象が許可表（`scope.json`）に載っているかを判定する |
| `explore` → `reproduce` → `file-issue` → `propose-fix` → `review` → `finalize-pr` | 段 3 の経路。段飛ばしや、再現の証拠が無い Issue 化、作った系統自身による承認は拒否される |
| `status` | ケースの現在の段を出す |
| `export-logs`・`export-metrics`・`export-pattern` | argus-observe 向けの NDJSON ログ・メトリクスと、再現済みケースの弱点パターン |
| `orchestra-status` | orchestra 向けの読み取り専用の状態表示 JSON |

## ドキュメント

- [概念と設計方針](docs/concept.md)
- [段 5: G3 所有者提示項目](docs/stage5-g3-checklist.md)
