#!/usr/bin/env bash
# sigil-seer-preempt 段 3 の模擬リポジトリ CLI 通し試験（ADR 0077 決定 6 段 3）。
#
# 依頼時の作法（ADR 0077 決定 3.3）の 3 点を満たす模擬リポジトリ（自分たちの管理下の対象）に対して、
# 1. 流れ全体（探索 -> 再現 -> Issue 化 -> 修正案 -> 別系統レビュー -> PR）が CLI から通ること
# 2. 再現できない仮説が Issue 化されないこと・再現の証拠が欠けた Issue 化が拒否されること
# 3. 修正案の承認が別系統に限られること・段飛ばしが拒否されること
# を検証する。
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

# 1. 自分たちの管理下の模擬リポジトリを作成し、コミット SHA を取得する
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

# 2. 許可表（模擬リポジトリのみ許可）と依頼文（決定 3.3 の 3 点明記）を作成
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
{"version":"v1","target_repo":"goodnasubi/sigil-mock-target","commit_sha":"$MOCK_SHA","repro_steps":"run mock parser in isolated sandbox","isolated_env":"sb-e2e-001","observed_result":"bounds underflow reproduced","reproduced_at":"2026-12-05T02:00:00+09:00","impact":"availability: parser crash","severity":"medium","acceptance_criteria":"add bounds check and regression test","disclosure":"public"}
EOF

ISSUE_NO_EVIDENCE="$WORK/issue-no-evidence.json"
cat > "$ISSUE_NO_EVIDENCE" <<EOF
{"version":"v1","target_repo":"goodnasubi/sigil-mock-target","commit_sha":"$MOCK_SHA","repro_steps":"","isolated_env":"sb-e2e-001","observed_result":"bounds underflow reproduced","reproduced_at":"2026-12-05T02:00:00+09:00","impact":"availability: parser crash","severity":"medium","acceptance_criteria":"add bounds check and regression test","disclosure":"public"}
EOF

expect_ok() {
  local label="$1"
  local expected="$2"
  shift 2
  local out
  out=$("$@" 2>&1) || fail "$label が失敗した: $out"
  [[ "$out" == "$expected" ]] || fail "$label: 実際 '$out'、期待 '$expected'"
  ok "$label"
}

expect_reject() {
  local label="$1"
  local expected_err="$2"
  shift 2
  local out rc=0
  out=$("$@" 2>&1) || rc=$?
  [[ "$rc" -eq 1 ]] || fail "$label: 終了コードが 1 ではない (rc=$rc, out=$out)"
  [[ "$out" == "$expected_err" ]] || fail "$label: 実際 '$out'、期待 '$expected_err'"
  ok "$label ($expected_err)"
}

# 許可表の検査
expect_ok "scope-check 許可対象" "allow" "$CLI" scope-check --scope "$SCOPE" --kind repo --target goodnasubi/sigil-mock-target
expect_reject "scope-check 許可表外拒否" "deny" "$CLI" scope-check --scope "$SCOPE" --kind repo --target thirdparty/unknown-repo

# ケース 1: 正常系（探索 -> 再現 -> Issue 化 -> 修正案 -> 別系統レビュー -> PR）
C1="$WORK/case1.json"
L1="$WORK/ledger1.jsonl"
expect_ok "ケース1 explore" "explore" "$CLI" explore --scope "$SCOPE" --request "$REQ" --case "$C1" --ledger "$L1" --actor agy --case-id case-e2e-1 --commit-sha "$MOCK_SHA" --summary "suspect parser bounds check" --timestamp 2026-12-05T02:00:00+09:00
expect_ok "ケース1 reproduce(true)" "reproduce" "$CLI" reproduce --scope "$SCOPE" --case "$C1" --ledger "$L1" --actor agy --sandbox-id sb-e2e-001 --credential mock:verify-token --reproduced true --observed "bounds underflow reproduced" --timestamp 2026-12-05T02:01:00+09:00
expect_ok "ケース1 file-issue" "issue_filed" "$CLI" file-issue --scope "$SCOPE" --case "$C1" --issue "$ISSUE_OK" --ledger "$L1" --actor agy --timestamp 2026-12-05T02:02:00+09:00
expect_ok "ケース1 propose-fix(gemini)" "fix_proposed" "$CLI" propose-fix --case "$C1" --ledger "$L1" --actor agy --fixer-lineage gemini --branch agy/E/mock-fix-1 --summary "add bounds check" --timestamp 2026-12-05T02:03:00+09:00
expect_ok "ケース1 review(codex, approved)" "reviewed" "$CLI" review --case "$C1" --ledger "$L1" --actor codex --reviewer-lineage codex --approved true --comment "verified fix" --timestamp 2026-12-05T02:04:00+09:00
expect_ok "ケース1 finalize-pr" "pr_ready" "$CLI" finalize-pr --case "$C1" --ledger "$L1" --actor agy --pr-title "fix: parser bounds check" --timestamp 2026-12-05T02:05:00+09:00
expect_ok "ケース1 status" "pr_ready" "$CLI" status --case "$C1"
grep -Fq '"issue_repro_steps":"run mock parser in isolated sandbox"' "$C1" || fail "ケース1 issue_repro_steps が永続化されていない"
grep -Fq '"issue_reproduced_at":"2026-12-05T02:00:00+09:00"' "$C1" || fail "ケース1 issue_reproduced_at が永続化されていない"
grep -Fq '"issue_impact":"availability: parser crash"' "$C1" || fail "ケース1 issue_impact が永続化されていない"
grep -Fq '"issue_acceptance_criteria":"add bounds check and regression test"' "$C1" || fail "ケース1 issue_acceptance_criteria が永続化されていない"
ok "ケース1 検証済み Issue 報告の全項目がケースに永続化"
LINES=$(wc -l < "$L1" | tr -d '[:space:]')
[[ "$LINES" -eq 6 ]] || fail "ケース1 ledger 行数が 6 ではない: $LINES"
ok "ケース1 ledger 6 件記録"

