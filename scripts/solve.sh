#!/usr/bin/env bash
# solve.sh — AgePeb (源砾) driver for a private problem domain.
# Adapted from the internal solve_v2.sh. This is a playbook, not a turnkey binary:
# set NAS_HOST and NAS_ROOT for your own machine-check host before running.
# * 例证回灌: 按题目 id 关键词从 open-math-agents/proofs/ 粗选同题型已过 proof 作 few-shot
# * 并行起草: 同一轮内最多 DRAFT_PARALLEL 个 codex-ds 并行起草不同题目
# * 机检队列: 远端 check 用槽位信号量串行排队 (默认 1 槽; OMA_CHECK_PARALLEL=2 若实测可行)
# * 失败沉淀: 每轮(含失败)把 prompt 摘要 + verdict log 尾 2500 字符写 routes/<id>/NOTES.md 并推 forge 分支
#
# 用法:
#   NAS_HOST='<YOU>@<NAS_HOST>' NAS_ROOT='<NAS_ROOT>' \
#     TASKS_FILE=/path/to/tasks.txt MAX_ROUNDS=2 scripts/solve.sh
#   tasks.txt 每行: <ID>|<PROMPT_FILE>|<FC_SRC_LEAN>
set -u
# V2: AGEPEB_OFFLINE=1 skips network/mirror probe branches
if [[ ${AGEPEB_OFFLINE:-0} == 1 ]]; then
  echo "AGEPEB_OFFLINE=1: solve.sh does not support remote machine checking in offline mode" >&2
  exit 9
fi

NAS_HOST="${NAS_HOST:-<YOU>@<NAS_HOST>}"
NAS_ROOT="${NAS_ROOT:-<NAS_ROOT>}"
OMA="$NAS_ROOT/open-math-agents"
FC="$NAS_ROOT/formal-conjectures"
FORGE="$NAS_ROOT/forge-work"
OMA_OWNER="${OMA_OWNER:-<forge-owner>}"
OMA_REPO="${OMA_REPO:-<forge-repo>}"
FORGE_HTTP="${FORGE_HTTP:-http://localhost:3000}"

# Path the prompt tells codex to write, before solve.sh rewrites it to the real output file.
# A workstation absolute path must never be embedded here; the default is resolved after LOGDIR.
AGENT_PROOF_MARK="${AGENT_PROOF_MARK:-}"

TASKS_FILE="${TASKS_FILE:-$HOME/qora-science/tasks.txt}"
MAX_ROUNDS="${MAX_ROUNDS:-3}"
DRAFT_PARALLEL="${DRAFT_PARALLEL:-2}"
CHECK_PARALLEL="${OMA_CHECK_PARALLEL:-1}"
CODEX_PROFILE="${CODEX_PROFILE:-}"
CODEX_MODEL="${CODEX_MODEL:-}"
CODEX_TIMEOUT="${CODEX_TIMEOUT:-1800}"
SKIP_BUILD="${OMA_SKIP_BUILD_IF_FRESH:-1}"
LOGDIR="${LOGDIR:-$HOME/qora-science}"
RUN_TS="$(date +%Y%m%d_%H%M%S)"
MAINLOG="$LOGDIR/solve_${RUN_TS}.log"
mkdir -p "$LOGDIR/drafts" "$LOGDIR/routes"
if [ -z "$AGENT_PROOF_MARK" ]; then
  AGENT_PROOF_MARK="$LOGDIR/agent_proof.lean"
fi
LOCKDIR="$(mktemp -d "$LOGDIR/.locks.XXXXXX")" || { echo "FATAL: cannot create lock directory under $LOGDIR" >&2; exit 2; }
ROUTE_PUSH_FAILED=0

log()  { echo "[$(date +%H:%M:%S)] $*" | tee -a "$MAINLOG"; }
safe() { printf '%s%s' "$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '_')" "$$"; }

