#!/usr/bin/env python3
"""AGEPEB v2 ledger report: difficulty/cost table from JSONL (stdlib only, Python 3.8+)."""

import json
import sys


def main():
    if len(sys.argv) < 2:
        print("usage: ledger_report.py <ledger.jsonl> [--out <md>]", file=sys.stderr)
        return 2

    ledger_path = sys.argv[1]
    out_path = None
    if len(sys.argv) >= 4 and sys.argv[2] == "--out":
        out_path = sys.argv[3]

    rows = []
    with open(ledger_path, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                rows.append(json.loads(line))
            except json.JSONDecodeError:
                continue

    # Detect format: v2 (has "difficulty") or legacy (pool_cum.jsonl)
    has_difficulty = any("difficulty" in r for r in rows)

    # Normalize
    entries = []
    for r in rows:
        eid = r.get("id", "?")
        if has_difficulty:
            difficulty = r.get("difficulty", "unknown")
            attempts = r.get("attempts", 0)
            verdict = r.get("verdict", "rejected")
            accepted = (verdict == "accepted")
            tokens = r.get("tokens")
        else:
            # Legacy: pool_cum.jsonl format
            difficulty = r.get("difficulty", "unknown")
            attempts = r.get("attempts", 0)
            compile_status = r.get("compile", "FAIL")
            accepted = (compile_status == "PASS" or compile_status == "pass")
            tokens = r.get("tokens")
        entries.append({
            "id": eid,
            "difficulty": difficulty,
            "attempts": attempts,
            "accepted": accepted,
            "tokens": tokens,
        })

    total = len(entries)
    accepted_count = sum(1 for e in entries if e["accepted"])
    first_pass = sum(1 for e in entries if e["accepted"] and e["attempts"] == 1)

    # Group by difficulty
    groups = {}
    for e in entries:
        d = e["difficulty"]
        if d not in groups:
            groups[d] = []
        groups[d].append(e)

    lines = []
    lines.append("# AGEPEB Ledger Report")
    lines.append("")
    lines.append("| metric | value |")
    lines.append("|---|---|")
    lines.append("| total tasks | {} |".format(total))
    lines.append("| accepted | {} |".format(accepted_count))
    lines.append("| first-pass rate | {}/{} = {:.1f}% |".format(first_pass, accepted_count, (first_pass / accepted_count * 100) if accepted_count > 0 else 0.0))
    lines.append("")

    lines.append("## By Difficulty")
    lines.append("")
    lines.append("| difficulty | count | accepted | pass_rate | avg_attempts | avg_tokens |")
    lines.append("|---|---|---|---|---|---|")

    for diff in sorted(groups.keys()):
        grp = groups[diff]
        cnt = len(grp)
        acc = sum(1 for e in grp if e["accepted"])
        rate = (acc / cnt * 100) if cnt > 0 else 0.0
        atts = [e["attempts"] for e in grp]
        avg_att = sum(atts) / len(atts) if atts else 0

        tok_vals = []
        for e in grp:
            t = e["tokens"]
            if isinstance(t, dict):
                tv = t.get("total") or t.get("draft")
                if tv is not None:
                    tok_vals.append(tv)
            elif isinstance(t, (int, float)):
                tok_vals.append(t)

        avg_tok_str = "-"
        if tok_vals:
            avg_tok_str = "{:.0f}".format(sum(tok_vals) / len(tok_vals))

        lines.append("| {} | {} | {} | {:.1f}% | {:.1f} | {} |".format(
            diff, cnt, acc, rate, avg_att, avg_tok_str
        ))

    output = "\n".join(lines)

    if out_path:
        with open(out_path, "w", encoding="utf-8") as f:
            f.write(output + "\n")
        print("report written: {}".format(out_path))
    else:
        print(output)

    return 0


if __name__ == "__main__":
    sys.exit(main())