# ケース 2: 再現できない仮説は Issue 化されない
C2="$WORK/case2.json"
L2="$WORK/ledger2.jsonl"
expect_ok "ケース2 explore" "explore" "$CLI" explore --scope "$SCOPE" --request "$REQ" --case "$C2" --ledger "$L2" --actor agy --case-id case-e2e-2 --commit-sha "$MOCK_SHA" --summary "unreproducible hypothesis" --timestamp 2026-12-05T02:10:00+09:00
expect_ok "ケース2 reproduce(false)" "reproduce" "$CLI" reproduce --scope "$SCOPE" --case "$C2" --ledger "$L2" --actor agy --sandbox-id sb-e2e-002 --credential mock:verify-token --reproduced false --observed "not reproduced" --timestamp 2026-12-05T02:11:00+09:00
expect_reject "ケース2 再現未確認の Issue 化拒否" "not_reproduced" "$CLI" file-issue --scope "$SCOPE" --case "$C2" --issue "$ISSUE_OK" --ledger "$L2" --actor agy --timestamp 2026-12-05T02:12:00+09:00
expect_ok "ケース2 status は reproduce のまま" "reproduce" "$CLI" status --case "$C2"

# ケース 3: 証拠欠如拒否・段飛ばし拒否・同一系統承認拒否
C3="$WORK/case3.json"
L3="$WORK/ledger3.jsonl"
expect_ok "ケース3 explore" "explore" "$CLI" explore --scope "$SCOPE" --request "$REQ" --case "$C3" --ledger "$L3" --actor agy --case-id case-e2e-3 --commit-sha "$MOCK_SHA" --summary "parser bounds check" --timestamp 2026-12-05T02:20:00+09:00
expect_reject "ケース3 再現前の Issue 化（段飛ばし）拒否" "invalid_transition" "$CLI" file-issue --scope "$SCOPE" --case "$C3" --issue "$ISSUE_OK" --ledger "$L3" --actor agy --timestamp 2026-12-05T02:21:00+09:00
expect_ok "ケース3 reproduce(true)" "reproduce" "$CLI" reproduce --scope "$SCOPE" --case "$C3" --ledger "$L3" --actor agy --sandbox-id sb-e2e-003 --credential mock:verify-token --reproduced true --observed "reproduced" --timestamp 2026-12-05T02:22:00+09:00
expect_reject "ケース3 再現証拠欠如の Issue 化拒否" "invalid_issue" "$CLI" file-issue --scope "$SCOPE" --case "$C3" --issue "$ISSUE_NO_EVIDENCE" --ledger "$L3" --actor agy --timestamp 2026-12-05T02:23:00+09:00
ISSUE_OK_3="$WORK/issue_ok_3.json"
cat > "$ISSUE_OK_3" <<EOF
{"version":"v1","target_repo":"goodnasubi/sigil-mock-target","commit_sha":"$MOCK_SHA","repro_steps":"run mock parser in isolated sandbox","isolated_env":"sb-e2e-003","observed_result":"reproduced","reproduced_at":"2026-12-05T02:22:00+09:00","impact":"availability: parser crash","severity":"medium","acceptance_criteria":"add bounds check and regression test","disclosure":"public"}
EOF
expect_ok "ケース3 file-issue" "issue_filed" "$CLI" file-issue --scope "$SCOPE" --case "$C3" --issue "$ISSUE_OK_3" --ledger "$L3" --actor agy --timestamp 2026-12-05T02:24:00+09:00
expect_ok "ケース3 propose-fix(gemini)" "fix_proposed" "$CLI" propose-fix --case "$C3" --ledger "$L3" --actor agy --fixer-lineage gemini --branch agy/E/mock-fix-3 --summary "fix bounds" --timestamp 2026-12-05T02:25:00+09:00
expect_reject "ケース3 レビュー前の PR 確定（段飛ばし）拒否" "invalid_transition" "$CLI" finalize-pr --case "$C3" --ledger "$L3" --actor agy --pr-title "fix: bounds" --timestamp 2026-12-05T02:26:00+09:00
expect_reject "ケース3 同一系統（gemini）の承認拒否" "same_lineage_approval" "$CLI" review --case "$C3" --ledger "$L3" --actor agy --reviewer-lineage gemini --approved true --comment "self approve" --timestamp 2026-12-05T02:27:00+09:00
expect_ok "ケース3 別系統（codex）の承認" "reviewed" "$CLI" review --case "$C3" --ledger "$L3" --actor codex --reviewer-lineage codex --approved true --comment "approved" --timestamp 2026-12-05T02:28:00+09:00
expect_ok "ケース3 finalize-pr" "pr_ready" "$CLI" finalize-pr --case "$C3" --ledger "$L3" --actor agy --pr-title "fix: bounds" --timestamp 2026-12-05T02:29:00+09:00
