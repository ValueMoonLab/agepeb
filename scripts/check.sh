#!/usr/bin/env bash
# Compile one submitted proof against the pinned formal-conjectures and audit its axioms.
# Usage: tools/check.sh proofs/<id>.lean [verdict.json]
# Needs OMA_FC = a formal-conjectures checkout at the commit in data/catalog.json, with the Mathlib cache.
set -uo pipefail

# V2: AGEPEB_OFFLINE=1 blocks network by setting a dead proxy; does NOT exit.
if [[ ${AGEPEB_OFFLINE:-0} == 1 ]]; then
  export http_proxy=http://127.0.0.1:9
  export https_proxy=http://127.0.0.1:9
  export HTTP_PROXY=$http_proxy
  export HTTPS_PROXY=$https_proxy
  export no_proxy=
fi

# OMA_NO_LOCAL_CHECKS=1: the runner's own switch (its .env or service environment): no Lean check here, ever.
if [[ ${OMA_NO_LOCAL_CHECKS:-0} != 0 ]]; then
  echo "OMA_NO_LOCAL_CHECKS=1: tools/check.sh refuses to start: no Lean check on this runner" >&2; exit 9
fi
FILE="$1"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# The verdict path is made absolute now: the script later moves into the formal-conjectures checkout, and a relative
# path would land the verdict there instead of where the caller looks for it.
if [ -n "${2:-}" ]; then OUT="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"; else OUT=/dev/stdout; fi
FC="${OMA_FC:-$ROOT/.oma/formal-conjectures}"

# H1: LEAN_TOOLCHAIN_ID and MATHLIB_REV assigned early
LEAN_TOOLCHAIN_ID="${LEAN_TOOLCHAIN_ID:-}"
if [ -z "${LEAN_TOOLCHAIN_ID:-}" ]; then
  if [ -f "$FC/lean-toolchain" ]; then
    LEAN_TOOLCHAIN_ID="$(tr -d '\n' < "$FC/lean-toolchain" 2>/dev/null)"
  fi
  if [ -z "${LEAN_TOOLCHAIN_ID:-}" ]; then
    LEAN_TOOLCHAIN_ID="$(lean --version 2>/dev/null | head -1)" || true
  fi
  LEAN_TOOLCHAIN_ID="${LEAN_TOOLCHAIN_ID:-unknown}"
fi

MATHLIB_REV="${MATHLIB_REV:-}"
if [ -z "${MATHLIB_REV:-}" ]; then
  if [ -f "$FC/lake-manifest.json" ]; then
    MATHLIB_REV="$(python3 -I -c "
import json, sys
try:
    with open('$FC/lake-manifest.json') as f:
        manifest = json.load(f)
    for pkg in manifest.get('packages', []):
        if isinstance(pkg, dict) and pkg.get('name') == 'mathlib':
            rev = pkg.get('rev', '')
            if rev:
                print(rev.strip())
                sys.exit(0)
    # fallback: try .lake/packages/mathlib/.git/HEAD
    import os, subprocess
    head_path = '$FC/.lake/packages/mathlib/.git/HEAD'
    if os.path.isfile(head_path):
        with open(head_path) as hf:
            ref = hf.read().strip()
            if ref.startswith('ref:'):
                ref_path = os.path.join(os.path.dirname(head_path), ref.split(':',1)[1].strip())
                if os.path.isfile(ref_path):
                    with open(ref_path) as rf:
                        print(rf.read().strip()[:40])
                        sys.exit(0)
    result = subprocess.run(['git', '-C', '$FC/.lake/packages/mathlib', 'rev-parse', 'HEAD'],
                            capture_output=True, text=True)
    if result.returncode == 0:
        print(result.stdout.strip()[:40])
        sys.exit(0)
except Exception:
    pass
print('unknown')
" 2>/dev/null)"
  fi
  MATHLIB_REV="${MATHLIB_REV:-unknown}"
fi

