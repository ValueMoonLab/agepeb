#!/usr/bin/env python3
"""AGEPEB v2 non-Lean node verifier (stdlib only, Python 3.8+)."""

import hashlib
import json
import os
import re
import sys


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def safe_artifact_path(node_dir, artifact_rel):
    """Resolve artifact path safely. Reject absolute paths, .. segments, and escapes."""
    if os.path.isabs(artifact_rel):
        return None, "artifact path must not be absolute"
    if ".." in artifact_rel.split(os.sep):
        return None, "artifact path must not contain .."
    artifact_path = os.path.join(node_dir, artifact_rel)
    artifact_real = os.path.realpath(artifact_path)
    node_dir_real = os.path.realpath(node_dir)
    if not artifact_real.startswith(node_dir_real + os.sep) and artifact_real != node_dir_real:
        return None, "artifact path escapes node directory"
    return artifact_real, None


def count_rows(path, kind):
    """Count rows in a data file: csv lines-1, jsonl lines, json array length."""
    if kind == "csv":
        with open(path, "r", encoding="utf-8") as f:
            return sum(1 for _ in f) - 1  # minus header
    elif kind == "jsonl":
        with open(path, "r", encoding="utf-8") as f:
            return sum(1 for line in f if line.strip())
    elif kind == "json":
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data, list):
            return len(data)
        else:
            return 1
    return 0


def verify_data(node, node_dir):
    ensures = node.get("ensures", {})
    artifact_rel = node.get("artifact", "")
    artifact_path, err = safe_artifact_path(node_dir, artifact_rel)
    if err:
        return False, err

    if not os.path.isfile(artifact_path):
        return False, "artifact not found: {}".format(artifact_rel)

    # schema_hash check
    schema_hash = ensures.get("schema_hash", "")
    if schema_hash:
        algo, _, expected = schema_hash.partition(":")
        if algo == "sha256":
            actual = sha256_file(artifact_path)
            if actual != expected:
                return False, "schema_hash mismatch: expected {} got {}".format(expected, actual)

    # min_rows check
    min_rows = ensures.get("min_rows")
    if min_rows is not None:
        # Determine format from extension
        ext = os.path.splitext(artifact_rel)[1].lower()
        if ext == ".csv":
            fmt = "csv"
        elif ext == ".jsonl":
            fmt = "jsonl"
        elif ext == ".json":
            fmt = "json"
        else:
            fmt = "jsonl"
        actual_rows = count_rows(artifact_path, fmt)
        if actual_rows < min_rows:
            return False, "min_rows not met: {} < {}".format(actual_rows, min_rows)

    return True, "data node verified"


def verify_experiment(node, node_dir):
    ensures = node.get("ensures", {})
    artifact_rel = node.get("artifact", "")
    artifact_path, err = safe_artifact_path(node_dir, artifact_rel)
    if err:
        return False, err

    if not os.path.isfile(artifact_path):
        return False, "artifact not found: {}".format(artifact_rel)

    output_sha256 = ensures.get("output_sha256", "")
    if output_sha256:
        actual = sha256_file(artifact_path)
        if actual != output_sha256:
            return False, "output_sha256 mismatch: expected {} got {}".format(output_sha256, actual)

    seed = ensures.get("seed")
    if seed is None:
        return False, "experiment node missing seed in ensures"

    env_digest = ensures.get("env_digest")
    if env_digest is None:
        return False, "experiment node missing env_digest in ensures"

    return True, "experiment node verified"


DOI_RE = re.compile(r"^10\.\d{4,}/[^\s]+$")
ARXIV_RE = re.compile(r"^\d{4}\.\d{4,}(v\d+)?$")
ISBN_RE = re.compile(r"^\d{1,5}-\d{1,7}-\d{1,7}-[\dXx]$|^\d{9}[\dXx]$|^\d{13}$")


def verify_literature(node, node_dir, online=False):
    ensures = node.get("ensures", {})
    id_kind = ensures.get("id_kind")
    identifier = ensures.get("identifier", "")

    if not id_kind or not identifier:
        return False, "literature node missing id_kind or identifier"

    if id_kind == "doi":
        if not DOI_RE.match(identifier):
            return False, "invalid DOI format: {}".format(identifier)
    elif id_kind == "arxiv":
        if not ARXIV_RE.match(identifier):
            return False, "invalid arXiv format: {}".format(identifier)
    elif id_kind == "isbn":
        cleaned = identifier.replace("-", "").replace(" ", "")
        if not ISBN_RE.match(cleaned) and not ISBN_RE.match(identifier):
            return False, "invalid ISBN format: {}".format(identifier)
    else:
        return False, "unknown id_kind: {}".format(id_kind)

    return True, "literature node verified (offline format check)"


def main():
    import argparse
    parser = argparse.ArgumentParser(prog="node_verify")
    parser.add_argument("node_path")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--online", action="store_true")

    opts = parser.parse_args()

    node_path = opts.node_path
    if not os.path.isfile(node_path):
        result = {"verdict": "rejected", "reason": "node file not found"}
        if opts.json:
            print(json.dumps(result))
        else:
            print("node_verify: rejected: node file not found")
        return 1

    try:
        with open(node_path, "r", encoding="utf-8") as f:
            node = json.load(f)
    except (json.JSONDecodeError, OSError) as e:
        result = {"verdict": "rejected", "reason": "invalid JSON: {}".format(e)}
        if opts.json:
            print(json.dumps(result))
        else:
            print("node_verify: rejected: invalid JSON: {}".format(e))
        return 1

    # Basic structure
    node_kind = node.get("node_kind")
    if node_kind not in ("data", "experiment", "literature"):
        result = {"verdict": "rejected", "reason": "invalid or missing node_kind"}
        if opts.json:
            print(json.dumps(result))
        else:
            print("node_verify: rejected: invalid node_kind: {}".format(node_kind))
        return 1

    if not node.get("id"):
        result = {"verdict": "rejected", "reason": "missing id"}
        if opts.json:
            print(json.dumps(result))
        else:
            print("node_verify: rejected: missing id")
        return 1

    node_dir = os.path.dirname(os.path.abspath(node_path))

    ok = False
    reason = ""

    if node_kind == "data":
        ok, reason = verify_data(node, node_dir)
    elif node_kind == "experiment":
        ok, reason = verify_experiment(node, node_dir)
    elif node_kind == "literature":
        ok, reason = verify_literature(node, node_dir, online=opts.online)

    result = {"verdict": "accepted" if ok else "rejected", "node_kind": node_kind, "reason": reason}
    if opts.json:
        print(json.dumps(result))
    else:
        print("node_verify: {}: {} ({})".format("accepted" if ok else "rejected", node.get("id", "?"), reason))

    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
