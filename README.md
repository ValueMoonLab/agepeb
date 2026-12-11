<div align="center">

<img src="docs/assets/agepeb-logo.png" width="220" alt="AGEPEB 源砾 logo">

# AGEPEB（源砾）

**Science on your ground. 让科研跑在自己的地上。**

**首个开源、人人可用的智能科研平台 —— 开源版**

[MIT](LICENSE) · [agepeb.org](https://agepeb.org) · [Issues](https://github.com/ValueMoonLab/agepeb/issues)

</div>

---

AI 已经能替你干科研的重活了，但它的结论你敢直接用吗？
AGEPEB 给出的答案是：**让机器替你验收**。AI 负责起草，形式化内核（Lean 4）负责裁决，账本负责留证——整条链路跑在你自己的电脑上，问题、草稿、结论全部不出家门。

这不是概念演示。仓库里的两个脚本，是从真实长跑作业里打磨出来的生产脚本：

- **`scripts/check.sh`（413 行）**——机检器，逻辑与上游 `open-math-agents` 的 `tools/check.sh` 保持一致；
- **`scripts/solve.sh`（394 行）**——驱动环，把「起草 → 机检 → 记账 → 回灌」串成自动循环。

## 它是怎么工作的

```mermaid
graph LR
    A[① 题目源<br/>formal-conjectures 钉版本] --> B[② AI 起草<br/>codex-ds 本地跑]
    B --> C[③ 机检<br/>Lean 4 内核 + 公理审计]
    C -->|accepted| D[④ 账本<br/>routes/&lt;id&gt;/NOTES.md + 归档]
    C -->|rejected 带内核报错| B
```

| 层 | 干什么 | 跑在哪 |
|---|---|---|
| ① 题目源 | 钉死 commit 的 `formal-conjectures` 出题，只读挂载，驱动绝不改动 | 你的任何一台机器 |
| ② AI 起草 | 按题面 + 同题型已验证证明（few-shot 例证回灌）写证明草稿，多题并行 | 你的工作站 |
| ③ 机检 | 内核必须接受；拒绝 `sorry`、`native_decide` 和越权公理；验证完现场必还原 | 你的 NAS |
| ④ 账本 | 每一轮（含失败）写 route note 推独立分支；判例进带日期的滚动账本 | 你的 git forge |

## 优势与价值

**1. 结论是机器验收的，不是「看起来对」**
Lean 4 内核是唯一裁判。编译不过、留了 `sorry`、用了 `propext / Classical.choice / Quot.sound` 之外的公理——一律拒。AI 的幻觉在这一层被物理拦截。

**2. 防作弊是系统化的，不是口头保证**
机检器内置多道真实攻防沉淀下来的防线：
- **语句守卫**：防止「证另一个定理冒充过关」——提交文件末尾强制追加根命名空间类型核对；
- **NONCE 防伪**：公理报告前打印随机标记，投稿文件里的任何输出都无法冒充内核报告；
- **陈旧判例降级**：`accepted` 但检查进程非零退出 → 自动改判 `fault`，不进账本；
- **基建错误豁免**：OOM、缺 `.olean` 等环境故障判 `fault` 重试，绝不误伤作者。

**3. 数据不出家门**
私有问题域、未发表的核心思路、中间失败路径——全部只存在于你自己的机器之间（工作站 ⇄ NAS 一条 ssh）。没有云上传，没有账号绑定，没有 API 依赖你的结论成立。

**4. 人人可用**
一行一题的 `tasks.txt`，一条命令起跑。不需要 GPU 集群——NAS 上一次机检实测 **10.78 秒**（预热后）。不需要云服务账号、不需要信用卡。选题、换模型、调轮次，全是环境变量。

**5. 每个数字可复核**
账本文化写进仓库宪法：任何 `accepted` 必须有真实机检判例、产出它的命令、as-of 日期。[`examples/verdicts.md`](examples/verdicts.md) 里的样例判例经三连跑复验（40.31s / 10.92s / 10.78s 全部 accepted，审计哈希一致可查）。

**6. 失败会沉淀，不会白跑**
被拒的内核报错自动回灌进下一轮 prompt，`MAX_ROUNDS` 控制自愈轮次；每一轮的 prompt 摘要与判例日志尾都推入 `routes/<id>` 分支——半年后你还能回放当时为什么没证出来。

## 快速开始

前置：一台跑 Lean 4 + Mathlib 缓存的机器作机检端（NAS 即可），一台跑 `codex-ds` 的起草端。详见 [docs/architecture.md](docs/architecture.md)。

```bash
# 1. clone，并按 commit 钉好 formal-conjectures（带 Mathlib 缓存，勿轻易重建）
git clone https://github.com/ValueMoonLab/agepeb && cd agepeb

# 2. 把机检器放进你的 open-math-agents 检出
cp scripts/check.sh <your-oma-checkout>/tools/check.sh

# 3. 起跑：tasks.txt 每行 <ID>|<PROMPT_FILE>|<FC_SRC_LEAN>
NAS_HOST='<you>@<checker-host>' NAS_ROOT='<path-to-oma-root>' \
  TASKS_FILE=/path/to/tasks.txt MAX_ROUNDS=2 scripts/solve.sh
```

判读：`check.sh` 退出码 `0=accepted`、`1=rejected`、`2=基础设施故障`。

## 仓库结构

```
scripts/solve.sh            起草+机检+记账驱动环（并行、信号量、rename-aside）
scripts/check.sh            Lean 内核机检器（与上游 tools/check.sh 逻辑一致）
docs/architecture.md        四层闭环、权限边界与依赖
docs/trademark-safety.md    命名边界
examples/verdicts.md        滚动判例账本样例（含三连跑复验数据）
examples/artifacts/         脱敏判例 JSON 样例
CONTRIBUTING.md             贡献约定（单一维护者，慢而稳的节奏）
```

## 非目标（同样重要）

- **不是托管服务**：我们不替你跑，我们把怎么跑讲清楚、代码给你；
- **不是证明模型**：起草端接什么模型你说了算，本仓库的价值在验收与闭环；
- **不承诺开箱即有 Mathlib**：Lean 工具链与缓存需要自备（这是诚实的前提）；
- **不是排行榜机器**：账本只对可复现负责，不对声量负责。

## 名称与标识声明

**AGEPEB / 源砾** 的名称、Logo 及衍生标识由项目作者保留；开源许可证**仅覆盖代码**，不含名称与商标授权。

- ✅ 允许：fork、二次开发、学术引用、非商业研究使用；注明 "Built on AGEPEB"
- ❌ 不允许：以 "AGEPEB 官方版 / Pro / Cloud" 等命名造成官方背书混淆；将名称/Logo 用于商业标识或抢注商标

详见 [TRADEMARK.md](TRADEMARK.md)。本项目为非营利开源维护，保留在先使用权益。

*Not affiliated with OpenAI or Left-to-Solve.*

---

<details>
<summary><b>English summary</b></summary>

**AGEPEB (源砾) is the first open, self-hosted intelligent research platform that anyone can run.** AI drafts; the Lean 4 kernel judges; a dated ledger keeps the receipts — entirely on your own hardware.

- **Machine-checked truth**: submissions are rejected for `sorry`, `native_decide`, or any axiom beyond `propext, Classical.choice, Quot.sound`.
- **Adversarial-grade checker**: statement guard (root-namespace re-elaboration), nonce-sealed axiom report, stale-verdict downgrade, infra-fault amnesty — battle-tested glue, now public.
- **Nothing leaves your LAN**: private problem domains, drafts, and failure paths stay between your workstation and your NAS.
- **Cheap to verify**: one kernel check measured 10.78 s on a NAS (warm); ledger sample re-verified 3× with identical audit hashes.
- **Failure is sediment**: kernel errors feed the next round automatically; every attempt is archived to a per-problem route branch.

Quick start: pin a `formal-conjectures` checkout, copy `scripts/check.sh` into your `open-math-agents` tree, then run `scripts/solve.sh` with `NAS_HOST`, `NAS_ROOT`, `TASKS_FILE`. Exit codes: `0` accepted, `1` rejected, `2` infrastructure fault.

The name "AGEPEB / 源砾" and its logo are reserved; the MIT license covers code only — see [TRADEMARK.md](TRADEMARK.md).
</details>
