# Architecture: four layers

AgePeb loops over four layers. Each layer runs on hardware you control, and each boundary is a plain file or a git branch, so the loop stays auditable.

## 1. Problem source -> draft

A pinned `formal-conjectures` checkout provides the statement modules (`OMAStatements`, `OMAReductions`) and the pinned `lakefile.toml`. You also keep `tasks.txt` lines of `<ID>|<PROMPT_FILE>|<FC_SRC_LEAN>`. The driver copies the relevant source statement down, appends a few-shot block picked from already-verified proofs, and asks `codex-ds` to write the proof file.

Permissions: the source checkout is read-only for the driver. Anything the draft pass writes lands under `$LOGDIR/drafts/`.

## 2. Draft -> machine check

The driver stages the new proof on the checker host and runs `scripts/check.sh` through the rename-aside protocol: the existing `proofs/<id>.lean`, if any, is moved aside, the candidate is checked, then the original is always restored. A per-slot `flock` lock under `$LOGDIR/.locks.XXXXXX` serializes checks.

What `check.sh` enforces: the Lean kernel must accept the file, `sorry` and `native_decide` are rejected, and the axiom report must stay within `propext`, `Classical.choice`, `Quot.sound`.

## 3. Machine check -> ledger

The verdict (and the tail of the compiler log) become a route note at `$LOGDIR/routes/<id>/NOTES.md`, pushed to a `routes/<id>` branch in a forge worktree. Accepted drafts are copied to `$LOGDIR/drafts/<id>.accepted.lean` for your own archive.

## 4. Ledger -> next draft

The next round reads `$LOGDIR/drafts/<id>.feedback.txt` for rejected attempts, feeds the kernel errors back into the prompt, and repeats until `MAX_ROUNDS` is exhausted.

## Dependencies

- Lean 4 toolchain (`lake`, `lean`) with a prebuilt Mathlib cache.
- `formal-conjectures` (Apache-2.0) and `open-math-agents` (Apache-2.0) check tooling.
- `codex-ds` on the drafting machine.
- `ssh`/`scp` between the drafting machine and the checker host.

Do not rebuild the Mathlib cache on the checker host by default; `OMA_SKIP_BUILD_IF_FRESH=1` (the script's default) fingerprints the build inputs and skips replay-only builds.

## V2: receipt & independent re-verification

V2 adds an evidence layer on top of the four-layer loop. Every accepted proof, data node, experiment, or literature reference can now produce a signed receipt (`scripts/receipt.py make`) that captures:

- the sha256 of the input artifact
- the toolchain state (Lean version, mathlib commit, checker sha256)
- the declared axioms
- token and attempt counts

Anyone with the receipt and the input file can independently re-verify (`scripts/receipt.py verify`) without trusting the original runner. The verify step checks structural validity (JSON Schema), digest match, axiom whitelist, and environment pin drift. Non-Lean nodes (data, experiment, literature) get deterministic offline contracts (`scripts/node_verify.py`). Offline mode (`AGEPEB_OFFLINE=1`) guarantees no network calls during verification.