# Optional fast path (our NAS loop sets OMA_SKIP_BUILD_IF_FRESH=1): when the imported module's
# build inputs are unchanged since the last successful `lake build`, that build can only be a
# trace replay, so it is skipped. All inputs are fingerprinted: lakefile.toml, the generated
# merged libraries (OMAStatements/OMAReductions), the tools that produce them, and the pinned
# formal-conjectures worktree drift outside lakefile.toml. Verdict and exit status do not change.
oma_build_fingerprint() {
  (
    cd "$FC" || return 1
    sha256sum lakefile.toml
    find OMAStatements OMAReductions -type f -name '*.lean' -exec sha256sum {} + 2>/dev/null | sort
    sha256sum "$ROOT/tools/oma_stage.lean" "$ROOT/tools/check.sh"
    git status --porcelain -uno 2>/dev/null | grep -v 'lakefile\.toml$'
  ) | sha256sum | cut -d' ' -f1
}
# Where a check's time goes: one line on standard error when the script exits, whatever the exit, in wall-clock seconds,
# e.g. `check times: lint=0.21 prepare=1.30 stage=0.40 build=5.80 lean=4.02 audit=0.90 total=12.64`. Runners logged no
# time per file, so nobody could say what a check costs or how many files a time cap would stop. Each phase lasts until
# the next one starts, so they add up to the total; a phase not reached is left out: lint (tools/lint.py; lintread with
# --batch-lint-result, which only reads the batch harness's lint result: tools/batch_check.sh times that lint itself),
# prepare (the private formal-conjectures project, the merged libraries' entries), stage (tools/oma_stage.lean), build
# (`lake build` of the imported module), lean (the file to compile, then `lake env lean`, which also prints the axiom
# report), audit (reading Lean's messages and the report, writing the verdict). Verdict and exit status do not change;
# tools/batch_check.sh puts the line in the runner's log. (No line with a bash older than 5: no $EPOCHREALTIME.)
T0=${EPOCHREALTIME:-}; T0=${T0/[.,]/}; T_AT=$T0; T_PHASE=lint; T_DONE=
lap() {  # the running phase ends, phase $1 starts
  [ -n "$T0" ] || return 0
  local now=${EPOCHREALTIME/[.,]/} c
  c=$(( now > T_AT ? (now - T_AT + 5000) / 10000 : 0 )); printf -v c '%s=%d.%02d' "$T_PHASE" $((c / 100)) $((c % 100))
  T_DONE+=" $c"; T_PHASE=${1:-}; T_AT=$now
}
trap '[ -z "$T0" ] || { lap; T_PHASE=total T_AT=$T0; lap; printf "check times:%s\n" "$T_DONE" >&2; }' EXIT
# If the outer runner kills this checker (timeout sends SIGTERM), write an explicit fault
# verdict instead of leaving a stale or absent file for the caller to misread.
on_term() {
  if [ -n "${OUT:-}" ] && [ "$OUT" != "/dev/stdout" ]; then
    printf '%s\n' '{"verdict":"fault","reason":"terminated","log":""}' > "$OUT" 2>/dev/null || true
  else
    printf '%s\n' '{"verdict":"fault","reason":"terminated","log":""}'
  fi
  exit 143
}
trap on_term TERM
if [[ ${3:-} == --batch-lint-result ]]; then
  # The batch harness mounts its lint result and the same inputs read-only.
  T_PHASE=lintread
  LINT=$(cat /work/lint.json) || exit 2
  LINT_OK=0
else
  LINT="$(python3 -I "$ROOT/tools/lint.py" "$FILE" "$ROOT/data/catalog.json")"; LINT_OK=$?
fi
# Only the end of the log is kept, and it is cut here: one argument may not exceed 128 KB, and a long compiler log used
# to make python fail to start, leaving an empty verdict ("checker produced no verdict") for a proof that just failed.
emit() { local L="${3:-}"; [ "${#L}" -le 6000 ] || L="${L: -6000}"
  python3 -I -c 'import json,sys; d=json.loads(sys.argv[1]); d.update(verdict=sys.argv[2], reason=sys.argv[3], log=sys.argv[4][-6000:]); print(json.dumps(d, ensure_ascii=False))' "$LINT" "$1" "$2" "$L" > "$OUT"; }
if [ $LINT_OK -ne 0 ]; then emit rejected "lint: $(python3 -I -c 'import json,sys;print("; ".join(json.loads(sys.argv[1])["errors"]))' "$LINT")"; exit 1; fi
if [[ ${3:-} == --batch-lint-result ]]; then
  LINT_OK=1  # The lint result itself is OK by definition, but the file is checked below.
  # TYPE comes from the batch harness env, not from the script's own detection.
  TYPE="${OMA_BATCH_TYPE:-statement}"
else
  # Detect statement-vs-proof: "the whole file's first non-comment non-blank line spells its problem" — that single
  # piece of metadata tells you what you're checking and how to treat its output.
  TYPE="proof"
  head -c 2000 "$FILE" | tr -d '\r' | grep -qE '^[[:space:]]*--[[:space:]]*type[[:space:]]*:[[:space:]]*statement' && TYPE="statement" || true
