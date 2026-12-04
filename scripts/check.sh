#!/usr/bin/env bash
# sigil-seer-preempt 段 1・段 2 の検査スクリプト（ローカルと CI で共通）。
#   1. SIGIL_COMMIT の検証
#   2. Sigil 処理系の準備（SIGIL_BIN または SIGIL_SRC）
#   3. sigil fmt --check と sigil check --root .
#   4. 段 1・段 2 の試験（coretest.sigil・isolationtest.sigil）を評価器とネイティブ出力の両方で実行し 0 であることを確認
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$(pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

# 1. SIGIL_COMMIT
PIN=$(tr -d '[:space:]' < SIGIL_COMMIT)
[[ "$PIN" =~ ^[0-9a-f]{40}$ ]] || fail "SIGIL_COMMIT が 40 桁の 16 進数ではない: '$PIN'"
ok "SIGIL_COMMIT = $PIN"

# 2. 処理系
if [[ -n "${SIGIL_BIN:-}" ]]; then
  SIGIL="$SIGIL_BIN"
  echo "note: SIGIL_BIN を使う（固定先のコミットでのビルドは検証しない）" >&2
else
  SRC="${SIGIL_SRC:-$ROOT/../sigil}"
  [[ -d "$SRC/.git" || -f "$SRC/.git" ]] || fail "SIGIL_SRC ($SRC) に sigil のチェックアウトがない"
  HEAD=$(git -C "$SRC" rev-parse HEAD)
  [[ "$HEAD" == "$PIN" ]] || fail "SIGIL_SRC の HEAD ($HEAD) が SIGIL_COMMIT ($PIN) と違う"
  [[ -z "$(git -C "$SRC" status --porcelain --untracked-files=no)" ]] || fail "SIGIL_SRC に未コミットの変更がある"
  (cd "$SRC" && cargo build --release --quiet) || fail "sigil のビルドに失敗した"
  SIGIL="$SRC/target/release/sigil"
fi
[[ -x "$SIGIL" ]] || fail "sigil の実行ファイルがない: $SIGIL"
ok "sigil: $SIGIL"

SIGIL_ROOT="$ROOT/sigil"
mapfile -t FILES < <(cd "$SIGIL_ROOT" && find . -name '*.sigil' | sed 's|^\./||' | sort)
[[ ${#FILES[@]} -gt 0 ]] || fail "sigil/ に .sigil がない"

# 3. 整形・検査
(cd "$SIGIL_ROOT" && "$SIGIL" fmt --check "${FILES[@]}" > "$TMP/fmt.log" 2>&1) || { cat "$TMP/fmt.log" >&2; fail "sigil fmt --check"; }
ok "fmt（${#FILES[@]} ファイル）"
(cd "$SIGIL_ROOT" && "$SIGIL" check --root . "${FILES[@]}" > "$TMP/check.log" 2>&1) || { cat "$TMP/check.log" >&2; fail "sigil check"; }
ok "check（${#FILES[@]} ファイル）"

# 4. 段 1〜段 4 の試験（評価器とネイティブ）および CLI 通し試験
expect_eq() {
  [[ "$2" == "$3" ]] || fail "$1: 実際 '$2'、期待 '$3'"
  ok "$1 = $3"
}

if [[ "${CHECK_EVAL:-1}" == "1" ]]; then
  OUT=$(cd "$SIGIL_ROOT" && timeout 300 "$SIGIL" run --root . seertest/coretest.sigil run 2>&1) || fail "段 1 の試験（評価器）が異常終了またはタイムアウト: $OUT"
  expect_eq "段 1 の試験（評価器）" "$OUT" 0
  OUT2=$(cd "$SIGIL_ROOT" && timeout 300 "$SIGIL" run --root . seertest/isolationtest.sigil run 2>&1) || fail "段 2 の試験（評価器）が異常終了またはタイムアウト: $OUT2"
  expect_eq "段 2 の試験（評価器）" "$OUT2" 0
  OUT3=$(cd "$SIGIL_ROOT" && timeout 300 "$SIGIL" run --root . seertest/pipelinetest.sigil run 2>&1) || fail "段 3 の試験（評価器）が異常終了またはタイムアウト: $OUT3"
  expect_eq "段 3 の試験（評価器）" "$OUT3" 0
  OUT4=$(cd "$SIGIL_ROOT" && timeout 300 "$SIGIL" run --root . seertest/observetest.sigil run 2>&1) || fail "段 4 の試験（評価器）が異常終了またはタイムアウト: $OUT4"
  expect_eq "段 4 の試験（評価器）" "$OUT4" 0
  OUT5=$(cd "$SIGIL_ROOT" && timeout 300 "$SIGIL" run --root . seertest/verifytest.sigil run 2>&1) || fail "段 5 の試験（評価器）が異常終了またはタイムアウト: $OUT5"
  expect_eq "段 5 の試験（評価器）" "$OUT5" 0
fi

NATIVE=${CHECK_NATIVE:-auto}
if [[ "$NATIVE" == "auto" ]]; then
  if [[ "$(uname -s)" == "Linux" && "$(uname -m)" == "x86_64" ]] && command -v cc > /dev/null; then NATIVE=1; else NATIVE=0; fi
fi
if [[ "$NATIVE" == "1" ]]; then
  EXE="$TMP/native_coretest"
  (cd "$SIGIL_ROOT" && "$SIGIL" build --root . seertest/coretest.sigil run -o "$EXE" > "$TMP/build.log" 2>&1) || { cat "$TMP/build.log" >&2; fail "段 1 ネイティブ出力のビルド"; }
  expect_eq "段 1 の試験（ネイティブ）" "$(timeout 300 "$EXE" 2>&1)" 0
  EXE2="$TMP/native_isolationtest"
  (cd "$SIGIL_ROOT" && "$SIGIL" build --root . seertest/isolationtest.sigil run -o "$EXE2" > "$TMP/build2.log" 2>&1) || { cat "$TMP/build2.log" >&2; fail "段 2 ネイティブ出力のビルド"; }
  expect_eq "段 2 の試験（ネイティブ）" "$(timeout 300 "$EXE2" 2>&1)" 0
  EXE3="$TMP/native_pipelinetest"
  (cd "$SIGIL_ROOT" && "$SIGIL" build --root . seertest/pipelinetest.sigil run -o "$EXE3" > "$TMP/build3.log" 2>&1) || { cat "$TMP/build3.log" >&2; fail "段 3 ネイティブ出力のビルド"; }
  expect_eq "段 3 の試験（ネイティブ）" "$(timeout 300 "$EXE3" 2>&1)" 0
  EXE4="$TMP/native_observetest"
  (cd "$SIGIL_ROOT" && "$SIGIL" build --root . seertest/observetest.sigil run -o "$EXE4" > "$TMP/build4.log" 2>&1) || { cat "$TMP/build4.log" >&2; fail "段 4 ネイティブ出力のビルド"; }
  expect_eq "段 4 の試験（ネイティブ）" "$(timeout 300 "$EXE4" 2>&1)" 0
  EXE5="$TMP/native_verifytest"
  (cd "$SIGIL_ROOT" && "$SIGIL" build --root . seertest/verifytest.sigil run -o "$EXE5" > "$TMP/build5.log" 2>&1) || { cat "$TMP/build5.log" >&2; fail "段 5 ネイティブ出力のビルド"; }
  expect_eq "段 5 の試験（ネイティブ）" "$(timeout 300 "$EXE5" 2>&1)" 0
  CLI_EXE="$TMP/seer-preempt"
  (cd "$SIGIL_ROOT" && "$SIGIL" build --raw-argv --root . seer/cli.sigil main -o "$CLI_EXE" > "$TMP/build_cli.log" 2>&1) || { cat "$TMP/build_cli.log" >&2; fail "CLI ネイティブ出力のビルド"; }
  bash "$ROOT/scripts/stage3_e2e.sh" "$CLI_EXE" || fail "段 3 模擬リポジトリ CLI 通し試験"
  bash "$ROOT/scripts/stage4_e2e.sh" "$CLI_EXE" || fail "段 4 他部品連携 CLI 通し試験"
else
  echo "note: ネイティブ出力の試験は省略した（Linux x86-64 と cc が要る）" >&2
fi