# ---------- 嵌套 codex 的隔离目录 ----------
CODEX_HOME="${OMA_CODEX_HOME:-$(mktemp -d /tmp/oma-codex-home.XXXXXX)}"
XDG_RUNTIME_DIR="${OMA_XDG_RUNTIME_DIR:-/tmp/oma-codex-xdg}"
export CODEX_HOME XDG_RUNTIME_DIR
ensure_codex_home() {
  [ -L "$CODEX_HOME" ] && { echo "FATAL: CODEX_HOME must not be a symlink: $CODEX_HOME" >&2; return 1; }
  mkdir -p "$CODEX_HOME" "$XDG_RUNTIME_DIR"
  chmod 700 "$CODEX_HOME" "$XDG_RUNTIME_DIR" 2>/dev/null || true
  for cf in "$HOME/.codex"/*.config.toml "$HOME/.codex"/config.toml; do
    [ -f "$cf" ] || continue
    [ -f "$CODEX_HOME/$(basename "$cf")" ] || cp "$cf" "$CODEX_HOME/" 2>/dev/null || true
  done
}

# ---------- 例证回灌 ----------
fewshot_block() {
  local id="$1"
  local picks
  picks="$(ssh -o ConnectTimeout=20 "$NAS_HOST" /bin/bash -s "$id" "$OMA" <<'REMOTE_FS'
set -u
ID="$1"; OMA_REMOTE="$2"
cd "$OMA_REMOTE" || exit 9
find proofs -maxdepth 1 -name '*.lean' -printf '%f\n' |
  awk -v id="$ID" '
    BEGIN { n=split(id, parts, /[^A-Za-z0-9]+/); for (i=1;i<=n;i++) if (length(parts[i])>=3) pats[tolower(parts[i])]=1 }
    { fl=tolower($0); if (fl==tolower(id)".lean") next; if (fl ~ /\.r[0-9]+/ && fl ~ /\.h[0-9]+/) next; if (!length(pats)) next; s=0; for (p in pats) if (index(fl,p)>0) s++; if (s>0) print s,$0 }
  ' | sort -rn 2>/dev/null | head -2
REMOTE_FS
  )"
  [ -n "$picks" ] || return 0
  local out="" entry f content
  while IFS= read -r entry; do
    f="${entry#* }"
    [ -n "$f" ] || continue
    if ! [[ "$f" =~ ^[A-Za-z0-9._-]+$ ]]; then
      log "fewshot WARN: dropping non-whitelisted proof name: $f"
      continue
    fi
    content="$(ssh -o ConnectTimeout=20 "$NAS_HOST" "cat -- '$OMA/proofs/$f' 2>/dev/null | head -c 8000")"
    [ -n "$content" ] || continue
    out="$out
### similar solved proof (style reference): $f
\`\`\`lean
$content
\`\`\`
"
  done <<< "$picks"
  printf '%s' "$out"
}

# ---------- 起草 ----------
draft_one() {
  local id="$1" round="$2" prompt_file="$3" fc_src="$4"
  local out="$LOGDIR/drafts/$id.lean"
  local prompt_out="$LOGDIR/drafts/$id.prompt.txt"
  local base full fsum
  local -i rc=1
  # 题源文件先同步到本机
  if [ -n "$fc_src" ]; then
    mkdir -p "$LOGDIR/fc"
    scp -q "$NAS_HOST:$FC/$fc_src" "$LOGDIR/fc/$(basename "$fc_src")" 2>/dev/null || true
  fi
  base="$(cat "$prompt_file")"
  base="$(printf '%s\n' "$base" | sed "s#$AGENT_PROOF_MARK#$out#g")"
  if [ "$round" -gt 1 ] && [ -s "$LOGDIR/drafts/$id.feedback.txt" ]; then
    base="$base

PREVIOUS ATTEMPT FAILED kernel/check feedback (fix exactly these errors, rewrite the whole file to $out):
$(tail -c 2500 "$LOGDIR/drafts/$id.feedback.txt")"
  fi
  full="$base
$(fewshot_block "$id")"
  printf '%s\n' "$full" > "$prompt_out"
  head -c 400 "$prompt_out" > "$LOGDIR/drafts/$id.prompt.summary" 2>/dev/null || true
  rm -f "$out"
  ensure_codex_home
  if timeout "$CODEX_TIMEOUT" codex-ds exec --skip-git-repo-check -C "$LOGDIR" -c 'approval_policy="never"' --sandbox danger-full-access \
      ${CODEX_PROFILE:+-p "$CODEX_PROFILE"} ${CODEX_MODEL:+-m "$CODEX_MODEL"} \
      -o "$LOGDIR/drafts/$id.reply.txt" </dev/null "$full" >>"$LOGDIR/drafts/$id.codex.log" 2>&1; then
    rc=0
  else
    rc=$?
    log "draft $id round $round: codex-ds exit=$rc"
  fi
  if [ ! -s "$out" ]; then
    rc=9
    log "draft $id round $round: codex-ds produced no draft file (rc=9)"
  fi
  return $rc
}

# ---------- 机检(rename-aside; 验后必还原) ----------
SLOT=""
SLOT_FD=""
acquire_slot() {
  local i fd
  for i in $(seq 0 $((CHECK_PARALLEL - 1))); do
    exec {fd}>"$LOCKDIR/check_slot_$i.lock" 2>/dev/null || continue
    if flock -w 120 "$fd" 2>/dev/null; then
      SLOT="$i"
      SLOT_FD="$fd"
      return 0
    fi
    exec {fd}>&- 2>/dev/null || true
  done
  SLOT=""
  SLOT_FD=""
  return 1
}
release_slot() {
  if [ -n "${SLOT_FD:-}" ]; then
    flock -u "$SLOT_FD" 2>/dev/null || true
    exec {SLOT_FD}>&- 2>/dev/null || true
  fi
  SLOT=""
  SLOT_FD=""
}

check_one() {
  local id="$1" leanfile="$2"
  if ! acquire_slot; then
    echo "VERDICT=fault"
    echo "REASON=check slots unavailable (flock timeout)"
    echo "CHECK_RC=1"
    return 1
  fi
  local vname draft_name
  vname="$(mktemp -u verdict_XXXXXX.json)"
  draft_name="$(mktemp -u oma_draft_XXXXXX.lean)"
  local verdict_out=""
  if ! scp -q "$leanfile" "$NAS_HOST:/tmp/$draft_name"; then
    release_slot
    echo "VERDICT=fault"
    echo "REASON=scp to remote host failed"
    echo "CHECK_RC=1"
    return 1
  fi
  verdict_out="$(
    ssh -o ConnectTimeout=20 "$NAS_HOST" /bin/bash -s "$id" "$OMA" "$FC" "$SKIP_BUILD" "$vname" "$draft_name" <<'REMOTE'
set -u
ID="$1"; OMA_REMOTE="$2"; FC_REMOTE="$3"; SKIP_BUILD_REMOTE="$4"; VNAME="$5"; DNAME="$6"
SID="$(printf '%s' "$ID" | tr -c 'A-Za-z0-9' '_')"
export PATH="$HOME/.elan/bin:$PATH"
cd "$OMA_REMOTE" || exit 9
rm -f "/tmp/$VNAME"
P="proofs/$ID.lean"
D="/tmp/$DNAME"
aside="proofs/$ID.lean.bak"
moved=0
trap 'rm -f "$P"; if [ "$moved" = 1 ] && [ -e "$aside" ]; then mv -f "$aside" "$P"; fi' EXIT
if [ -e "$P" ]; then
  if [ -e "$aside" ]; then aside="proofs/$ID.lean.bak.$$"; fi
  mv "$P" "$aside"; moved=1
fi
cp "$D" "$P"
check_rc=0
ERR="$(mktemp -u /tmp/check_stderr_XXXXXX.txt)"
OMA_FC="$FC_REMOTE" OMA_SKIP_BUILD_IF_FRESH="$SKIP_BUILD_REMOTE" timeout 3300 bash tools/check.sh "$P" "/tmp/$VNAME" 2>"$ERR" || check_rc=$?
rm -f "$P"
if [ "$moved" = 1 ] && [ -e "$aside" ]; then mv -f "$aside" "$P"; fi
if [ -f "/tmp/$VNAME" ]; then
  python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print("VERDICT="+d.get("verdict","fault"));print("REASON="+d.get("reason",""));print("LOG="+d.get("log","")[-2500:])' "/tmp/$VNAME"
else
  echo "VERDICT=fault"; echo "REASON=no verdict file (check_rc=$check_rc)"
fi
echo "CHECK_RC=$check_rc"
REMOTE
  )"
  release_slot
  printf '%s\n' "$verdict_out"
}

# ---------- 失败沉淀 + forge 推送 ----------
push_route_notes() {
  local id="$1"
  local branch="routes/$id"
  local notes="$LOGDIR/routes/$id/NOTES.md"
  [ -s "$notes" ] || return 0
  local lockfile="$LOCKDIR/route.lock"
  local rf=""
  exec {rf}>"$lockfile" 2>/dev/null || { log "route push: cannot open lock file $lockfile"; return 1; }
  if ! flock -w 120 "$rf" 2>/dev/null; then
    log "route push: flock timeout on $lockfile"
    exec {rf}>&- 2>/dev/null || true
    return 1
  fi
  local wt=""
  wt="$(ssh -o ConnectTimeout=20 "$NAS_HOST" /bin/bash -s "$branch" "$FORGE" <<'REMOTE'
set -u
BR="$1"; FW="$2"
cd "$FW" || exit 9
git fetch -q origin >/dev/null 2>&1 || exit 9
if git show-ref --verify --quiet "refs/heads/$BR"; then
  git branch -f "$BR" "origin/$BR" >/dev/null 2>&1 || exit 10
elif git show-ref --verify --quiet "refs/remotes/origin/$BR"; then
  git branch "$BR" "origin/$BR" >/dev/null 2>&1 || exit 10
else
  git branch "$BR" origin/main >/dev/null 2>&1 || exit 10
fi
WT="$(mktemp -d /tmp/oma_route_XXXX)"
git worktree add -q "$WT" "$BR" >/dev/null 2>&1 || exit 11
printf '%s' "$WT"
REMOTE
  )"
  if [ -z "$wt" ]; then
    flock -u "$rf" 2>/dev/null || true; exec {rf}>&- 2>/dev/null || true
    echo "route push FAILED (worktree create)"
    return 1
  fi
  ssh -o ConnectTimeout=20 "$NAS_HOST" /bin/bash -s "$wt" "$id" <<'REMOTE'
set -u
WT="$1"; ID="$2"
mkdir -p "$WT/routes/$ID"
REMOTE
  if ! scp -q "$notes" "$NAS_HOST:$wt/routes/$id/NOTES.md"; then
    ssh -o ConnectTimeout=20 "$NAS_HOST" "cd '$FORGE' && git worktree remove --force '$wt' 2>/dev/null || true"
    flock -u "$rf" 2>/dev/null || true; exec {rf}>&- 2>/dev/null || true
    echo "route push FAILED (scp)"
    return 1
  fi
  local push_out
  local push_rc=0
  push_out="$(ssh -o ConnectTimeout=20 "$NAS_HOST" /bin/bash -s "$wt" "$branch" "$id" <<'REMOTE'
set -u
WT="$1"; BR="$2"; ID="$3"
cd "$WT" || exit 9
git add "routes/$ID/NOTES.md"
git -c user.name=oma-solver -c user.email=oma-solver@users.noreply commit -qm "route notes: $ID"
git push -q origin "HEAD:refs/heads/$BR" 2>&1 | tail -2
printf 'ROUTE_BRANCH=%s\n' "$BR"
REMOTE
  )" || push_rc=$?
  ssh -o ConnectTimeout=20 "$NAS_HOST" "cd '$FORGE' && git worktree remove --force '$wt' 2>/dev/null || true"
  flock -u "$rf" 2>/dev/null || true; exec {rf}>&- 2>/dev/null || true
  if [ "$push_rc" -ne 0 ]; then
    echo "route push FAILED (commit/push): $push_out"
    return 1
  fi
  echo "route pushed: $branch"
  return 0
}

append_notes() {
  local id="$1" round="$2" verdict="$3" logtail="$4"
  local notes="$LOGDIR/routes/$id/NOTES.md"
  mkdir -p "$(dirname "$notes")"
  {
    echo "## Round $round  ($(date '+%F %T'))"
    echo "verdict: $verdict"
    echo "Prompt summary (first 400 chars):"
    head -c 400 "$LOGDIR/drafts/$id.prompt.txt" 2>/dev/null
    echo
    echo "Verdict log tail (last 2500 chars):"
    printf '%s\n' "$logtail"
    echo
  } >> "$notes"
}

# ---------- 主流程 ----------
main() {
  [ -f "$TASKS_FILE" ] || { echo "need $TASKS_FILE" >&2; exit 2; }
  [ "$CHECK_PARALLEL" -ge 1 ] || { echo "OMA_CHECK_PARALLEL must be >=1" >&2; exit 2; }
  [ "$DRAFT_PARALLEL" -ge 1 ] || { echo "DRAFT_PARALLEL must be >=1" >&2; exit 2; }
  local -a IDs=(); local -a PROMPTS=(); local -a SRCS=()
  local -A STATE=() FEEDBACK=()   # STATE: done/accepted/failed
  local line id pr src
  while IFS='|' read -r id pr src; do
    [ -n "${id:-}" ] || continue
    [[ "$id" =~ ^[A-Za-z0-9._-]+$ ]] || { log "skip bad id: $id"; continue; }
    IDs+=("$id"); PROMPTS+=("$pr"); SRCS+=("$src")
    STATE["$id"]="running"; FEEDBACK["$id"]=""
  done < "$TASKS_FILE"
  log "tasks: ${#IDs[@]}  max_rounds=$MAX_ROUNDS  draft_parallel=$DRAFT_PARALLEL  check_parallel=$CHECK_PARALLEL  skip_build=$SKIP_BUILD  profile=${CODEX_PROFILE:-default}"

  local -i round
  for (( round=1; round<=MAX_ROUNDS; round++ )); do
    log "=== round $round START ==="
    local -a active=()
    local idx
    for idx in "${!IDs[@]}"; do
      [ "${STATE["${IDs[$idx]}"]}" = "running" ] && active+=("$idx")
    done
    [ "${#active[@]}" -eq 0 ] && { log "no active task, stop"; break; }

    # 并行起草
    local -i running=0
    for idx in "${active[@]}"; do
      while [ "$running" -ge "$DRAFT_PARALLEL" ]; do
        wait -n
        running=$((running-1))
      done
      local id="${IDs[$idx]}"
      log "draft launch: $id round $round"
      draft_one "$id" "$round" "${PROMPTS[$idx]}" "${SRCS[$idx]}" &
      running=$((running+1))
    done
    wait

    # 串行/限并发机检
    for idx in "${active[@]}"; do
      local id="${IDs[$idx]}"
      local lf="$LOGDIR/drafts/$id.lean"
      if [ ! -s "$lf" ]; then
        log "draft empty: $id round $round"
        STATE["$id"]="failed"
        append_notes "$id" "$round" "no-output" "codex-ds produced no file"
        if push_route_notes "$id"; then :; else ROUTE_PUSH_FAILED=$((ROUTE_PUSH_FAILED+1)); log "route push failed: $id"; fi
        continue
      fi
      local vout
      vout="$(check_one "$id" "$lf")"
      local verdict reason check_rc logtail
      verdict="$(printf '%s\n' "$vout" | sed -n 's/^VERDICT=//p' | head -1)"
      reason="$(printf '%s\n' "$vout" | sed -n 's/^REASON=//p' | head -1)"
      check_rc="$(printf '%s\n' "$vout" | sed -n 's/^CHECK_RC=//p' | head -1)"
      logtail="$(printf '%s\n' "$vout" | sed -n 's/^LOG=//p' | tail -c 2500)"
      if [ "$verdict" = "accepted" ] && [ "${check_rc:-x}" != "0" ]; then
        log "check $id round $round: accepted downgraded to fault: CHECK_RC=$check_rc (stale-verdict)"
        verdict="fault"
        reason="stale-verdict (CHECK_RC=${check_rc:-x})"
      fi
      echo "$vout" >> "$MAINLOG"
      log "check $id round $round -> ${verdict:-fault}"
      append_notes "$id" "$round" "${verdict:-fault}: ${reason:-?}" "$logtail"
      if [ "$verdict" = "accepted" ]; then
        STATE["$id"]="accepted"
        cp "$lf" "$LOGDIR/drafts/$id.accepted.lean"
        log "ACCEPTED $id at round $round"
      else
        printf '%s\n' "$vout" > "$LOGDIR/drafts/$id.feedback.txt"
      fi
      if push_route_notes "$id"; then :; else ROUTE_PUSH_FAILED=$((ROUTE_PUSH_FAILED+1)); log "route push failed: $id"; fi
      if [ "$verdict" = "accepted" ]; then break; fi   # 本题完成
    done
  done

  local ok=0 fail=0
  for idx in "${!IDs[@]}"; do
    if [ "${STATE["${IDs[$idx]}"]}" = "accepted" ]; then ok=$((ok+1)); else fail=$((fail+1)); fi
  done
  log "=== DONE accepted=$ok failed=$fail route_push_failed=$ROUTE_PUSH_FAILED log=$MAINLOG ==="
  [ "$fail" -eq 0 ] && exit 0 || exit 1
}

main "$@"