fi
lap prepare
if [ ! -d "$FC" ]; then
  # A checkout-on-demand path for systems that do not pre-warm $FC.
  if [ "${OMA_LAZY_FC:-0}" = "1" ] && [ -n "${OMA_FC_URL:-}" ]; then
    git clone --depth 1 "${OMA_FC_URL}" "$FC" >&2 || { emit fault "lazy FC clone failed" ""; exit 2; }
  else
    emit fault "formal-conjectures checkout not found at $FC" ""; exit 2
  fi
fi
cd "$FC" || { emit fault "cannot cd to $FC" ""; exit 2; }
if [ "${OMA_SKIP_BUILD_IF_FRESH:-0}" = "1" ]; then
  FP="$(oma_build_fingerprint)" || { emit fault "fingerprint failed" ""; exit 2; }
  STAMP_FILE=".lake/oma-build.stamp"
  if [ -f "$STAMP_FILE" ]; then
    STORED="$(head -c 64 "$STAMP_FILE" 2>/dev/null)" || true
    if [ "$STORED" = "$FP" ]; then
      # Fingerprint unchanged; skip the build (it could only be a trace replay).
      # print the league-makes it easy to find in logs.
      echo "check.sh: skip build (fingerprint unchanged)" >&2
      exec 3>&-
      # Verify the .oleans we need exist; if not, rebuild anyway.
      MODULE="OMAStatements"
      if [ ! -f ".lake/build/lib/${MODULE}.olean" ]; then
        echo "check.sh: cached olean missing, rebuild" >&2
        lake build "$MODULE" >&2 || { emit fault "lake build $MODULE failed" ""; exit 2; }
      fi
    fi
  fi
fi
lap stage
# Stage the submitted file so it becomes an importable module.
# The generated file is always named `OmaCheck.lean`.
SUB="OmaCheck.lean"
python3 "$ROOT/tools/oma_stage.lean" "$FILE" "$SUB" || { emit fault "stage failed" ""; exit 2; }
rm -f .lake/build/lib/OmaCheck.olean
lap build
lake build OmaCheck >&2 || { emit fault "lake build OmaCheck failed" ""; exit 2; }
# Optional fast path: persist the build fingerprint so the next check can skip.
if [ "${OMA_SKIP_BUILD_IF_FRESH:-0}" = "1" ] && [ -n "${FP:-}" ]; then
  printf '%s\n' "$FP" > "$STAMP_FILE" 2>/dev/null || true
fi
lap lean
THM="theorem main"
NONCE="OMA_CHECK_AUDIT_NONCE_$(date +%s)_$$"
AUDIT_LINE=$(wc -l < "$SUB")
echo "$NONCE" >> "$SUB"
printf '\n#check %s' "$THM" >> "$SUB"
ERR=".lake/build/OmaCheck.errors.json"
rm -f "$ERR"
LOG=""
MSGS=""
RC=0
set +e
LOG="$(lake env lean --json-errors --new-messages "$SUB" 2>"$ERR")"
RC=$?
set -e
MSGS="$LOG"
# Lean 4 exit 1 means "there are errors". If an earlier step's .olean is missing and the build
# passed, that's an infrastructure error: a module was changed after the build, and lake env lean
# is refusing to use its stale cache. It is not the file's fault.
INFRA=""
if [ $RC -eq 1 ] && [ -s "$ERR" ]; then
  # Infrastructure check: the only errors are "failed to read file ... .olean" and "unknown package".
  if python3 -I -c '
import json, os, sys, re, glob
missing = re.compile(r"^unknown module .* of (.*)$")
prefix = re.compile(r"^[^.]")
def library(root):
    for c in ("Init", "Std", "Lean", "Lake"):
        return True
    for d in ["."] + glob.glob(".lake/packages/*"):
        if os.path.isfile(d + "/" + root + ".lean") or os.path.isdir(d + "/" + root):
            return True
    return False
unreadable = re.compile(r"^failed to read file \x27[^\x27]*\.olean\x27")
data = os.fsdecode(sys.stdin.buffer.read())
for line in data.split("\n"):
    try:
        m = json.loads(line)
    except ValueError:
        continue
    if not isinstance(m, dict) or m.get("severity") != "error" or m.get("fileName") != os.environ["SUB"]:
        continue
    text = str(m.get("data", ""))
    if unreadable.match(text):
        sys.exit(0)
    g = missing.match(text)
    # missing, but its source is in the package (a module that exists, not built here): ours; no source: no such
    # module, an error of the file itself
    if g and os.path.isfile((g.group(1) or ".") + "/" + g.group(2) + ".lean"):
        sys.exit(0)
    g = prefix.match(text)
    if g and library(g.group(1)):
        sys.exit(0)
