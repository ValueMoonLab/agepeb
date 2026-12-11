# AGEPEB（源砾）

> Science on your ground.
> 自托管智能科研平台 · 开源版

## 名称与标识声明

**AGEPEB / 源砾** 名称、Logo 及衍生标识由项目作者保留，
本项目采用的开源许可证**仅授予软件代码的著作权使用、修改、分发权利，
不授予对 "AGEPEB" "源砾" 名称、商标、Logo 的使用许可**。

- ✅ 允许：基于代码 fork、二次开发、学术引用、非商业研究使用
- ✅ 允许：注明 "基于 AGEPEB 开发" / "Built on AGEPEB"
- ❌ 不允许：将 fork 版本命名为 "AGEPEB 官方版" "AGEPEB Pro" 等
          造成官方背书或品牌混淆的命名
- ❌ 不允许：将名称/Logo 用于商业产品命名、商标申请、付费服务标识

本项目以非营利开源方式维护，非商业经营主体，
未以任何主体名义申请商标注册，但保留在先使用权益。

详见 [TRADEMARK.md](./TRADEMARK.md)。

A self-hosted integration playbook for formal-conjectures + Left-to-Solve-style machine-checked verification on your own Lean 4 toolchain, for private problem domains.

Not affiliated with OpenAI or Left-to-Solve.

## What this is

AgePeb (源砾, "cornerstone research / 基石智研") is a thin, self-hosted integration playbook. It wires four layers together with your own machines: a pinned `formal-conjectures` checkout (problem source) -> a local `codex-ds` drafting pass -> a Lean 4 kernel check on your NAS via `scripts/check.sh` -> a per-problem route ledger in `routes/<id>/NOTES.md`.

`examples/verdicts.md` shows the rolling ledger format: one row per problem with `status: accepted` or `status: pending`, plus an as-of date so every number is auditable.

## Why today

Left-to-Solve-style machine-checked verification has real value for private problem domains, but the glue—prompt loop, rename-aside check protocol, axiom audit, route ledger—is mostly tribal knowledge. AgePeb publishes that glue as a reproducible playbook so you can run the same loop on your own hardware, your own questions, your own data.

## Layout

- `scripts/solve.sh` — draft + check driver; reads `TASKS_FILE` lines of `<ID>|<PROMPT_FILE>|<FC_SRC_LEAN>`.
- `scripts/check.sh` — the checker, copied from `tools/check.sh` in an `open-math-agents` checkout; compiles one proof and audits axioms.
- `docs/architecture.md` — the four-layer loop, permissions, and dependencies.
- `docs/trademark-safety.md` — naming boundaries.
- `examples/verdicts.md` — rolling verdict ledger sample (as-of 2026-12-11).
- `CONTRIBUTING.md` — single-maintainer expectations.

## Quick start

1. Clone and pin `formal-conjectures` with its Mathlib cache; do not rebuild it unless you know what you are doing.
2. Copy `scripts/check.sh` into your `open-math-agents` checkout as `tools/check.sh`.
3. Export `NAS_HOST` and `NAS_ROOT` for the host that runs the checker, then run:

```bash
NAS_HOST='<YOU>@<NAS_HOST>' NAS_ROOT='<NAS_ROOT>' \
  TASKS_FILE=/path/to/tasks.txt MAX_ROUNDS=2 scripts/solve.sh
```

The checker exits 0 on `accepted`, 1 on `rejected`, 2 on infrastructure fault. It refuses `sorry` and any axiom outside `propext`, `Classical.choice`, `Quot.sound`.
