#!/usr/bin/env bash
set -euo pipefail

# AGEPEB V2 test suite — no Lean required
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PASS=0
FAIL=0
TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

echo "=== AGEPEB V2 Test Suite ==="
echo ""

# --- 1. bash -n and py_compile ---
echo "[1] Syntax checks"

for shf in scripts/agepeb scripts/check.sh scripts/solve.sh tests/test_v2.sh; do
  if bash -n "$shf" 2>/dev/null; then
    pass "bash -n $shf"
  else
    fail "bash -n $shf"
  fi
done

for pyf in scripts/receipt.py scripts/node_verify.py scripts/ledger_report.py schema/validate.py; do
  if python3 -m py_compile "$pyf" 2>/dev/null; then
    pass "py_compile $pyf"
  else
    fail "py_compile $pyf"
  fi
done

echo ""

# --- 2. doctor offline ---
echo "[2] AGEPEB_OFFLINE=1 doctor"

DOCTOR_OUT="$TMPDIR/doctor.json"
AGEPEB_OFFLINE=1 ./scripts/agepeb doctor > "$DOCTOR_OUT" 2>/dev/null || true  # rc may be 1 if no lake
if python3 -c "
import json
d = json.load(open('$DOCTOR_OUT'))
assert 'verdict' in d, 'no verdict'
assert d.get('network') == 'offline', 'network not offline'
print('OK')
" 2>/dev/null; then
  pass "doctor offline: verdict present, network=offline"
else
  fail "doctor offline"
fi

echo ""

# --- 3. receipt make + verify --no-run ---
echo "[3] receipt make + verify --no-run"

INPUT_FILE="$TMPDIR/test_input.lean"
echo "example : 1+1=2 := rfl" > "$INPUT_FILE"

RECEIPT="$TMPDIR/test_receipt.json"
python3 scripts/receipt.py make \
  --claim-id "test-v2-001" \
  --node-kind proof \
  --verdict accepted \
  --input "$INPUT_FILE" \
  --out "$RECEIPT" \
  --statement-sha256 "fake123" \
  --attempts 1 \
  --tokens-draft 100 \
  --axioms "propext,Classical.choice,Quot.sound" \
  --toolchain-from . > /dev/null

if python3 scripts/receipt.py verify "$RECEIPT" --input "$INPUT_FILE" --no-run --json > "$TMPDIR/verify_out.json" 2>/dev/null; then
  if python3 -c "
import json
d = json.load(open('$TMPDIR/verify_out.json'))
assert d.get('status') == 'ok', 'status not ok'
assert d.get('verify_mode') == 'static', 'mode not static'
print('OK')
" 2>/dev/null; then
    pass "receipt make + verify --no-run: ok"
  else
    fail "receipt verify output check"
  fi
else
  fail "receipt verify returned non-zero"
fi

echo ""

# --- 4. tampered input_digest fails ---
echo "[4] Tampered input_digest"

TAMPERED="$TMPDIR/test_receipt_bad.json"
python3 -c "
import json
r = json.load(open('$RECEIPT'))
r['input_digest'] = 'deadbeef'
json.dump(r, open('$TAMPERED','w'))
" 2>/dev/null

if ! python3 scripts/receipt.py verify "$TAMPERED" --input "$INPUT_FILE" --no-run --json > /dev/null 2>&1; then
  pass "tampered input_digest: verify fails (exit non-zero)"
else
  fail "tampered input_digest: should have failed"
fi

# --- 4b. bad axiom → exit 3 ---
echo "[4b] Bad axiom → exit 3"

BADAX="$TMPDIR/test_receipt_badax.json"
python3 -c "
import json
r = json.load(open('$RECEIPT'))
r['axioms'] = ['propext', 'sorryAx', 'Quot.sound']
json.dump(r, open('$BADAX','w'))
" 2>/dev/null

