<div align="center">

# AGEPEB v1（源砾）

**Science on your ground. 让科研跑在自己的地上。**

**自托管开源科研框架**：AI 起草，Lean 4 内核机检，账本留证。

[MIT](LICENSE) · [agepeb.org](https://agepeb.org) · [Issues](https://github.com/ValueMoonLab/agepeb/issues)

</div>

---

**定位**：这是一个自托管开源科研框架——验收与账本两层完全跑在你自己的机器上，不绑定任何平台账号。AI 负责起草，Lean 4 内核负责裁决，每一条 `accepted` 都有真实机检判例。起草端接哪个模型由你配置；指向本地模型后，整条链路不出你的局域网。

仓库内容：命令行入口 `scripts/agepeb`（doctor / check / submit / new / dag）、claim 申报 schema 与随包台账 `data/`、硬件门槛 `docs/hardware.md`，以及生产级机检器与驱动环 `scripts/check.sh`、`scripts/solve.sh`（真实长跑作业打磨，防线说明见 [docs/architecture.md](docs/architecture.md)；样例判例三连跑复验见 [examples/verdicts.md](examples/verdicts.md)）。


**版本**：v0（2026-12-11）为首次公开提交，v1（2026-12-13）为实测基线——下列数字全部可由随包 `data/pool_cum.jsonl` 逐行复算。v2（2026-12-19）新增 receipt/verify、非 Lean 节点契约、离线模式与环境漂移检测。

### V2 速览

```bash
# 证据回执
python3 scripts/receipt.py make --claim-id X --node-kind proof --verdict accepted --input proof.lean --out receipt.json
python3 scripts/receipt.py verify receipt.json --input proof.lean --no-run --json

# 非 Lean 节点契约（data / experiment / literature）
python3 scripts/node_verify.py examples/nodes/data_sample.json --json

# 离线模式
AGEPEB_OFFLINE=1 ./scripts/agepeb doctor

# 难度/成本报表
python3 scripts/ledger_report.py data/pool_cum.jsonl
```

详见 [docs/v2.md](docs/v2.md)。


## R4 实测（2026-12-13 21:00，NAS 同约束机检口径）

### 通过率

| 指标 | 数值 | 口径 |
|---|---|---|
| 累计机检 PASS | **61/63 = 96.8%** | 派题去重 63，全过 61；每行可溯源 `pool_f.jsonl` 与 NAS 编译记录 |
| 首过率（attempts=1） | **52/61 = 85.2%**（派发口径 52/63 = 82.5%） | attempts>1 一律不算首过，含环境重试（保守口径） |
| 重试分布 | 1 次×52 / 2 次×7 / 3 次×2 | 重试主因=环境类，数学性失败 0 |
| 未过 2 题 | a227018 / a227728 | **盒顶超时（25min×2 波）判“未完成”，非失败** |

### 吞吐

| 指标 | 数值 | 口径 |
|---|---|---|
| 真实端到端吞吐 | **42 题/小时**（8 并发，NAS 暖缓存） | 64 分钟出 45 题（R4G：47 题分 16 盒） |
| 全池外推 | **12–19 天**（12,579 题） | 慢口径 17.5min/题/盒 ↔ 快口径 7.3min/题/盒 区间 |

### 每题成本

| 指标 | 数值 |
|---|---|
| token | **12.8k tok/题**（R4G 574,358 tok / 45 题）；含超时盒摊销上限 ~18k tok/题 |
| 折算 | total ≈ ¥0.050 → **每题 ≈ ¥0.0011–0.0018（约 1–2 厘钱）** |
| 全池 token 成本 | **≈ ¥14–23**；轮次 25–40 轮/题 |

### 部署门槛（自托管实测）

| 角色 | 最低配置（实测可跑） |
|---|---|
| 编排机（跑 agent + 盒） | **2 核 / 3.6G 内存 / 60G 盘**，Linux |
| 机检端（lake + mathlib） | **内存 ≥4G，盘 10–15G**（mathlib 缓存暖态），Linux/NAS；暖缓存单题编译 6.83s |
| 合并形态（单机全栈） | 8 核 / 16G / 50G 预估，待实测 |

## 水分声明（不含糊）

- **难度口径**：R4 波选题为 **OEIS 恒等式类（LtS 首 63 题），OEIS 轻题级**，非论文级难度；上述成本/门槛口径不直接外推到论文级题目。
- **外推三假设**：全池 12–19 天按三条假设外推——① 8 并发 24/7 满负荷；② 题型分布与 R4 波一致（OEIS 轻题级）；③ 按 R4F 慢口径 17.5min/题/盒与 R4G 快口径 7.3min/题/盒线性折算。
- **未完成≠失败**：a227018 / a227728 两题为 **盒顶超时（25min×2 波）判“未完成”**，非机器判失败；属重题类，单题盒顶需上调。
- **网络**：境内环境需镜像路由（CLI 骨架已内置），海外直连无此需求。

## 快速开始

```bash
./scripts/agepeb doctor                  # JSON 探活：lake/lake-lean/df/free/境内海外网络
./scripts/agepeb check proof.lean [pkg]  # 跑 lake env lean，退出码原样透传
./scripts/agepeb submit claim.json [out] # 校验 claim 并生成 formalization.yaml（JSON 兼容 YAML）申报包
```

- `submit` 生成的 `formalization.yaml` 是 JSON 兼容 YAML，schema 见 `schema/claim.schema.json`。
- `schema/validate.py` 只用 Python 标准库 `json`，不用 PyYAML：`python3 schema/validate.py schema/claim.schema.json <file>`。

## 目录结构

```
scripts/agepeb            命令行入口（doctor / check / submit / new / dag）
scripts/check.sh          生产机检器（NONCE 防伪 / 语句守卫 / fault 改判）
scripts/solve.sh          驱动环（起草 → 机检 → 记账 → 回灌）
schema/claim.schema.json  claim 申报 schema（formalization.yaml v0.4 超集）
schema/validate.py        标准库 JSON 校验器
data/pool_cum.jsonl       R4 台账（63 行，逐行可复算）
data/box_tokens.json      盒级 token 尾账
docs/hardware.md          部署硬件门槛
docs/architecture.md      架构与防线说明
examples/verdicts.md      样例判例（三连跑复验）
```

*不是托管服务，不是证明模型，不验证形式化忠实性；结论由内核裁决，忠实性由人类复核。*
