#!/usr/bin/env bash
# Compile one submitted proof against the pinned formal-conjectures and audit its axioms.
# Usage: tools/check.sh proofs/<id>.lean [verdict.json]
# Needs OMA_FC = a formal-conjectures checkout at the commit in data/catalog.json, with the Mathlib cache.
set -uo pipefail
# V2: AGEPEB_OFFLINE=1 blocks egress via a dead proxy (never exits, never adds calls)
if [[ ${AGEPEB_OFFLINE:-0} == 1 ]]; then
  export http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 no_proxy=
  export HTTP_PROXY=$http_proxy HTTPS_PROXY=$https_proxy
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
# V2: build-cache key components, derived from the checkout (fallback unknown)
if [ -z "${LEAN_TOOLCHAIN_ID:-}" ]; then
  LEAN_TOOLCHAIN_ID="$(tr -d '\n' < "$FC/lean-toolchain" 2>/dev/null || true)"
  [ -n "$LEAN_TOOLCHAIN_ID" ] || LEAN_TOOLCHAIN_ID="$(lean --version 2>/dev/null | head -1 || true)"
  LEAN_TOOLCHAIN_ID="${LEAN_TOOLCHAIN_ID:-unknown}"
fi
if [ -z "${MATHLIB_REV:-}" ]; then
  MATHLIB_REV="$(python3 -I -c 'import json,sys;d=json.load(open(sys.argv[1]));print(next((p.get("rev","") for p in d.get("packages",[]) if p.get("name")=="mathlib"),""))' "$FC/lake-manifest.json" 2>/dev/null || true)"
  [ -n "$MATHLIB_REV" ] || MATHLIB_REV="$(git -C "$FC/.lake/packages/mathlib" rev-parse HEAD 2>/dev/null || true)"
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
if [[ ${3:-} == --batch-lint-only ]]; then
  printf '%s\n' "$LINT" > "$OUT"
  exit $?
fi

# V2: AGEPEB_STRICT_PINS=1 enforces toolchain pin match at startup
if [[ ${AGEPEB_STRICT_PINS:-0} == 1 ]]; then
  TOOLCHAIN_JSON="$ROOT/data/toolchain.json"
  if [ -f "$TOOLCHAIN_JSON" ]; then
    PIN_LEAN="$(python3 -I -c "import json; print(json.load(open('$TOOLCHAIN_JSON')).get('lean','unknown'))" 2>/dev/null || echo "unknown")"
    if [ "$PIN_LEAN" != "unknown" ]; then
      ACTUAL_LEAN="$(lean --version 2>/dev/null | head -1 | sed 's/.*version *//;s/,.*//' || echo "unknown")"
      if [ "$ACTUAL_LEAN" != "unknown" ] && [ "$ACTUAL_LEAN" != "$PIN_LEAN" ]; then
        emit fault "env drift: lean version pin=$PIN_LEAN actual=$ACTUAL_LEAN" ""
        exit 4
      fi
    fi
  fi
fi

lap prepare
# Batch checks start with an empty private project and read-only mounts for
# the trusted template and its dependencies. Lint needs neither project copy.
if [ -n "${OMA_FC_TEMPLATE:-}" ]; then
  if [ "${OMA_FC_SHARED_SOURCES:-}" = 1 ]; then
    # Source directories and Git metadata are mounted read-only. Copy only
    # the root files, including the lakefile this check can edit.
    find "$OMA_FC_TEMPLATE" -mindepth 1 -maxdepth 1 ! -type d -exec cp -a -t "$FC" -- {} +
  else
    (cd "$OMA_FC_TEMPLATE" && tar --exclude=./.lake -cf - .) | tar -xf - -C "$FC"
  fi
  if [ "$?" -ne 0 ] || ! cp -a "$OMA_FC_TEMPLATE/.lake/build" "$FC/.lake/build"; then
    emit fault "could not prepare the formal-conjectures project"
    exit 2
  fi
