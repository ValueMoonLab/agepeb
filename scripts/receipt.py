#!/usr/bin/env python3
"""AGEPEB v2 receipt: make and verify evidence receipts (stdlib only, Python 3.8+)."""

import hashlib
import json
import os
import re
import subprocess
import sys
import time


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def _toolchain_json_path(toolchain_from):
    if not toolchain_from:
        return None
    if os.path.isfile(toolchain_from):
        return toolchain_from
    cand = os.path.join(toolchain_from, "data", "toolchain.json")
    return cand if os.path.isfile(cand) else None


def _normalize_lean(text):
    """'Lean (version 4.33.1, ...)' -> '4.33.1'; 'leanprover/lean4:v4.33.1' -> '4.33.1'."""
    m = re.search(r"version\s+([0-9][^\s,)]*)", text or "")
    if m:
        return m.group(1)
    m = re.search(r":v?([0-9][^\s]*)", text or "")
    if m:
        return m.group(1)
    return (text or "").strip()


def gather_toolchain(toolchain_from=None):
    """Collect toolchain info: lean version, mathlib/fc commits, checker sha256."""
    lean_ver = "unknown"
    tc_path = _toolchain_json_path(toolchain_from)
    if tc_path:
        try:
            with open(tc_path, "r", encoding="utf-8") as f:
                tc = json.load(f)
            lean_ver = tc.get("lean", "unknown")
        except Exception:
            pass
    if lean_ver == "unknown":
        try:
            result = subprocess.run(["lean", "--version"], capture_output=True, text=True, timeout=10)
            if result.returncode == 0 and result.stdout.strip():
                lean_ver = result.stdout.strip().split("\n")[0].strip()
        except Exception:
            pass
    lean_ver = _normalize_lean(lean_ver)

    mathlib_commit = "unknown"
    fc_commit = "unknown"
    if tc_path:
        try:
            with open(tc_path, "r", encoding="utf-8") as f:
                tc = json.load(f)
            mathlib_commit = tc.get("mathlib_commit", "unknown")
            fc_commit = tc.get("fc_commit", "unknown")
        except Exception:
            pass

    checker_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "check.sh")
    checker_sha256 = "unknown"
    if os.path.isfile(checker_path):
        checker_sha256 = sha256_file(checker_path)

    return {
        "lean": lean_ver,
        "mathlib_commit": mathlib_commit,
        "fc_commit": fc_commit,
        "checker_sha256": checker_sha256,
    }


