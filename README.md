<div align="center">

<img src="docs/assets/agepeb-logo.png" width="220" alt="AGEPEB 源砾 logo">

# AGEPEB（源砾）

**Science on your ground. 让科研跑在自己的地上。**

**基石智研：开源主权智能科研平台**

[MIT](LICENSE) · [agepeb.org](https://agepeb.org) · [Issues](https://github.com/ValueMoonLab/agepeb/issues)

</div>

---

AI 已经能替你干科研的重活了，但它的结论你敢直接用吗？
AGEPEB 给出的答案是：**让机器替你验收**。AI 负责起草，形式化内核（Lean 4）负责裁决，账本负责留证——**验收与账本两层完全跑在你自己的机器上**；起草端接哪个模型由你配置，指向本地模型时整条链路都不出你的局域网（边界见下文，这一条我们不含糊）。

这不是概念演示。仓库里的两个脚本，是从真实长跑作业里打磨出来的生产脚本：

- **`scripts/check.sh`（413 行）**——机检器，fork 自上游 `open-math-agents` 的 `tools/check.sh`，并在真实攻防中加固出 NONCE 防伪、语句守卫、fault 改判，已非逐行一致；
- **`scripts/solve.sh`（394 行）**——驱动环，把「起草 → 机检 → 记账 → 回灌」串成自动循环。

## 它是怎么工作的

```mermaid
graph LR
    A[① 题目源<br/>formal-conjectures 钉版本] --> B[② AI 起草<br/>codex-ds 本机跑 CLI<br/>模型端点由你配置]
    B --> C[③ 机检<br/>Lean 4 内核 + 公理审计]
    C -->|accepted| D[④ 账本<br/>routes/&lt;id&gt;/NOTES.md + 归档]
    C -->|rejected 带内核报错| B
```

| 层 | 干什么 | 跑在哪 |
|---|---|---|
| ① 题目源 | 钉死 commit 的 `formal-conjectures` 出题，只读挂载，驱动绝不改动 | 你的任何一台机器 |
| ② AI 起草 | 按题面 + 同题型已验证证明（few-shot 例证回灌）写证明草稿，多题并行 | CLI 在你的工作站；默认模型端点是云端 API——题干与草稿会出网 |
| ③ 机检 | 内核必须接受；`sorry`（公理报告现形 `sorryAx`）、`native_decide`（`Lean.ofReduceBool`）与越权公理一律拒；验证完现场必还原 | 你的 NAS |
| ④ 账本 | 每一轮（含失败）写 route note 推独立分支；判例进带日期的滚动账本 | 你的 git forge |

## 优势与价值

**1. 结论是机器验收的，不是「看起来对」**
Lean 4 内核是唯一裁判。编译不过、留了 `sorry`、用了 `propext / Classical.choice / Quot.sound` 之外的公理——一律拒。内核裁决的是「证明 ⇄ statement」是否逻辑一致；至于「statement ⇄ 原题」是否失真，机器管不了，由人类复核——我们不假装它能。

**2. 防作弊是打出来的，防线代码可查**
- **语句守卫**（`check.sh`）：防止「证另一个定理冒充过关」——提交文件末尾强制追加根命名空间类型核对；statement 型提交（形式化本身）不套此守卫，走人工复核；
- **NONCE 防伪**（`check.sh`）：公理报告前打印随机标记，投稿文件里的任何输出都无法冒充内核报告；
- **基建错误豁免**（`check.sh`）：OOM、缺 `.olean` 等环境故障判 `fault` 重试，绝不误伤作者；
- **陈旧判例降级**（`solve.sh` 驱动层）：`accepted` 但检查进程非零退出 → 自动改判 `fault`，不进账本。

**3. 验收层不出家门**
机检、账本、归档只发生在你自己的机器之间（工作站 ⇄ NAS 一条 ssh）。起草层调用你配置的模型端点：默认 `codex-ds` → DeepSeek 云端 API，此时题目与草稿会出网；把端点指向 llama-swap / Ollama 等本地服务后，整条链路才真正不出局域网。不绑定任何平台账号——结论成立与否，不依赖任何云服务的存续。

**4. 人人可用**
一行一题的 `tasks.txt`，一条命令起跑。不需要 GPU 集群——机检端一台 NAS 就能承担（单题 warm 三连跑 40.31s / 10.92s / **10.78s**，见 `examples/verdicts.md`；这是单题单机的事例级数字，我们不拿它当通用基准）。不需要云服务账号、不需要信用卡。选题、换模型、调轮次，全是环境变量。

**5. 每个数字可复核**
账本文化写进仓库宪法：任何 `accepted` 必须有真实机检判例、产出它的命令、as-of 日期。[`examples/verdicts.md`](examples/verdicts.md) 里的样例判例经三连跑复验（全部 accepted，审计哈希一致可查）。

**6. 失败会沉淀，不会白跑**
被拒的内核报错自动回灌进下一轮 prompt，`MAX_ROUNDS` 控制自愈轮次；每一轮的 prompt 摘要与判例日志尾都推入 `routes/<id>` 分支——半年后你还能回放当时为什么没证出来。

## 快速开始

前置（不是可跳过的注脚——本仓库是生产手册，不自带运行时）：机检端需要一份上游 `open-math-agents` 检出（`check.sh` 依赖其 `tools/lint.py`、`tools/oma_stage.lean`、`data/catalog.json` 等文件）以及 Lean 4 + Mathlib 缓存（`lake exe cache get` 约数 GB，30 分钟至数小时视网速而定）；起草端需要 `codex-ds`。详见 [docs/architecture.md](docs/architecture.md)。

```bash
# 1. clone agepeb
git clone https://github.com/ValueMoonLab/agepeb

# 2. clone 上游，并用其自带脚本把 formal-conjectures 钉到一致版本
git clone https://github.com/lefttosolve2/open-math-agents
cd open-math-agents && tools/oma.sh setup && cd ..

# 3. 把加固机检器铺进你的上游检出（替换上游同名文件）
cp agepeb/scripts/check.sh open-math-agents/tools/check.sh

# 4. 起跑：tasks.txt 每行 <ID>|<PROMPT_FILE>|<FC_SRC_LEAN>
cd agepeb
NAS_HOST='<you>@<checker-host>' NAS_ROOT='<path-to-dir-containing-checkouts>' \
  TASKS_FILE=/path/to/tasks.txt MAX_ROUNDS=2 scripts/solve.sh
```

判读：`check.sh` 退出码 `0=accepted`、`1=rejected`、`2=基础设施故障`。另外两个必须知道的口径：① `routes/<id>` 分支推送默认指向自建 git forge（`solve.sh` 的 `FORGE_HTTP`，默认 `localhost:3000`）——没有 forge 时判例仍写入本地账本，推送失败会被记录但不影响验收结论；② 起草层当前以免批准、全权限沙箱驱动模型 CLI（`solve.sh:126`），建议在专用账号或隔离机上运行——这个暴露面我们不隐瞒。

## 仓库结构

```
scripts/solve.sh            起草+机检+记账驱动环（并行、信号量、rename-aside）
scripts/check.sh            Lean 内核机检器（fork 自上游 tools/check.sh 并加固）
docs/architecture.md        四层闭环、权限边界与依赖
docs/trademark-safety.md    命名边界
examples/verdicts.md        滚动判例账本样例（含三连跑复验数据）
examples/artifacts/         脱敏判例 JSON 样例
CONTRIBUTING.md             贡献约定（单一维护者，慢而稳的节奏）
```

## 非目标（同样重要）

- **不是托管服务**：我们不替你跑，我们把怎么跑讲清楚、代码给你；
- **不是证明模型**：起草端接什么模型你说了算，本仓库的价值在验收与闭环；
- **不自带运行时**：`tools/lint.py` 等上游文件不在本仓库内，需按快速开始第 2 步获取；
- **不承诺开箱即有 Mathlib**：Lean 工具链与缓存需要自备，量级见上文（这是诚实的前提）；
- **不验证形式化忠实性**：statement 与原题是否同义，由人类复核；
- **不是排行榜机器**：账本只对可复现负责，不对声量负责。

## 名称与标识声明

**AGEPEB / 源砾** 的名称、Logo 及衍生标识由项目作者保留；开源许可证**仅覆盖代码版权**，名称与标识的主张依各法域适用法律另行成立，不构成许可证条款。

- ✅ 允许：fork、二次开发、学术引用、非商业研究使用；注明 "Built on AGEPEB"
- ❌ 不允许：以 "AGEPEB 官方版 / Pro / Cloud" 等命名造成官方背书混淆；将名称/Logo 用于商业标识或恶意注册

详见 [TRADEMARK.md](TRADEMARK.md)。本项目为非营利开源维护。

*Not affiliated with OpenAI or Left-to-Solve.*

---

<details>
<summary><b>English summary</b></summary>

**AGEPEB (源砾)** — *cornerstone research*: an open-source, **sovereign** intelligent research platform anyone can run — your stack, your hardware, your verdicts. AI drafts, the Lean 4 kernel judges, a dated ledger keeps the receipts. Verification and the ledger run entirely on your hardware.

- **Machine-checked verdicts**: submissions are rejected for `sorry` (surfacing as `sorryAx`), `native_decide` (`Lean.ofReduceBool`), or any axiom beyond `propext, Classical.choice, Quot.sound`. The kernel judges *proof ⇄ statement*; whether a statement faithfully renders the original problem is reviewed by humans — we don't pretend otherwise.
- **Adversarial-grade checker**: the statement guard (root-namespace re-elaboration) and the nonce-sealed axiom report live in `scripts/check.sh`; infra-fault amnesty in the checker; stale-verdict downgrade in the `solve.sh` driver. A hardened fork of upstream `tools/check.sh`, now public.
- **Honest data boundary**: drafting calls *your* model endpoint — the default `codex-ds` → DeepSeek is a cloud API, so prompts and drafts leave the machine; point it at local llama-swap/Ollama and nothing leaves your LAN. Verification, the ledger, and archived verdicts stay between your workstation and your NAS. No platform account is bound; no API can make a false verdict true.
- **Anyone can run it**: one problem per line in `tasks.txt`, one command. A NAS carries the checker (warm re-check of one problem: 10.78 s best of three runs — an anecdote from a single problem, not a benchmark). Prerequisites are stated, not hidden: clone `lefttosolve2/open-math-agents`, run `tools/oma.sh setup` (pins `formal-conjectures`), fetch the Mathlib cache (`lake exe cache get`, several GB, 30 min–hours); `check.sh` relies on upstream `tools/` files not shipped here. Route-branch pushes expect a self-hosted git forge (default `localhost:3000`); without one, the local ledger still records every verdict. Drafting drives the model CLI in a full-access, approval-free sandbox (`solve.sh:126`) — use a dedicated account or machine.
- **Failure is sediment**: kernel errors feed the next round automatically (`MAX_ROUNDS`); every attempt is archived to a per-problem route branch for replay months later.

Non-goals: not a hosted service, not a proof model, not self-contained (upstream runtime files required), no bundled Mathlib cache, no machine check of formalization fidelity, not a leaderboard.

Layout: `scripts/` (checker + driver) · `docs/` (architecture, trademark safety) · `examples/` (real verdicts with audit hashes) · `CONTRIBUTING.md` · `TRADEMARK.md` · `LICENSE` (MIT).

The name "AGEPEB / 源砾" and its logo are reserved by the author; the MIT license covers code copyright only, and trademark claims stand separately under applicable law — see [TRADEMARK.md](TRADEMARK.md). *Not affiliated with OpenAI or Left-to-Solve.*

</details>