fi
field() { python3 -I -c 'import json,sys;print(json.loads(sys.argv[1])[sys.argv[2]])' "$LINT" "$1"; }
MODULE="$(field imports)"; THM="$(field theorem)"
WANT="$(python3 -I -c 'import json;print(json.load(open("'"$ROOT"'/data/catalog.json"))["meta"]["upstreamCommit"])')"
HAVE="$(git -C "$FC" rev-parse HEAD 2>/dev/null || echo none)"
[ "$HAVE" = "$WANT" ] || { emit fault "formal-conjectures checkout is at $HAVE, expected $WANT (run tools/oma.sh setup)"; exit 2; }
cd "$FC"
configure_library() {
  local source="$ROOT/$1" library=$2
  [[ -d "$source" || ${OMA_CHECK_GIT_SOURCE:-} == 1 ]] || return 0
  mkdir -p "$library" || return 1
  # Merged files were accepted when submissions compiled with Lean's defaults (autoImplicit on, until 30 Nov), and
  # some rely on it (an unbound `n`, an undeclared universe `u`): under the package's autoImplicit = false their library
  # build failed and every proof of their steps got a fault (#44017, #126030). The libraries keep the options those
  # files were checked with; new reductions and statements are compiled strictly below, so none relies on them again.
  # (A checkout prepared by an older check.sh has the library without the options: they are added under its globs.)
  python3 -I -c '
import sys
lib = sys.argv[1]
opts = "leanOptions = { autoImplicit = true, relaxedAutoImplicit = true }"
globs = "globs = [\"%s.+\"]" % lib
text = open("lakefile.toml", encoding="utf-8").read()
if "name = \"%s\"" % lib not in text:
    text += "\n[[lean_lib]]\nname = \"%s\"\n%s\n%s\n" % (lib, globs, opts)
elif globs + "\n" + opts not in text:
    text = text.replace(globs + "\n", globs + "\n" + opts + "\n", 1)
else:
    sys.exit(0)
open("lakefile.toml", "w", encoding="utf-8").write(text)
' "$library" || return 1
}
# Keep Bash's glob order: two historical filenames can map to the same Lean
# module. Feed the paths on stdin so large catalogues never hit the argv limit.
copy_library() {
  local source="$ROOT/$1" library=$2 prefix=$3
  [ -d "$source" ] || return 0
  printf '%s\0' "$source"/*.lean | python3 -I -c '
import os, re, shutil, sys
library, prefix = sys.argv[1:]
for raw in sys.stdin.buffer.read().split(b"\0"):
    if raw and os.path.exists(raw):
        name = os.fsdecode(os.path.basename(raw))[:-5]
        module = prefix + re.sub(r"[^A-Za-z0-9]", "_", name) + ".lean"
        shutil.copyfile(raw, os.path.join(library, module))
' "$library" "$prefix"
}
# Lint limits the submission to its required import and optional Mathlib imports.
# Mathlib and the pinned FormalConjectures cannot depend on our merged libraries.
if ! configure_library reductions OMAReductions || ! configure_library statements OMAStatements; then
  emit fault "could not prepare merged Lean modules"
  exit 2
fi
if [[ $MODULE != Mathlib && $MODULE != FormalConjectures.* ]]; then
  lap stage
  # Keep the full copy as a fallback for unusual historical sources and filename collisions.
  STAGING_ARGS=()
  if [[ ${OMA_CHECK_GIT_SOURCE:-} == 1 ]]; then STAGING_ARGS=(--git); fi
  STAGING_LOG="$(timeout 60 lean --run "$ROOT/tools/oma_stage.lean" "$ROOT" "$MODULE" ${STAGING_ARGS[@]+"${STAGING_ARGS[@]}"} 2>&1)" || {
    printf 'Selective library staging fell back to the full copy: %s\n' "${STAGING_LOG: -1000}" >&2
    if { [[ ${OMA_CHECK_GIT_SOURCE:-} == 1 ]] &&
         ! python3 -I "$ROOT/tools/proof_checkout.py" --full "$FILE"; } ||
       ! copy_library reductions OMAReductions R_ || ! copy_library statements OMAStatements S_; then
      emit fault "could not prepare merged Lean modules" "$STAGING_LOG"
      exit 2
    fi
  }
fi
TYPE="$(field type)"
if [ "$MODULE" != "Mathlib" ]; then
  # Builds only what the submission imports: one problem file, or a chain of merged reductions (seconds to a few
  # minutes when formal-conjectures' libraries come prebuilt, as in CI). 20 minutes, so that with the 30 for the
  # submission itself a check ends with a verdict inside its job's 60-minute limit.
  lap build
  BUILD_DONE=0
  if [ "${OMA_SKIP_BUILD_IF_FRESH:-0}" = 1 ]; then
    OLEAN=".lake/build/lib/lean/${MODULE//./\/}.olean"
    LEAN_TOOLCHAIN_ID="${LEAN_TOOLCHAIN_ID:-unknown}"
    MATHLIB_REV="${MATHLIB_REV:-unknown}"
    STAMP="$ROOT/.oma_build_cache/$(printf '%s|%s|%s' "$LEAN_TOOLCHAIN_ID" "$MATHLIB_REV" "$MODULE" | sha256sum | cut -c1-16).stamp"
    FP="$(oma_build_fingerprint)"
    if [ -f "$OLEAN" ] && [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$FP" ]; then
      BUILD_DONE=1
    fi
  fi
  if [ "$BUILD_DONE" = 0 ]; then
    LOG="$(timeout 1200 lake build "$MODULE" 2>&1)" || { emit fault "could not build imported module $MODULE" "$LOG"; exit 2; }
    if [ "${OMA_SKIP_BUILD_IF_FRESH:-0}" = 1 ]; then
      mkdir -p "$ROOT/.oma_build_cache"
      printf '%s\n' "$FP" > "$STAMP"
    fi
  fi
fi
lap lean
SUB="OMASubmission_$$.lean"
# A problem that asks for a value: audit with the placeholder's value skipped (tools/oma_audit.lean).
SKIP="$(python3 -I -c 'import json,sys;print(" ".join(json.loads(sys.argv[1]).get("skipAxiomsOf") or []))' "$LINT")"
# Statement guard. `theorem OMA.solution : type_of% @X` elaborates with namespace OMA open, so a file that also
# declared its own OMA.X (or, in a reduction, a lemma named X inside its namespace) would prove that instead of the
# catalogue's statement and still pass the axiom audit. This line, appended after the file, re-states the expected
# type with every name taken from the root namespace and checks the submitted theorem against it: if the file proved
# anything else, the file does not compile. (Reported privately by Ryan of Sentria, 28 Nov 2026.)
GUARD="$(python3 -I -c '
import json, sys
d = json.loads(sys.argv[1]); t = d.get("target") or ""; th = d.get("theorem") or ""; ty = d.get("type")
if not t or not th or ty == "statement":
    sys.exit()
root = ("type_of% @_root_." + t[len("type_of% @"):]) if t.startswith("type_of% @") else ("_root_." + t)
if ty == "reduction":
    ns = th[: -len(".main")]
    chain = "".join("_root_.%s.H%d → " % (ns, i) for i in range(1, len(d.get("hypotheses") or []) + 1))
    print("example : %s%s := _root_.%s" % (chain, root, th))
elif d.get("skipAxiomsOf"):
    print("example : _root_.%s = _root_.OMA.answer → %s := _root_.%s" % (d["skipAxiomsOf"][0], root, th))
elif th.endswith(".disproof"):
    print("example : ¬ (%s) := _root_.%s" % (root, th))
else:
    print("example : %s := _root_.%s" % (root, th))
' "$LINT")"
# A secret marker printed right before the axiom report: only output after it is trusted, so nothing the submission
# prints (#eval, IO.println, a custom command) can pose as the report (1 Dec: a forged line passed the audit).
NONCE="OMA_AUDIT_$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
# The audit names every declaration from the root namespace, whatever namespace the file ends in.
ROOT_SKIP=""; for s in $SKIP; do ROOT_SKIP="$ROOT_SKIP _root_.$s"; done
if [ -n "$SKIP" ]; then
  # tools/oma_audit.lean goes right after the imports, so it is elaborated before any declaration of the file; the
  # command that runs it stays at the end. The header is read the way Lean reads it (whitespace, comments, then
  # `import <module>`): if this split disagreed with Lean, the file would not compile.
  { { cat "$ROOT/$FILE" 2>/dev/null || cat "$FILE"; } | python3 -I -c '
import re, sys
src = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
audit = open(sys.argv[1], encoding="utf-8").read()
i, end, n = 0, 0, len(src)
module = re.compile(r"(?:«[^»]*»|[^\s«/-])+")
while i < n:
    if src[i] in " \t\r\n":
        i += 1
    elif src.startswith("--", i):
        j = src.find("\n", i)
        i = n if j < 0 else j + 1
    elif src.startswith("/-", i):
        depth, i = 1, i + 2
        while i < n and depth:
            if src.startswith("-/", i):
                depth, i = depth - 1, i + 2
            elif src.startswith("/-", i):
                depth, i = depth + 1, i + 2
            else:
                i += 1
        if depth:
            break
    elif re.match(r"import[ \t\r\n]", src[i:i + 7]):
        i += 7
        while i < n and src[i] in " \t\r\n":
            i += 1
        m = module.match(src, i)
        if not m:
            break
        i = end = m.end()
    else:
        break
out = src[:end] + "\n" + audit + "\n" + src[end:]
sys.stdout.buffer.write(out.encode("utf-8", "surrogateescape"))
# The line the audit goes after, and how many lines it adds: the log shows the line numbers of the submitted file.
open(sys.argv[2], "w").write("%d %d" % (src[:end].count("\n") + 1, audit.count("\n") + 2))
' "$ROOT/tools/oma_audit.lean" "$SUB.lines"
    printf '\n%s\n#print "%s"\n#oma_axioms _root_.%s skipping%s\n' "$GUARD" "$NONCE" "$THM" "$ROOT_SKIP"; } > "$SUB"
else
  { cat "$ROOT/$FILE" 2>/dev/null || cat "$FILE"; printf '\n%s\n#print "%s"\n#print axioms _root_.%s\n' "$GUARD" "$NONCE" "$THM"; } > "$SUB"
fi
# `lake build` compiles with the package's leanOptions (formal-conjectures: autoImplicit = false), `lake env lean` does
# not. Reductions and statements are later built as libraries for the files that import them: one that compiled here
# only thanks to an auto-bound variable was accepted, then failed to build and blocked every step below it (#126030).
OPTS=(); case "$TYPE" in reduction|statement) OPTS=(-DautoImplicit=false -DrelaxedAutoImplicit=false) ;; esac
# The audit command is the last line of the file and the marker the line before it.
AUDIT_LINE="$(wc -l < "$SUB")"
INSERTED="$(cat "$SUB.lines" 2>/dev/null || echo 0 0)"; rm -f "$SUB.lines"
# Lean's messages come as JSON lines on stdout, each with its file and position; the audit reads only those. Standard
# error is kept apart and only shown in the log.
ERR="OMASubmission_$$.stderr"
MSGS="$(timeout 1800 lake env lean --json ${OPTS[@]+"${OPTS[@]}"} "$SUB" 2>"$ERR")"; RC=$?
lap audit
# The log shown in the verdict, in Lean's usual text format, with the line numbers of the submitted file.
LOG="$(printf '%s\n' "$MSGS" | python3 -I -c '
import json, os, sys
sub, (after, added) = sys.argv[2], map(int, sys.argv[3].split())
out = []
for line in os.fsdecode(sys.stdin.buffer.read()).split("\n"):
    try:
        m = json.loads(line)
        text, sev = m["data"], m["severity"]
        if m.get("caption"):
            text = m["caption"] + ":\n" + text
        if sev != "information":
            line = m["pos"]["line"]
            if added and m["fileName"] == sub and line >= after + added:
                line -= added
            text = "%s:%d:%d: %s: %s" % (m["fileName"], line, m["pos"]["column"], sev, text)
    except (ValueError, KeyError, TypeError):
        text = line
    out.append(text[:-1] if text.endswith("\n") else text)
while out and not out[-1]:
    out.pop()
try:
    err = open(sys.argv[1], "rb").read()
except OSError:
    err = b""
if err:
    out.append(os.fsdecode(err))
sys.stdout.buffer.write(os.fsencode("\n".join(out)))
' "$ERR" "$SUB" "$INSERTED")" || LOG="$MSGS"
# Lean's exit 1 that is the checker's own failure, not the file's: Lean's out-of-memory panic (on standard error, which
# the file cannot write to: IO and #eval are forbidden) or a compiled module (.olean) that is unreadable, or missing
# while its source is in its package (Lean's own message, with the file's private name, which the file cannot know; a
# module that does not exist, no source either, is the file's own error). A fault, tried again, never
# a rejection charged to the author (lib/submitstore.ts isWaste).
INFRA=""
if [ $RC -eq 1 ]; then
  if grep -aqE '^INTERNAL PANIC: out of memory' "$ERR" 2>/dev/null; then INFRA="Lean ran out of memory"
  elif printf '%s\n' "$MSGS" | SUB="$SUB" python3 -I -c '
import glob, json, os, re, sys
# Lean 4.33: "object file \x27<path>\x27 of module <M> does not exist", "failed to read file \x27<path>.olean\x27..."
missing = re.compile(r"^object file \x27(?:([^\x27]*)/)?\.lake/build/lib/lean/([^\x27]*)\.olean\x27 of module \S+ does not exist")
# a whole library not built here (an empty Mathlib cache): "unknown module prefix \x27<Root>\x27" (then the search path)
prefix = re.compile(r"^unknown module prefix \x27\W*(\w+)\W*\x27")
def library(root):
    # a library root the checker provides: Lean\x27s own, or a source tree in this workspace or one of its packages
    if root in ("Init", "Std", "Lean", "Lake"):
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
