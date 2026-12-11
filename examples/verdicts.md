# Rolling verdict ledger (sample)

Conventions: `status: accepted` only when a real machine-check verdict exists and the command that produced it is recorded. Everything else is `status: pending`. All rows are as-of 2026-12-11 (Asia/Shanghai).

## Accepted

### mo-72039 — algebraic step in a Stieltjes-transform relation

- Source: https://mathoverflow.net/questions/72039 (statement `OMA.S_mo_72039.main`; archived proof `proofs/mo-72039.lean`, a `grind` one-liner).
- status: accepted
- Evidence: archived verdict `accepted`, audit `OMA_AUDIT_b7d6e89581d0dbfcb594da41bac91fb9`, axioms `[propext, Classical.choice, Quot.sound]`, no `sorry`, no `native_decide`.
- Sanitized verdict JSON artifact: `examples/artifacts/mo-72039_verdicts.json` (verdict/reason/audit fields; runner-internal paths redacted).
- Re-verification, three consecutive runs of the deployed checker (as-of 2026-12-11 ~11:35):

| run | wall | lean | verdict |
|-----|------|------|---------|
| 1   | 40.31s | 36.29s | accepted |
| 2   | 10.92s | 7.76s | accepted |
| 3   | 10.78s | 7.67s | accepted |

- Command (sanitized, run on the checker host):

```bash
for i in 1 2 3; do
  ssh "<NAS_HOST>" "cd '<OMA>' && OMA_FC='<FC>' OMA_SKIP_BUILD_IF_FRESH=1 bash tools/check.sh proofs/mo-72039.lean /tmp/v_mo_72039_$i.json"
done
```

## Pending

| ID | kind | status | note |
|----|------|--------|------|
| `ComplexityTheory.NP_ne_coNP` | open | pending | catalog sample — not yet drafted or checked here |
| `ComplexityTheory.P_eq_BPP` | open | pending | catalog sample — not yet drafted or checked here |
| `ComplexityTheory.P_ne_NP` | open | pending | catalog sample — not yet drafted or checked here |
| `ERH.extended_riemann_hypothesis` | open | pending | catalog sample — not yet drafted or checked here |
| `NavierStokes.navier_stokes_existence_and_smoothness_R3` | open | pending | catalog sample — not yet drafted or checked here |
| `NavierStokes.navier_stokes_existence_and_smoothness_periodic` | open | pending | catalog sample — not yet drafted or checked here |
| `WeierstrassCurve.Affine.NumberField.strongBSD` | open | pending | catalog sample — not yet drafted or checked here |
| `WeierstrassCurve.Affine.NumberField.weakBSD` | open | pending | catalog sample — not yet drafted or checked here |
| `ComplexityTheory.P_subset_BPP` | warmup | pending | catalog sample — not yet drafted or checked here |
| `ComplexityTheory.coP_eq_P` | warmup | pending | catalog sample — not yet drafted or checked here |
| `Erdos1074.erdos_1074.variants.EHSNumbers_init` | warmup | pending | not re-verified for this ledger snapshot |
