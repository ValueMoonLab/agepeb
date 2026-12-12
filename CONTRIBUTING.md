# Contributing

AgePeb is maintained as a one-person integration playbook. Contributions are welcome, but expect a slow, deliberate review cycle.

- Open an issue before sending a large change; small fixes can go straight to a pull request.
- Keep every number dated: ledgers, benchmarks, and run summaries carry an as-of date and the command that produced them.
- Do not commit any real proof corpus, Mathlib cache, credential, IP address, or internal path. Use placeholders such as `<YOU>@<NAS_HOST>` and `<NAS_ROOT>`.
- Verify scripts with `bash -n`. `scripts/check.sh` is a hardened fork of the upstream `tools/check.sh` (statement guard, NONCE sealing, fault reclassification): changes must state what they preserve or diverge from upstream, justified by real attack/defense cases.
- Machine-check claims in `examples/verdicts.md` must have a real accepted verdict behind them; otherwise mark the row `status: pending`.