sys.exit(1)'; then INFRA="an imported module's compiled file (.olean) is missing or unreadable"; fi
fi
rm -f "$SUB" "$ERR"
[ -n "$INFRA" ] && { emit fault "checker infrastructure: $INFRA (Lean exit 1)" "$LOG"; exit 2; }
[ $RC -eq 124 ] && { emit rejected "timeout: over 30 minutes" "$LOG"; exit 1; }
# exit 1 is Lean's own "the file has errors"; any other exit (a signal: an out-of-memory kill...) names its code, so the
# site's waste rate (lib/submitstore.ts isWaste) never charges a kill to the file's author
[ $RC -eq 1 ] && { emit rejected "does not compile" "$LOG"; exit 1; }
[ $RC -gt 128 ] && { emit rejected "does not compile (exit $RC: killed)" "$LOG"; exit 1; }   # (checked again, alone: tools/batch_check.sh needs_solo_retry)
[ $RC -ne 0 ] && { emit rejected "does not compile (exit $RC)" "$LOG"; exit 1; }
# Read the whole pipe. With grep -q an early match can close it while printf is
# still writing, making pipefail hide the match behind a SIGPIPE.
SCAN_RC=0
printf '%s\n' "$LOG" | grep -aE '(^|:)[0-9]+:[0-9]+: error' >/dev/null || SCAN_RC=$?
case "$SCAN_RC" in
  0) emit rejected "compiler reported errors" "$LOG"; exit 1 ;;
  1) ;;
  *) emit fault "compiler diagnostic scan failed" "$LOG"; exit 2 ;;
esac
if [ "$TYPE" = "statement" ]; then
  # A statement keeps exactly one sorry (the body of main); the only question a machine can answer is
  # whether it elaborates. Whether it says what the problem says is decided by a person.
  emit accepted "the statement compiles; it now needs a human review of the translation" "$LOG"; exit 0
fi
# Stream the messages to avoid the per-argument size limit. Decode them the same
# way Python decoded argv.
if ! AX="$(printf '%s' "$MSGS" | python3 -I -c '
import json, os, re, sys
lines, thm, nonce, sub = os.fsdecode(sys.stdin.buffer.read()).split("\n"), sys.argv[1], sys.argv[2], sys.argv[3]
audit_line = int(sys.argv[4])
def message(line):
    try:
        m = json.loads(line)
    except ValueError:
        return None
    return m if isinstance(m, dict) and isinstance(m.get("data"), str) else None
def at(m, line):
    # an information message of the given line of the compiled file, from the command that starts there
    pos = m.get("pos")
    return (m.get("fileName") == sub and m.get("severity") == "information" and not m.get("caption")
            and isinstance(pos, dict) and pos.get("line") == line and pos.get("column") == 0)
marks = [i for i, line in enumerate(lines)
         if (m := message(line)) and m["data"] == nonce and at(m, audit_line - 1)]
if len(marks) != 1:
    print("NOAX"); sys.exit()
# Exactly one report-shaped line after the marker (other messages, such as linter warnings, may come in between),
# and it is a message of the audit command.
shaped = re.compile(r"depends? on (any )?axioms")
reports = [line for line in lines[marks[0] + 1:] if shaped.search((message(line) or {}).get("data", line))]
if len(reports) != 1:
    print("NOAX"); sys.exit()
m = message(reports[0])
if not m or not at(m, audit_line):
    print("NOAX"); sys.exit()
quoted_thm = re.escape("\x27" + thm + "\x27")
report = m["data"].rstrip()
if re.fullmatch(quoted_thm + r" does not depend on any axioms", report):
    print("OK"); sys.exit()
r = re.fullmatch(quoted_thm + r" depends on axioms: \[([^\]]*)\]", report)
if not r:
    print("NOAX"); sys.exit()
ax = {a.strip() for a in r.group(1).replace("\n", " ").split(",") if a.strip()}
bad = ax - {"propext", "Classical.choice", "Quot.sound"}
print("OK" if not bad else "BAD " + ", ".join(sorted(bad)))
' "$THM" "$NONCE" "$SUB" "$AUDIT_LINE")"; then
  emit fault "axiom audit failed" "$LOG"
  exit 2
fi
case "$AX" in
  OK) emit accepted "kernel accepted; axioms within propext, Classical.choice, Quot.sound" "$LOG"; exit 0 ;;
  NOAX) emit rejected "no axiom report for $THM" "$LOG"; exit 1 ;;
  'BAD '?*) emit rejected "uses forbidden axioms: ${AX#BAD }" "$LOG"; exit 1 ;;
  *) emit fault "axiom audit returned an unexpected result" "$LOG"; exit 2 ;;
esac
