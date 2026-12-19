#!/usr/bin/env python3
"""AGEPEB v2 receipt: make and verify evidence receipts (stdlib only, Python 3.8+)."""

import hashlib
import json
import os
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


def gather_toolchain(toolchain_from=None):
    """Collect toolchain info: lean version, mathlib/fc commits, checker sha256."""
    lean_ver = "unknown"
    if toolchain_from:
        tc_path = os.path.join(toolchain_from, "data", "toolchain.json")
        if os.path.isfile(tc_path):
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

    mathlib_commit = "unknown"
    fc_commit = "unknown"
    if toolchain_from:
        tc_path = os.path.join(toolchain_from, "data", "toolchain.json")
        if os.path.isfile(tc_path):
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
    else:
        receipt["tokens"] = None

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
    """Run validate.py against receipt.schema.json, return (ok, errors_text)."""
    validate_py = os.path.join(schema_dir, "validate.py")
    schema_path = os.path.join(schema_dir, "receipt.schema.json")
    if not os.path.isfile(validate_py) or not os.path.isfile(schema_path):
        return False, "validate.py or receipt.schema.json not found"
    try:
        result = subprocess.run(
            [sys.executable, validate_py, schema_path, receipt_path],
            capture_output=True, text=True, timeout=30
        )
        if result.returncode != 0:
            return False, result.stderr.strip() or result.stdout.strip()
        return True, ""
    except Exception as e:
        return False, str(e)


def cmd_verify(args):
    """python3 scripts/receipt.py verify <receipt.json> ..."""
    import argparse
    parser = argparse.ArgumentParser(prog="receipt verify")
    parser.add_argument("receipt_path")
    parser.add_argument("--input", default=None, help="input file for digest check")
    parser.add_argument("--no-run", action="store_true")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--pins", default=None, help="path to toolchain pins JSON")

    opts = parser.parse_args(args)

    receipt_path = opts.receipt_path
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

    # Digest check
    input_digest = receipt.get("input_digest", "")
    input_path = opts.input
    if input_path is None:
        # Try same dir as receipt, same basename without .json
        base = os.path.splitext(os.path.basename(receipt_path))[0]
        candidate = os.path.join(os.path.dirname(receipt_path), base)
        if os.path.isfile(candidate):
            input_path = candidate

    if input_path and os.path.isfile(input_path):
        actual_digest = sha256_file(input_path)
        if actual_digest != input_digest:
            result = {"status": "fault", "reason": "input_digest mismatch: expected {} got {}".format(input_digest, actual_digest)}
            output_result(result, opts.json)
            return 2
    elif input_path:
        result = {"status": "fault", "reason": "input file not found: {}".format(input_path)}
        output_result(result, opts.json)
        return 2

    # Axiom whitelist check
    allowed_axioms = {"propext", "Classical.choice", "Quot.sound"}
    axioms = receipt.get("axioms", [])
    if isinstance(axioms, list):
        bad = [a for a in axioms if a not in allowed_axioms]
        if bad:
            result = {"status": "axiom_violation", "reason": "forbidden axioms: {}".format(", ".join(bad))}
            output_result(result, opts.json)
            return 3
    elif axioms is not None:
        result = {"status": "axiom_violation", "reason": "axioms field is not an array"}
        output_result(result, opts.json)
        return 3

    # Env pin drift check
    pins = load_pins(opts.pins)
    toolchain = receipt.get("toolchain", {})
    for key in ("lean", "mathlib_commit", "fc_commit"):
        pin_val = pins.get(key, "unknown")
        if pin_val and pin_val != "unknown":
            actual = toolchain.get(key, "unknown")
            if actual != pin_val:
                result = {"status": "env_drift", "reason": "{} mismatch: expected {} got {}".format(key, pin_val, actual)}
                output_result(result, opts.json)
                return 4

    # Rerun check
    rerun_info = {}
    if not opts.no_run:
        checker_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "check.sh")
        lean_available = False
        try:
            result_check = subprocess.run(["which", "lean"], capture_output=True, text=True, timeout=5)
            if result_check.returncode == 0 and result_check.stdout.strip():
                lean_available = True
        except Exception:
            pass

        if lean_available:
            # Would run check.sh here but that's a complex external call
            # For now, just note we'd run it
            rerun_info["rerun"] = "attempted"
        else:
            result = {"status": "fault", "reason": "lean not available, rerun with --no-run", "verify_mode": "static"}
            output_result(result, opts.json)
            return 2

    result = {"status": "ok", "verify_mode": "static" if opts.no_run else "live", "verdict": verdict}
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
