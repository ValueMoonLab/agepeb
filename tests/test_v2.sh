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

# Compute a valid-looking statement sha256 (64 zeros)
STMT_SHA256="0000000000000000000000000000000000000000000000000000000000000000"

RECEIPT="$TMPDIR/test_receipt.json"
python3 scripts/receipt.py make \
  --claim-id "test-v2-001" \
  --node-kind proof \
  --verdict accepted \
  --input "$INPUT_FILE" \
  --out "$RECEIPT" \
  --statement-sha256 "$STMT_SHA256" \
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
r['input_digest'] = '000000000000000000000000000000000000000000000000000000000000000bad'
json.dump(r, open('$TAMPERED','w'))
" 2>/dev/null

set +e
python3 scripts/receipt.py verify "$TAMPERED" --input "$INPUT_FILE" --no-run --json > /dev/null 2>&1
TAMPER_RC=$?
set -e
if [ "$TAMPER_RC" -eq 2 ]; then
  pass "tampered input_digest: exit 2"
else
  fail "tampered input_digest: expected exit 2, got $TAMPER_RC"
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

# ============================================================
# NEGATIVE TEST CASES (M3)
# ============================================================
echo "=== NEGATIVE TESTS (M3) ==="
echo ""

# --- N1. verify no input available → rc 2 ---
echo "[N1] verify: no input available → rc 2"

ORPHAN_RECEIPT="$TMPDIR/orphan_receipt.json"
python3 -c "
import json
r = json.load(open('$RECEIPT'))
json.dump(r, open('$ORPHAN_RECEIPT','w'))
" 2>/dev/null

set +e
python3 scripts/receipt.py verify "$ORPHAN_RECEIPT" --no-run --json > "$TMPDIR/orphan_out.json" 2>/dev/null
ORPHAN_RC=$?
set -e
if [ "$ORPHAN_RC" -eq 2 ]; then
  if python3 -c "
import json
d = json.load(open('$TMPDIR/orphan_out.json'))
assert d.get('status') == 'fault', 'status not fault'
assert 'input file required' in d.get('reason',''), 'wrong reason'
print('OK')
" 2>/dev/null; then
    pass "N1: verify no input → rc 2 fault"
  else
    fail "N1: verify no input → wrong status/reason"
  fi
else
  fail "N1: verify no input → expected rc 2, got $ORPHAN_RC"
fi

# --- N2. verify input_digest not matching → rc 2 ---
echo "[N2] verify: input_digest mismatch → rc 2"

MISMATCH_RECEIPT="$TMPDIR/mismatch_receipt.json"
python3 -c "
import json
r = json.load(open('$RECEIPT'))
r['input_digest'] = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
json.dump(r, open('$MISMATCH_RECEIPT','w'))
" 2>/dev/null

set +e
python3 scripts/receipt.py verify "$MISMATCH_RECEIPT" --input "$INPUT_FILE" --no-run --json > "$TMPDIR/mismatch_out.json" 2>/dev/null
MISMATCH_RC=$?
set -e
if [ "$MISMATCH_RC" -eq 2 ]; then
  if python3 -c "
import json
d = json.load(open('$TMPDIR/mismatch_out.json'))
assert d.get('status') == 'fault', 'status not fault'
assert 'mismatch' in d.get('reason',''), 'wrong reason'
print('OK')
" 2>/dev/null; then
    pass "N2: input_digest mismatch → rc 2 fault"
  else
    fail "N2: input_digest mismatch → wrong status/reason"
  fi
else
  fail "N2: input_digest mismatch → expected rc 2, got $MISMATCH_RC"
fi

# --- N3. verify axioms empty (proof) → rc 3 ---
echo "[N3] verify: empty axioms for proof → rc 3"

EMPTY_AX_RECEIPT="$TMPDIR/empty_ax_receipt.json"
python3 -c "
import json
r = json.load(open('$RECEIPT'))
r['axioms'] = []
json.dump(r, open('$EMPTY_AX_RECEIPT','w'))
" 2>/dev/null

set +e
python3 scripts/receipt.py verify "$EMPTY_AX_RECEIPT" --input "$INPUT_FILE" --no-run --json > "$TMPDIR/empty_ax_out.json" 2>/dev/null
EMPTY_AX_RC=$?
set -e
if [ "$EMPTY_AX_RC" -eq 3 ]; then
  if python3 -c "
import json
d = json.load(open('$TMPDIR/empty_ax_out.json'))
assert d.get('status') == 'axiom_violation', 'status not axiom_violation'
print('OK')
" 2>/dev/null; then
    pass "N3: empty axioms for proof → rc 3 axiom_violation"
  else
    fail "N3: empty axioms for proof → wrong status"
  fi
else
  fail "N3: empty axioms for proof → expected rc 3, got $EMPTY_AX_RC"
fi

# --- N4. verify receipt_version "999" → rc 2 (schema const rejected) ---
echo "[N4] verify: receipt_version 999 → rc 2 (schema const)"

BAD_VER_RECEIPT="$TMPDIR/bad_ver_receipt.json"
python3 -c "
import json
r = json.load(open('$RECEIPT'))
r['receipt_version'] = '999'
json.dump(r, open('$BAD_VER_RECEIPT','w'))
" 2>/dev/null