def cmd_make(args):
    """python3 scripts/receipt.py make ..."""
    import argparse
    parser = argparse.ArgumentParser(prog="receipt make")
    parser.add_argument("--claim-id", required=True)
    parser.add_argument("--node-kind", required=True, choices=["proof", "data", "experiment", "literature"])
    parser.add_argument("--verdict", required=True, choices=["accepted", "rejected", "fault"])
    parser.add_argument("--input", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--statement-sha256", default=None)
    parser.add_argument("--attempts", type=int, default=None)
    parser.add_argument("--tokens-draft", type=int, default=None)
    parser.add_argument("--tokens-check", type=int, default=None)
    parser.add_argument("--tokens-total", type=int, default=None)
    parser.add_argument("--axioms", default="", help="comma-separated")
    parser.add_argument("--toolchain-from", default=None)
    parser.add_argument("--env-digest", default=None)

    opts = parser.parse_args(args)

    input_path = opts.input
    if not os.path.isfile(input_path):
        print("ERROR: input file not found: {}".format(input_path), file=sys.stderr)
        return 2

    toolchain = gather_toolchain(opts.toolchain_from)
    input_digest = sha256_file(input_path)

    receipt = {
        "receipt_version": "1",
        "claim_id": opts.claim_id,
        "node_kind": opts.node_kind,
        "created_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "verdict": opts.verdict,
        "input_digest": input_digest,
        "toolchain": toolchain,
    }

    if opts.statement_sha256:
        receipt["statement_sha256"] = opts.statement_sha256

    axioms = [a.strip() for a in opts.axioms.split(",") if a.strip()] if opts.axioms else []
    receipt["axioms"] = axioms

    if opts.attempts is not None:
        receipt["attempts"] = opts.attempts
    else:
        receipt["attempts"] = None

    tokens = {}
    if opts.tokens_draft is not None:
        tokens["draft"] = opts.tokens_draft
    if opts.tokens_check is not None:
        tokens["check"] = opts.tokens_check
    if opts.tokens_total is not None:
        tokens["total"] = opts.tokens_total
    if tokens:
        receipt["tokens"] = tokens

    if opts.env_digest:
        receipt["env_digest"] = opts.env_digest

    with open(opts.out, "w", encoding="utf-8") as f:
        json.dump(receipt, f, ensure_ascii=False, indent=2)
        f.write("\n")

    print("receipt written: {}".format(opts.out))
    return 0


def load_pins(pins_path=None):
    """Load toolchain pins, return dict."""
    if pins_path is None:
        pins_path = os.path.join(
            os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
            "data", "toolchain.json"
        )
    if not os.path.isfile(pins_path):
        return {}
    try:
        with open(pins_path, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return {}


def validate_receipt_schema(receipt_path, schema_dir):
    """Run schema/validate.py against the receipt. Returns (ok, err_text)."""
    validator = os.path.join(schema_dir, "validate.py")
    receipt_schema = os.path.join(schema_dir, "receipt.schema.json")
    if not os.path.isfile(validator) or not os.path.isfile(receipt_schema):
        return False, "schema validator not found"
    try:
        result = subprocess.run(
            ["python3", validator, receipt_schema, receipt_path],
            capture_output=True, text=True, timeout=30
        )
        if result.returncode == 0:
            return True, ""
        else:
            return False, result.stderr.strip() or "schema validation failed"
    except Exception as e:
        return False, "schema validation error: {}".format(e)


def cmd_verify(args):
    """python3 scripts/receipt.py verify <receipt.json> [--input <file>] [--no-run] [--json] [--pins <file>] [--statement <file>]"""
    import argparse
    parser = argparse.ArgumentParser(prog="receipt verify")
    parser.add_argument("receipt")
    parser.add_argument("--input", default=None)
    parser.add_argument("--no-run", action="store_true")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--pins", default=None)
    parser.add_argument("--statement", default=None)

    opts = parser.parse_args(args)

    receipt_path = opts.receipt
    if not os.path.isfile(receipt_path):
        result = {"status": "fault", "reason": "receipt file not found: {}".format(receipt_path)}
        output_result(result, opts.json)
        return 2

    # Load receipt
    try:
        with open(receipt_path, "r", encoding="utf-8") as f:
            receipt = json.load(f)
    except (json.JSONDecodeError, OSError) as e:
        result = {"status": "fault", "reason": "failed to parse receipt: {}".format(e)}
        output_result(result, opts.json)
        return 2

    schema_dir = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "schema")

    # Structural validation
    ok, err_text = validate_receipt_schema(receipt_path, schema_dir)
    if not ok:
        result = {"status": "fault", "reason": "schema validation failed", "details": err_text}
        output_result(result, opts.json)
        return 2

    # Verdict check
    verdict = receipt.get("verdict")
    if verdict != "accepted":
        result = {"status": "rejected", "reason": "verdict is not accepted: {}".format(verdict)}
        output_result(result, opts.json)
        return 1

    # Validate input_digest format: must be 64 hex chars
    input_digest = receipt.get("input_digest", "")
    if not re.match(r'^[0-9a-f]{64}$', input_digest):
        result = {"status": "fault", "reason": "input_digest is not a valid sha256 hex digest"}
        output_result(result, opts.json)
        return 2

    # Resolve input path
    input_path = opts.input
    if input_path is None:
        # Try same dir as receipt, same basename without .json
        base = os.path.splitext(os.path.basename(receipt_path))[0]
        candidate = os.path.join(os.path.dirname(receipt_path), base)
        if os.path.isfile(candidate):
            input_path = candidate

    if input_path is None or not os.path.isfile(input_path):
        result = {"status": "fault", "reason": "input file required for digest verification"}
        output_result(result, opts.json)
        return 2

    actual_digest = sha256_file(input_path)
    if actual_digest != input_digest:
        result = {"status": "fault", "reason": "input_digest mismatch: expected {} got {}".format(input_digest, actual_digest)}
        output_result(result, opts.json)
        return 2

    # H2d: statement_sha256 check for proof nodes
    node_kind = receipt.get("node_kind", "")
    if node_kind == "proof":
        stmt_sha = receipt.get("statement_sha256", "")
        if not re.match(r'^[0-9a-f]{64}$', stmt_sha):
            result = {"status": "fault", "reason": "statement_sha256 is required for proof nodes and must be a 64-char hex digest"}
            output_result(result, opts.json)
            return 2
        if opts.statement:
            if not os.path.isfile(opts.statement):
                result = {"status": "fault", "reason": "statement file not found: {}".format(opts.statement)}
                output_result(result, opts.json)
                return 2
            actual_stmt_sha = sha256_file(opts.statement)
            if actual_stmt_sha != stmt_sha:
                result = {"status": "fault", "reason": "statement_sha256 mismatch: expected {} got {}".format(stmt_sha, actual_stmt_sha)}
                output_result(result, opts.json)
                return 2

    # H2a: Axiom whitelist check; proof nodes must have non-empty axioms
    allowed_axioms = {"propext", "Classical.choice", "Quot.sound"}
    axioms = receipt.get("axioms", [])
    if isinstance(axioms, list):
        if node_kind == "proof" and len(axioms) == 0:
            result = {"status": "axiom_violation", "reason": "proof node must have a non-empty axioms array"}
            output_result(result, opts.json)
            return 3
        bad = [a for a in axioms if a not in allowed_axioms]
        if bad:
            result = {"status": "axiom_violation", "reason": "forbidden axioms: {}".format(", ".join(bad))}
            output_result(result, opts.json)
            return 3
    elif axioms is not None:
        result = {"status": "axiom_violation", "reason": "axioms field is not an array"}
        output_result(result, opts.json)
        return 3

    # H2c: checker_sha256 drift check
    toolchain = receipt.get("toolchain", {})
    receipt_checker_sha = toolchain.get("checker_sha256", "unknown")
    checker_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "check.sh")
    current_checker_sha = "unknown"
    if os.path.isfile(checker_path):
        current_checker_sha = sha256_file(checker_path)
    if receipt_checker_sha == "unknown" or receipt_checker_sha != current_checker_sha:
        result = {"status": "env_drift", "reason": "checker_sha256 mismatch: receipt has {}, current is {}".format(receipt_checker_sha, current_checker_sha)}
        output_result(result, opts.json)
        return 4

    # Env pin drift check
    pins = load_pins(opts.pins)
    for key in ("lean", "mathlib_commit", "fc_commit"):
        pin_val = pins.get(key, "unknown")
        if pin_val and pin_val != "unknown":
            actual = toolchain.get(key, "unknown")
            if actual != pin_val:
                result = {"status": "env_drift", "reason": "{} mismatch: expected {} got {}".format(key, pin_val, actual)}
                output_result(result, opts.json)
                return 4

    # C2: Rerun check (live mode) — actually run check.sh
    rerun_info = {}
    if not opts.no_run:
        checker_sh = os.path.join(os.path.dirname(os.path.abspath(__file__)), "check.sh")
        lean_available = False
        try:
            result_check = subprocess.run(["which", "lean"], capture_output=True, text=True, timeout=5)
            if result_check.returncode == 0 and result_check.stdout.strip():
                lean_available = True
        except Exception:
            pass

        if not lean_available:
            result = {"status": "fault", "reason": "lean not available; rerun with --no-run for static verification", "verify_mode": "static"}
            output_result(result, opts.json)
            return 2

        # Actually run check.sh with a temporary verdict file
        import tempfile
        tmp_verdict = None
        try:
            fd, tmp_verdict = tempfile.mkstemp(suffix=".json", prefix="agepeb_verify_")
            os.close(fd)
            run_result = subprocess.run(
                ["bash", checker_sh, input_path, tmp_verdict],
                capture_output=True, text=True, timeout=1800
            )
            run_rc = run_result.returncode

            if run_rc != 0 and not os.path.isfile(tmp_verdict):
                result = {"status": "fault", "reason": "check.sh failed (rc={}) and produced no verdict file".format(run_rc)}
                output_result(result, opts.json)
                return 2

            if not os.path.isfile(tmp_verdict):
                result = {"status": "fault", "reason": "check.sh produced no verdict file"}
                output_result(result, opts.json)
                return 2

            with open(tmp_verdict, "r", encoding="utf-8") as f:
                verdict_json = json.load(f)

            live_verdict = verdict_json.get("verdict", "")
            if live_verdict != receipt.get("verdict", ""):
                result = {"status": "rejected", "reason": "live verdict {} does not match receipt verdict {}".format(live_verdict, receipt.get("verdict"))}
                output_result(result, opts.json)
                return 1

            # Check axioms consistency
            live_axioms = verdict_json.get("axioms")
            if live_axioms is not None:
                receipt_axioms = set(receipt.get("axioms", []))
                if set(live_axioms) != receipt_axioms:
                    result = {"status": "axiom_violation", "reason": "live axioms {} differ from receipt axioms {}".format(sorted(live_axioms), sorted(receipt_axioms))}
                    output_result(result, opts.json)
                    return 3

            rerun_info["rerun"] = "completed"
            result = {"status": "ok", "verify_mode": "live", "verdict": verdict}
            output_result(result, opts.json)
            return 0

        except subprocess.TimeoutExpired:
            result = {"status": "fault", "reason": "check.sh timed out after 1800s"}
            output_result(result, opts.json)
            return 2
        except Exception as e:
            result = {"status": "fault", "reason": "check.sh execution error: {}".format(e)}
            output_result(result, opts.json)
            return 2
        finally:
            if tmp_verdict and os.path.isfile(tmp_verdict):
                try:
                    os.unlink(tmp_verdict)
                except Exception:
                    pass

    result = {"status": "ok", "verify_mode": "static", "verdict": verdict}
    output_result(result, opts.json)
    return 0


def output_result(result, as_json):
    if as_json:
        print(json.dumps(result, ensure_ascii=False))
    else:
        status = result.get("status", "unknown")
        reason = result.get("reason", "")
        mode = result.get("verify_mode", "")
        print("Receipt verify: {}".format(status))
        if reason:
            print("  reason: {}".format(reason))
        if mode:
            print("  mode: {}".format(mode))


def main():
    if len(sys.argv) < 2:
        print("usage: receipt.py <make|verify> ...", file=sys.stderr)
        return 2

    action = sys.argv[1]
    rest = sys.argv[2:]

    if action == "make":
        return cmd_make(rest)
    elif action == "verify":
        return cmd_verify(rest)
    else:
        print("unknown action: {}".format(action), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
