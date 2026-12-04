#!/usr/bin/env bash
# sigil-seer-preempt 段 4 の他部品連携 CLI 通し試験（ADR 0077 決定 4・決定 6 段 4、ADR 0067 決定 2・3）。
#
# 依頼時の作法（ADR 0077 決定 3.3）の 3 点を満たす隔離環境（一時ディレクトリ＋模擬リポジトリ）内で、
# 1. argus-observe 契約（ADR 0067）のログ・メトリクスが出力されること
# 2. 弱点パターンが argus-observe へ引き渡せること（未再現ケースは拒否されること）
# 3. orchestra への読み取り専用の状態表示用出力が出ること
# 4. 秘密非出力・高カーディナリティ値のラベル排除が守られること
# を検証する。隔離外へ影響する操作は行わない。
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "usage: $0 <seer-cli-bin>" >&2
  exit 2
fi

CLI="$1"
[[ -x "$CLI" ]] || { echo "FAIL: CLI 実行ファイルがない: $CLI" >&2; exit 1; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

# 1. 自分たちの管理下の模擬リポジトリを隔離ディレクトリ内に作成
MOCK_REPO="$WORK/mock-repo"
mkdir -p "$MOCK_REPO"
git -C "$MOCK_REPO" init -q
git -C "$MOCK_REPO" config user.name "seer-test"
git -C "$MOCK_REPO" config user.email "seer-test@example.invalid"
cat > "$MOCK_REPO/parser.sigil" <<'EOF'
// 模擬リポジトリの点検対象コード（自分たちの管理下）
module mock.parser
EOF
git -C "$MOCK_REPO" add parser.sigil
git -C "$MOCK_REPO" commit -q -m "initial mock target"
MOCK_SHA=$(git -C "$MOCK_REPO" rev-parse HEAD)
[[ "$MOCK_SHA" =~ ^[0-9a-f]{40}$ ]] || fail "模擬リポジトリの SHA 取得に失敗: $MOCK_SHA"

SCOPE="$WORK/scope.json"
cat > "$SCOPE" <<'EOF'
{"version":"v1","repos":["goodnasubi/sigil-mock-target"],"hosts":["sandbox.internal"],"addresses":["127.0.0.1"]}
EOF

REQ="$WORK/request.json"
cat > "$REQ" <<'EOF'
{"version":"v1","target_kind":"repo","target":"goodnasubi/sigil-mock-target","owned_by_us":true,"purpose":"defensive_audit","environment":"isolated"}
EOF

ISSUE_OK="$WORK/issue-ok.json"
cat > "$ISSUE_OK" <<EOF
{"version":"v1","target_repo":"goodnasubi/sigil-mock-target","commit_sha":"$MOCK_SHA","repro_steps":"run mock parser in isolated sandbox","isolated_env":"sb-s4-001","observed_result":"bounds underflow reproduced","reproduced_at":"2026-12-05T03:50:00Z","impact":"availability: parser crash","severity":"medium","acceptance_criteria":"add bounds check and regression test","disclosure":"public"}
EOF

TS_UTC="2026-12-05T04:00:00Z"

# 2. 再現済み＋Issue 検証済み＋修正案提出（レビュー待ち）のケースを作成
C1="$WORK/case1.json"
L1="$WORK/ledger1.jsonl"
"$CLI" explore --scope "$SCOPE" --request "$REQ" --case "$C1" --ledger "$L1" --actor agy --case-id case-s4-1 --commit-sha "$MOCK_SHA" --summary "suspect parser bounds check" --timestamp 2026-12-05T03:50:00Z > /dev/null
"$CLI" reproduce --scope "$SCOPE" --case "$C1" --ledger "$L1" --actor agy --sandbox-id sb-s4-001 --credential mock:verify-token-secret --reproduced true --observed "bounds underflow reproduced" --timestamp 2026-12-05T03:51:00Z > /dev/null
"$CLI" file-issue --scope "$SCOPE" --case "$C1" --issue "$ISSUE_OK" --ledger "$L1" --actor agy --timestamp 2026-12-05T03:52:00Z > /dev/null
"$CLI" propose-fix --case "$C1" --ledger "$L1" --actor agy --fixer-lineage gemini --branch agy/E/mock-fix-s4 --summary "add bounds check" --timestamp 2026-12-05T03:53:00Z > /dev/null

# 3. argus-observe 契約のログ出力検証（必須 4 項目・秘密非出力）
LOGS=$("$CLI" export-logs --ledger "$L1" --ts "$TS_UTC") || fail "export-logs が失敗した"
echo "$LOGS" | grep -Fq '"component":"sigil-seer-preempt"' || fail "export-logs に component がない"
echo "$LOGS" | grep -Fq '"level":"INFO"' || fail "export-logs に level がない"
echo "$LOGS" | grep -Fq '"ts":"2026-12-05T03:50:00Z"' || fail "export-logs に ts がない"
echo "$LOGS" | grep -Fq '"msg":' || fail "export-logs に msg がない"
if echo "$LOGS" | grep -Fq 'mock:verify-token-secret'; then
  fail "export-logs に疑似資格情報が漏えいした"
fi
ok "段4 export-logs（ADR 0067 契約・秘密非出力）"

# 4. argus-observe 契約のメトリクス出力検証（seer_preempt_ 接頭辞・component 正規化・高カーディナリティ排除）
METRICS=$("$CLI" export-metrics --ledger "$L1" --case "$C1" --ts "$TS_UTC") || fail "export-metrics が失敗した"
echo "$METRICS" | grep -Fq '"name":"seer_preempt_ledger_records"' || fail "export-metrics に seer_preempt_ledger_records がない"
echo "$METRICS" | grep -Fq '"name":"seer_preempt_audit_events_total"' || fail "export-metrics に seer_preempt_audit_events_total がない"
echo "$METRICS" | grep -Fq '"name":"seer_preempt_cases_by_stage"' || fail "export-metrics に seer_preempt_cases_by_stage がない"
echo "$METRICS" | grep -Fq '"name":"seer_preempt_findings_by_severity"' || fail "export-metrics に seer_preempt_findings_by_severity がない"
echo "$METRICS" | grep -Fq '"labels":{"component":"sigil-seer-preempt"' || fail "export-metrics の component ラベル正規化がない"
if echo "$METRICS" | grep -Fq "$MOCK_SHA"; then
  fail "export-metrics に高カーディナリティなコミット SHA が混入した"
fi
if echo "$METRICS" | grep -Fq 'case-s4-1'; then
  fail "export-metrics に高カーディナリティな case_id が混入した"
fi
if echo "$METRICS" | grep -Fq 'mock:verify-token-secret'; then
  fail "export-metrics に秘密情報が漏えいした"
fi
ok "段4 export-metrics（ADR 0067 契約・高カーディナリティ排除・秘密非出力）"

# 5. 弱点パターンの引き渡し検証（再現済み成功・秘密伏せ・未再現拒否）
PAT=$("$CLI" export-pattern --case "$C1" --pattern-kind bounds_error --detection-hint "watch parser bounds underflow" --ts "$TS_UTC") || fail "export-pattern が失敗した"
echo "$PAT" | grep -Fq '"component":"sigil-seer-preempt"' || fail "export-pattern に component がない"
echo "$PAT" | grep -Fq '"pattern_kind":"bounds_error"' || fail "export-pattern に pattern_kind がない"
echo "$PAT" | grep -Fq '"severity":"medium"' || fail "export-pattern に severity がない"
if echo "$PAT" | grep -Fq "$MOCK_SHA"; then
  fail "export-pattern にコミット SHA が混入した"
fi
ok "段4 export-pattern（再現済みケース引き渡し）"

PAT_SEC=$("$CLI" export-pattern --case "$C1" --pattern-kind info_disclosure --detection-hint "leak ghp_secretvalue12345" --ts "$TS_UTC") || fail "export-pattern（秘密混入入力）が失敗した"
if echo "$PAT_SEC" | grep -Fq 'ghp_secretvalue12345'; then
  fail "export-pattern に秘密トークンが漏えいした"
fi
echo "$PAT_SEC" | grep -Fq '"detection_hint":"[REDACTED]"' || fail "export-pattern で秘密ヒントが [REDACTED] に伏せられていない"
ok "段4 export-pattern（秘密非出力）"

# 未再現ケースの弱点パターン引き渡し拒否
C2="$WORK/case2.json"
L2="$WORK/ledger2.jsonl"
"$CLI" explore --scope "$SCOPE" --request "$REQ" --case "$C2" --ledger "$L2" --actor agy --case-id case-s4-2 --commit-sha "$MOCK_SHA" --summary "unreproducible" --timestamp 2026-12-05T03:55:00Z > /dev/null
"$CLI" reproduce --scope "$SCOPE" --case "$C2" --ledger "$L2" --actor agy --sandbox-id sb-s4-002 --credential mock:verify-token-2 --reproduced false --observed "not reproduced" --timestamp 2026-12-05T03:56:00Z > /dev/null
rc=0
PAT_REJ=$("$CLI" export-pattern --case "$C2" --pattern-kind bounds_error --detection-hint "should reject" --ts "$TS_UTC" 2>&1) || rc=$?
[[ "$rc" -eq 1 ]] || fail "未再現ケースの export-pattern が終了コード 1 で拒否されない (rc=$rc, out=$PAT_REJ)"
[[ "$PAT_REJ" == "not_reproduced" ]] || fail "未再現ケースの export-pattern エラーが期待と違う: $PAT_REJ"
ok "段4 export-pattern（未再現ケース拒否）"

# 6. orchestra への読み取り専用状態表示用出力検証
ORCH=$("$CLI" orchestra-status --ledger "$L1" --case "$C1" --ts "$TS_UTC") || fail "orchestra-status が失敗した"
echo "$ORCH" | grep -Fq '"component":"sigil-seer-preempt"' || fail "orchestra-status に component がない"
echo "$ORCH" | grep -Fq '"readonly":true' || fail "orchestra-status に readonly:true がない"
echo "$ORCH" | grep -Fq '"team_state":"awaiting_review"' || fail "orchestra-status の team_state が awaiting_review ではない"
echo "$ORCH" | grep -Fq '"ledger_records":4' || fail "orchestra-status の ledger_records が 4 ではない"
if echo "$ORCH" | grep -Fq 'mock:verify-token-secret'; then
  fail "orchestra-status に秘密情報が漏えいした"
fi
ok "段4 orchestra-status（読み取り専用状態表示・秘密非出力）"