set +e
python3 scripts/receipt.py verify "$BADAX" --input "$INPUT_FILE" --no-run --json > "$TMPDIR/badax_out.json" 2>/dev/null
BADAX_RC=$?
set -e
if [ "$BADAX_RC" -eq 3 ]; then
  if python3 -c "
import json
d = json.load(open('$TMPDIR/badax_out.json'))
assert d.get('status') == 'axiom_violation', 'status not axiom_violation'
print('OK')
" 2>/dev/null; then
    pass "bad axiom: exit 3, axiom_violation"
  else
    fail "bad axiom: wrong status"
  fi
else
  fail "bad axiom: expected exit 3, got $BADAX_RC"
fi

echo ""

# --- 5. env drift → exit 4 ---
echo "[5] env drift → exit 4"

DRIFT_PINS="$TMPDIR/test_pins_drift.json"
echo '{"lean":"99.0.0","mathlib_commit":"abc","fc_commit":"def"}' > "$DRIFT_PINS"

DRIFT_RECEIPT="$TMPDIR/test_receipt_drift.json"
python3 -c "
import json
r = json.load(open('$RECEIPT'))
r['toolchain']['lean'] = '1.0.0'
json.dump(r, open('$DRIFT_RECEIPT','w'))
" 2>/dev/null

set +e
python3 scripts/receipt.py verify "$DRIFT_RECEIPT" --input "$INPUT_FILE" --no-run --json --pins "$DRIFT_PINS" > "$TMPDIR/drift_out.json" 2>/dev/null
DRIFT_RC=$?
set -e
if [ "$DRIFT_RC" -eq 4 ]; then
  if python3 -c "
import json
d = json.load(open('$TMPDIR/drift_out.json'))
assert d.get('status') == 'env_drift', 'status not env_drift'
print('OK')
" 2>/dev/null; then
    pass "env drift: exit 4, env_drift"
  else
    fail "env drift: wrong status"
  fi
else
  fail "env drift: expected exit 4, got $DRIFT_RC"
fi

echo ""

# --- 6. node_verify three samples ---
echo "[6] node_verify three samples"

for kind in data experiment literature; do
  if python3 scripts/node_verify.py "examples/nodes/${kind}_sample.json" --json > /dev/null 2>&1; then
    pass "node_verify $kind: exit 0"
  else
    fail "node_verify $kind"
  fi
done

echo ""

# --- 7. ledger_report ---
echo "[7] ledger_report.py data/pool_cum.jsonl"

set +e
LEDGER_OUT="$TMPDIR/ledger.md"
python3 scripts/ledger_report.py data/pool_cum.jsonl --out "$LEDGER_OUT" > /dev/null 2>&1
LEDGER_RC=$?
set -e
if [ "$LEDGER_RC" -eq 0 ] && [ -s "$LEDGER_OUT" ]; then
  if grep -q "total tasks" "$LEDGER_OUT" && grep -q "accepted" "$LEDGER_OUT"; then
    pass "ledger_report: exit 0, table generated"
  else
    fail "ledger_report: missing table content"
  fi
else
  fail "ledger_report: exit $LEDGER_RC"
fi

echo ""

# --- 8. old command regression: submit ---
echo "[8] agepeb submit regression"

SUBMIT_OUT="$TMPDIR/formalization.yaml"
if ./scripts/agepeb submit examples/claim.sample.json "$SUBMIT_OUT" > /dev/null 2>&1; then
  if [ -f "$SUBMIT_OUT" ]; then
    pass "agepeb submit: exit 0, formalization.yaml written"
  else
    fail "agepeb submit: no output file"
  fi
else
  fail "agepeb submit: non-zero exit"
fi

echo ""

# --- Summary ---
echo "============================================"
echo "  PASS: $PASS  FAIL: $FAIL"
echo "============================================"
if [ "$FAIL" -eq 0 ]; then
  echo "ALL_V2_TESTS_PASS"
else
  echo "SOME_TESTS_FAILED"
  exit 1
fi