set +e
python3 scripts/receipt.py verify "$BAD_VER_RECEIPT" --input "$INPUT_FILE" --no-run --json > "$TMPDIR/bad_ver_out.json" 2>/dev/null
BAD_VER_RC=$?
set -e
if [ "$BAD_VER_RC" -eq 2 ]; then
  if python3 -c "
import json
d = json.load(open('$TMPDIR/bad_ver_out.json'))
assert d.get('status') == 'fault', 'status not fault'
print('OK')
" 2>/dev/null; then
    pass "N4: receipt_version 999 → rc 2 schema rejected"
  else
    fail "N4: receipt_version 999 → wrong status"
  fi
else
  fail "N4: receipt_version 999 → expected rc 2, got $BAD_VER_RC"
fi

# --- N5. verify checker_sha256 tampered → rc 4 ---
echo "[N5] verify: checker_sha256 tampered → rc 4"

BAD_CHECKER_RECEIPT="$TMPDIR/bad_checker_receipt.json"
python3 -c "
import json
r = json.load(open('$RECEIPT'))
r['toolchain']['checker_sha256'] = '0000000000000000000000000000000000000000000000000000000000000000'
json.dump(r, open('$BAD_CHECKER_RECEIPT','w'))
" 2>/dev/null

set +e
python3 scripts/receipt.py verify "$BAD_CHECKER_RECEIPT" --input "$INPUT_FILE" --no-run --json > "$TMPDIR/bad_checker_out.json" 2>/dev/null
BAD_CHECKER_RC=$?
set -e
if [ "$BAD_CHECKER_RC" -eq 4 ]; then
  if python3 -c "
import json
d = json.load(open('$TMPDIR/bad_checker_out.json'))
assert d.get('status') == 'env_drift', 'status not env_drift'
print('OK')
" 2>/dev/null; then
    pass "N5: checker_sha256 tampered → rc 4 env_drift"
  else
    fail "N5: checker_sha256 tampered → wrong status"
  fi
else
  fail "N5: checker_sha256 tampered → expected rc 4, got $BAD_CHECKER_RC"
fi

# --- N6. verify no --no-run and no lean → rc 2 (not ok) ---
echo "[N6] verify: no --no-run and no lean → rc 2"

NO_LEAN_RECEIPT="$TMPDIR/no_lean_receipt.json"
python3 -c "
import json
r = json.load(open('$RECEIPT'))
json.dump(r, open('$NO_LEAN_RECEIPT','w'))
" 2>/dev/null

set +e
# Override PATH to hide lean
PATH=/usr/bin:/bin python3 scripts/receipt.py verify "$NO_LEAN_RECEIPT" --input "$INPUT_FILE" --json > "$TMPDIR/no_lean_out.json" 2>/dev/null
NO_LEAN_RC=$?
set -e
if [ "$NO_LEAN_RC" -eq 2 ]; then
  if python3 -c "
import json
d = json.load(open('$TMPDIR/no_lean_out.json'))
assert d.get('status') == 'fault', 'status not fault'
assert 'lean not available' in d.get('reason',''), 'wrong reason'
print('OK')
" 2>/dev/null; then
    pass "N6: no --no-run and no lean → rc 2 fault"
  else
    fail "N6: no --no-run and no lean → wrong status/reason"
  fi
else
  fail "N6: no --no-run and no lean → expected rc 2, got $NO_LEAN_RC"
fi

# --- N7. node_verify path escape → rc 1 ---
echo "[N7] node_verify: path escape → rc 1"

NODE_TMP="$TMPDIR/nodes"
mkdir -p "$NODE_TMP"

# relative path with ..
cat > "$NODE_TMP/traversal_rel.json" << 'NEOF'
{"node_kind":"data","id":"t1","artifact":"../x","ensures":{"min_rows":1},"source":"test"}
NEOF
set +e
python3 scripts/node_verify.py "$NODE_TMP/traversal_rel.json" --json > /dev/null 2>&1
TRAV_REL_RC=$?
set -e
if [ "$TRAV_REL_RC" -eq 1 ]; then
  pass "N7a: node_verify ../x → rc 1"
else
  fail "N7a: node_verify ../x → expected rc 1, got $TRAV_REL_RC"
fi

# absolute path
cat > "$NODE_TMP/traversal_abs.json" << 'NEOF'
{"node_kind":"data","id":"t2","artifact":"/etc/hostname","ensures":{"min_rows":1},"source":"test"}
NEOF
set +e
python3 scripts/node_verify.py "$NODE_TMP/traversal_abs.json" --json > /dev/null 2>&1
TRAV_ABS_RC=$?
set -e
if [ "$TRAV_ABS_RC" -eq 1 ]; then
  pass "N7b: node_verify /etc/hostname → rc 1"
else
  fail "N7b: node_verify /etc/hostname → expected rc 1, got $TRAV_ABS_RC"
fi

# --- N8. AGEPEB_OFFLINE=1 check.sh: rc != 9 (C3: block deleted) ---
echo "[N8] AGEPEB_OFFLINE=1 check.sh: rc != 9"

set +e
AGEPEB_OFFLINE=1 bash scripts/check.sh /nonexistent.lean 2>&1
CK_OFFLINE_RC=$?
set -e
if [ "$CK_OFFLINE_RC" -ne 9 ]; then
  pass "N8: AGEPEB_OFFLINE=1 check.sh: rc=$CK_OFFLINE_RC (not 9, C3 block removed)"
else
  fail "N8: AGEPEB_OFFLINE=1 check.sh: still exits 9 (C3 block not removed)"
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
