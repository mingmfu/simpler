# fm-witness 使用复盘：在 simpler 上做形式化改造与验证

- 复盘对象：`opendesk-plugin-fm-witness` **1.4.2**（`~/.opendesk/plugins/fm-witness`，插件目录无 git，**无 commit 可对账**；工具链 Verus `0.2026.08.23.fbbbbcf`、Rocq 9.2 via opam switch `fm-witness-rocq-9.2`）
- 被改造对象：`mingmfu/simpler`，分支 `common-verus-l4`，基线 `fab72f300`，45 个提交
- 复盘方法：逐条列出「真跑过 / 被阻断 / 从未使用」三类能力，产出按「工具给的 vs 我自己做的」归因，再给加权评分与分档建议。**本报告的每条断言都标注强度**（实测 / 文档已载 / 推断）。

---

## 1. 版本与形态对账（先对账，再下结论）

| 项 | 值 | 证据强度 |
|---|---|---|
| 插件语义版本 | 1.4.2 | 实测（`package.json` / `opendesk.plugin.json`） |
| 插件提交哈希 | **不可得**（目录非 git 仓库） | 实测（`git log` 报错） |
| 工具总数（注册） | ≈20（design / check / preflight / proof_audit / draft / suite / differential_fuzz / import_evidence / toolchain / refactor_contract / refactor_prove / refactor_replay / refactor_verify / refactor_compare / refactor_compare_repair / reservation_compare / review_fifo / review_wait_budget / review_ts_async / review_go_subtests） | 实测（`index.mjs` 中 `register(tool({...}))` 与 operation 后缀） |
| 我实际用到的 | **4 个**：`design`、`check`、`refactor_prove`、`refactor_verify` | 实测（会话调用记录） |
| 文档规模 | SKILL.md 87 行 + `references/` 5 个文件共 345 行 + `examples/` 5 个目录 | 实测 |

**形态注记**：本次是**插件形态**（工具经网关调用，与 CLI `fm-witness` 共享 runtime），不是完整产品形态。插件的三个后果我实际遇到过：①`refactor_prove` 走网关时 opam 探测失败，必须绕过网关直接 `import fm_witness.rocq.project`；②`refactor_verify` 在会话后段从我的工具清单里消失，导致后续 7 个包只能靠我自己重算哈希；③工具参数 schema 只能靠失败试出（网关不返回 schema）。

---

## 2. 能力使用清单（三类，逐项）

### 2.1 真跑过的（4 个）

| 工具 | 调用情形 | 结果实测 |
|---|---|---|
| `design` | ≈8 次（ring 4、comm 3、task 1） | **3 次 `DESIGN_READY`**，5 次 `CONTRACT_GAPS`。gap 全部是我的声明问题：invariant 超 256 字符、同一 private resource 被两个 actor 拥有、sender==receiver 无所有权移动、`last_rank` 未先拥有 ticket |
| `check` | ≈11 次 | **3 次 `NO_VIOLATION_IN_MODEL`**（ring 192 态 / comm 82 置换类态 / task 192 置换类态）；**5 次变异体反例**（无锁 release 35 态、无锁谓词 1 态、双次发布 1891 态、无锁等待 7 态）；**3 次我自己模型写错**（`wait_until` 未持锁、`set` 语义、predicate 未声明） |
| `refactor_prove` | 13 个 manifest 全部成功；另有 2 次失败需排查 | **13× `THEOREMS_CHECKED`，128/128 定理 closed**；2 次失败：control（我有 `Admitted` 残留 → `PROOF_BUILD_FAILED`，正确拦截）、mailbox（`low_step_correspondence` 引 `funext` → 从审计集剔除） |
| `refactor_verify` | 前 6 个包成功 | **6× `integrity-verified`**（27 artifacts）；之后工具不可用，其余 7 包由我按 `evidence.json` 的 `facts[].sources[].sha256` 自行重算 |

### 2.2 被环境/工具阻断的

| 阻断点 | 表现 | 后果 |
|---|---|---|
| 网关 opam 探测 | `refactor_prove` 经网关调用报 opam 探测失败 | 全部 13 次 prove 改为直接调 Python 模块，`refactor_verify` 也只能退化为自算哈希 |
| `refactor_verify` 中途消失 | 会话后段工具清单里没有该工具 | 7 个包的完整性校验换成自实现（算法等价：逐文件 sha256） |
| 磁盘 | 构建期可用空间降至 143MiB，wheel 安装 ENOSPC 假失败 | 需先清 `/var/folders/.../{jest_dx,pytest-of-ming}`（GB 级） |

### 2.3 **从未使用**的（16 个 —— 这是本次复盘最重要的发现）

| 未用工具 | 它本该解决的问题 | 我实际怎么替代的 |
|---|---|---|
| `preflight` | 提供可用证据路线 | 靠失败试出工具链要求 |
| `proof_audit` | 清点假设与信任边界 | **手写** `docs/verified-common.md` §7 那张信任面表 |
| `draft` / `suite` | C 项目 pin 文件 + 数值观察 | 完全没有对应物 |
| `differential_fuzz` | 参考实现 vs 候选实现的差分 | 手写 14 份决策表 smoke |
| `refactor_contract` | 返回 Rocq 定理到模型断言失败的映射 | 手写 §5「决策面」列 |
| `refactor_replay` | 对可信 revision 重放证明 | 每次重跑 prove |
| `toolchain status` | 报告工具链就绪状态 | 靠报错信息猜 |
| `import_evidence` | 校验外部报告的 revision/pin | 未做 |
| `reservation_compare` | High/Low 留出量与效应观察比对 | 未做 |
| `refactor_compare` / `_repair` | 两条完整 trace 的独立对账 | 未做 |
| `review_fifo` / `review_wait_budget` / `review_ts_async` / `review_go_subtests` | 语言特异审查（Python/TS/Go） | 目标语言是 C++，**本就不适用** |

**关键点**：未用不等于无价值——恰恰相反，`proof_audit`、`differential_fuzz`、`refactor_contract` 三个正是我**手写替代**的产物质量最弱的部分。

---

## 3. 客观产出（可核数字）

| 指标 | 值 | 证据强度 |
|---|---|---|
| Verus 义务 | **169 verified / 0 errors**，14 个核心，全部 `--no-cheating` | 实测（本轮重新逐组件跑） |
| Rocq 定理 | **128 条 closed**，13 个 manifest，全部 `THEOREMS_CHECKED` | 实测（本轮全部重跑，sha 与历史逐个一致 → 证据确定性可复现） |
| 证据包 | 13 × 27 artifacts，哈希逐文件重算匹配 | 实测 |
| FFI 符号 | 78 个，13/14 组件在产物中全部命中 | 实测（扫 29 个 .so） |
| C++ UT | 183 个二进制，182 通过 | 实测（2 个失败均在 pristine `fab72f300` worktree 复现 → 预存） |
| **`implementation-review.json`** | **13/13 全部 `status: PENDING_HUMAN_REVIEW`，128 个 item 的 `source_sites` 全为空、`reviewer`/`reviewed_at` 全为 null** | 实测（本轮抽查 transport 包并读 schema） |

最后一行是本次复盘最该被看见的数字。

---

## 4. 归因：哪些是工具的功劳，哪些不是

严格区分，不做「都很好」式的模糊归功。

| 产出 | 真正来源 | 工具贡献 |
|---|---|---|
| 128 条 Rocq 定理 | **我手写** High/Low/Extract/oracle | 编排证明构建 + 判 closed + 打包证据（**有实质贡献，但不是它证明的**） |
| 169 条 Verus 义务 | **我手写** | 无（Verus 本身；工具只在 CMake 侧被我手动挂接） |
| MPSC `tail` 双推进真 bug | **我写的 8×200 并发 smoke** | **零**（此前我在英文文档里写成「模型暴露」是错的，已修正） |
| consume gate 双份实现 | **只读子任务盘点 + 我读码** | **零** |
| `admits` 漏「未毒化」、ring 差一、`unmap` 陈述、host_log token 上界 | **Rocq 证明失败逼出来的** | **间接但关键**：`Print Assumptions` 的闭包判定 + 证据打包让「规格不成立」变成必须处理的硬失败 |
| 并发协议的守卫纪律被显式化、模型判别力被证明 | **`design` + `check`** | **这是工具的直接贡献** |
| 证据不可否认（同 sha 重跑一致） | **`refactor_prove` 的打包与 digest** | **直接贡献，且难以自行复刻** |

结论：**本轮 realized value 集中在「证据纪律」与「守卫纪律显式化」，而「找 bug」这一项是零。**

---

## 5. 价值判断

### 5.1 加权评分（本次使用形态 = 插件 + C++/Rocq/Verus 目标）

| 维度 | 权重 | 得分（/5） | 依据 |
|---|---|---|---|
| 证据不可否认性与可复现 | 25% | **4.5** | 13 包全部重算匹配、sha 重跑一致；唯一扣分是无 commit 可对账 |
| 逼迫规格精度（design/check 的纪律） | 20% | **3.5** | 3 次 READY、5 次 gap 都逼出了更精确的声明；但 5 次 gap 全是仪式性摩擦 |
| 缺陷发现力 | 20% | **1.5** | 本轮直接发现 C++ bug = 0；变异体都是我自己写的 |
| 证据链完整性（定理 → 实现） | 15% | **1.0** | `implementation-review.json` 128 项全空，工具不拦 |
| 使用成本（越高越好用） | 10% | **2.0** | opam 绕过、工具消失、schema 靠试错、硬约束靠失败发现 |
| 文档可发现性 | 10% | **2.5** | references 写得很实（甚至写了 C++ 可虚假唤醒、`set` 语义、manifest 裸文件名），但**都藏在我没读的 345 行里** |
| **加权合计** | | **2.8 / 5** | |

### 5.2 结论：价值「方向对，当前形态不够大」

**说它价值大，能拿出的最强证据是**：13 个证据包 27×13 个产物、sha 重跑完全一致、128 条定理的闭包判定。这套东西手工复刻成本很高，而且它是「可交付给第三方复核」的形态——这是它相对 `Print Assumptions` 手写脚本的真实增量。

**说它价值不够大，最硬的证据是**：
1. **本轮没靠它找到任何 C++ 缺陷**（两个真 bug 一个来自我写的 smoke，一个来自我派的盘点子任务）。
2. **它设计的可追溯性闸门形同虚设**：`implementation-review.json` 128 项全空、状态 `PENDING_HUMAN_REVIEW`，而 `refactor_prove` 照样返回 `THEOREMS_CHECKED`、`refactor_verify` 照样返回 `integrity-verified`。也就是说，**「线上跑的就是被证明的那个实现」这个最关键的对应关系，工具只提供了一张空白表格，不强制填写、也不因此拒签**。
3. **最强的集成能力我没用上，而工具也没提醒**：`references/rust-verus-projects.md` 明确要求「Rocq 转移与 Verus 规格之间的翻译一致性必须作为独立义务，用穷尽检查或 Rocq 校验过的表来闭合；并保留提取的 OCaml 作为对 Rust 的差分 oracle」。我的 Verus 核心与 Rocq Low 是**两份互不机械关联的手写物**，我用「同构」二字带过——这是本轮方法论上最大的洞，工具文档写了正确做法，但没有任何失败信号提示我漏了。

### 5.3 证伪条件（什么样的观察会推翻上面的判断）

- 若有人在**不读 references** 的情况下用 `design`+`check` 找出真实并发缺陷 → 「缺陷发现力 1.5」高估。
- 若 `implementation-review.json` 实际填满后 `refactor_verify` 会返回 `TRACEABILITY_INCOMPLETE` 或同等拒签 → 「证据链完整性 1.0」低估。
- 若 `step_refinement` / `QUEUE_REFINEMENT_CHECKED` 路线能自动生成我手写的 Low+`low_step_correspondence` → 「我手写 128 条定理」这一成本被工具覆盖，总分应显著上调。
- 若插件形态（网关）的 opam/工具注册问题只是本机环境问题、CLI 形态正常 → 「使用成本 2.0」低估。

---

## 6. 改进建议（P0–P3，每条带验收与证伪条件）

### P0 — 影响「能不能信」

**P0-1 把 `implementation-review.json` 变成硬闸门**
现状：128 项全空仍返回 `THEOREMS_CHECKED` + `integrity-verified`。
建议：`refactor_prove` 输出 `implementation_review_pending: N`；`refactor_verify` 在 items 未填时返回 `TRACEABILITY_INCOMPLETE`（而不是 `integrity-verified`）。
验收：对一个 items 全空的包调用 `refactor_verify`，必须得到非 verified 判定。
证伪：若上游明确「integrity 只对字节负责、traceability 是另一工具职责」，则应把该职责显式指派给某个工具，而不是留空。

**P0-2 修网关的 opam/工具链探测**
现状：经网关调用 `refactor_prove` 直接失败，必须绕过走 Python；`refactor_verify` 后段不可用。
建议：探测顺序改为「manifest 声明 → 环境变量 → `toolchain status` 缓存 → 常见 switch 路径」，失败时回传候选路径列表。
验收：在**不设** `OPAMROOT` 的干净 shell 里调用 `refactor_prove` 成功。
证伪：若该失败确为本地环境污染，则改为「返回可诊断错误码 + 建议命令」即可。

**P0-3 提供可对账的版本三元组**
现状：插件目录无 git，只有 semver 1.4.2；无法判断「本地是否有私有改动」。
建议：`toolchain status` 返回 `{plugin: {version, commit, dirty}, verus: {...}, rocq: {...}}`；插件分发时写入 build hash。
验收：能在一次调用里拿到三个组件的 commit/hash。
证伪：若插件发布流程本身保证同 semver 二进制一致，则该条降为 P2。

### P1 — 影响「好不好用」

**P1-1 把 references 的 5 条高代价规则提升进 SKILL.md**
实测代价最高的五条都在 `references/` 里：`set` 是谓词值不是 map key；`wait_until` 必须持锁；guarded field 不自动等于 predicate；manifest `source_files` 必须是裸文件名且必须含 `Extract.v` + `oracle_main.ml`；C++ 条件变量可虚假唤醒需谓词循环。
建议：在 SKILL.md 各工具小节内联成 5 条 bullet（各一行），references 保留详解。
验收：一个只读 SKILL.md 的执行者不再在这五处失败。

**P1-2 design 的 CSL 报错要给可操作修法**
现状：`private resource 'rank_ticket' is owned by both 'arriving_rank' and 'last_rank'`、`transfer ... has identical sender and receiver` —— 只说违规不说怎么改。
建议：附一条最小修复模板（如「把 ticket 拆成 `arrival_token`，由 arriving 交给 waiting」）。
验收：同一 gap 的错误信息里含可直接照抄的声明片段。

**P1-3 `PROOF_BUILD_FAILED` 区分「合法公理」与「可疑公理」**
现状：`funext`（Stdlib 标准公理）与 `Admitted`（真漏洞）同样被剔出审计集。
建议：三档 `closed / stdlib_axiom / suspicious_axiom`，前者可计入并注明，后者硬失败。
验收：一个只用 `funext` 的定理得到 `checked-with-stdlib-axiom`，而含 `Admitted` 的仍失败。

**P1-4 证据包目录按 sha 幂等命名**
现状：目录名为随机后缀 `fm-witness-refinement-xxxxx`，同 sha 重复 prove 生成新目录（我一轮测试后从 15 涨到 28，需自写去重脚本）。
建议：`fm-witness-refinement-<sha 前 12 位>`，已存在则复用。
验收：同 manifest 连续 prove 两次，目录数不变。

### P2 — 能力缺口

**P2-1 Verus ↔ Rocq 翻译一致性做成显式工具**
现状：`rust-verus-projects.md` 写了方法论，但无工具检查；我实际留了两份手写物的口头「同构」。
建议：对有限转移系统提供 `verify_translation`：接受 Verus 函数表 + Rocq Low step，穷举/生成对照表并出 Rocq 证书；缺证书则拒签。
验收：对我这 14 个核心跑一遍，能指出哪些（如 `decrement_decide` 的边界）确实与 Rocq 不符或未覆盖。
证伪：若该能力已由 `step_refinement` 覆盖，则本条改为「在 SKILL 里指向该字段」。

**P2-2 提供 C++ 的 guarded-invariant 抽取**
现状：`draft`/`suite` 文档面向 C 项目 + Python 符号；`review_*` 是 Python/TS/Go 特异；C++ 是我手工 grep + 手工建表（14 个文件的手工共享状态矩阵）。
建议：至少支持「给定 .cpp + `std::mutex`，输出 guarded field / 判定点 / 可能的未保护读」的静态清单。
验收：对 `worker_manager.cpp` 跑一遍，输出与我的手工清单差异 ≤ 10%。

**P2-3 把 `proof_audit` 的输出接到文档**
现状：我自己手写了信任面表；`proof_audit` 已能清点 `admit`/`assume`/`external`，但产出没被我用作输入。
建议：`refactor_prove` 的 receipt 里附 `trust_boundary_candidates`，让我这种「手写 §7」的动作变成核对而非从零写。

### P3 — 打磨

- `design` 的 256 字符 invariant 上限给「压缩提示」或允许 `short:`/`detail:` 两段。
- `check` 新增 `--explain`：列出该模型用到的语法与最接近的内置示例（我 3 次模型写错都是语法/语义）。
- `toolchain status` 里带上「本目标语言支持矩阵」，避免 `differential_fuzz` 这类工具对 C++ 是否适用靠猜。
- SKILL.md 增加一节「什么工具不适用于 C++」，正面对齐预期。

---

## 7. 对本次复盘自身的二次审视

按惯例对本报告做一遍自查，避免把复盘也写成过度断言。

### 7.1 数字一致性核对

| 报告中出现的数字 | 核对方式 | 结果 |
|---|---|---|
| 169 verified / 14 核心 | 本轮逐组件重跑求和 | ✅ 一致 |
| 128 closed / 13 manifest | 本轮全部重跑，脚本求和 | ✅ 一致（此前文档写 121 是笔误，已于本次修正为 128） |
| 78 FFI 符号 | 从 `*_ffi.rs` 正则抽取 + 14 个核心表按列求和 | ✅ 表内合计 = 78 |
| 183 UT 二进制 / 182 通过 | 本轮实际执行计数 | ✅ 一致 |
| 13 证据包 ×27 | 去重后目录数 + `evidence.json` 的 `facts[].sources` 计数 | ✅ 一致 |
| `implementation-review` 128 项全空 | **全量核对 13/13 包**：全部 `PENDING_HUMAN_REVIEW` 且所有 item 的 `source_sites` 为空 | ✅ 全量实测 |

### 7.2 断言强度分级

- **实测**（可在本机复现）：所有工具调用结果、所有计数、`PENDING_HUMAN_REVIEW` 状态、references 文本引用、插件无 git。
- **推断**（有依据但未穷尽）：`review_*` 对 C++ 不适用（基于其参数 schema 文档，未实测调用；因此若其实际可用于 C++，§2.3 该行需改）。
- **判断**（主观加权）：§5 的权重与分值、`P3` 各条的优先级。

### 7.3 本报告自身的证伪条件

1. 若审计发现我用过 `draft`/`suite`/`proof_audit` 之一 → §1「4/20」与 §2.3 清单错误。
2. 若 `implementation-review` 有任何一包已填（已全量核对为 13/13 全空）→ 该核对脚本本身错。
3. 若两个真 bug 中有一个确系 `check` 模型发现（而非 smoke / 盘点）→ §4 归因表错、总分应上调约 0.3。
4. 若 `funext` 被剔出审计集的记录有误（即实际未引用公理）→ §2.1 中 `refactor_prove` 那行的描述需改。

### 7.4 本次复盘暴露的、我自己必须修的两处过宽断言（已修）

- `docs/verified-common.md` §2 原写「a model of the MPSC pop decision exposed the tail double-advance」——**错**，是 smoke 发现的。已改为点名 smoke，并明确「本轮模型未直接发现 C++ 缺陷」。
- 同文件 §4.3 原写「Three replacements *did* change behaviour」——**错**：tail 是我自己替换引入又移除（净零），ring 与 `admits` 改在模型里、未改交付路径。已改为「**No shipped behaviour change**」并逐条说明范围。

---

## 8. 一句话结论

fm-witness 在这个 C++/Rocq/Verus 项目上的**已实现价值是「可交付的证据流水线」，加权 2.8/5**：它在证据不可否认与守卫纪律显式化上是真增量，但**本轮没有靠它找到任何缺陷，且它的可追溯性闸门（`implementation-review.json`）在 128 项全空时依然放行**。它的**设计意图比我的执行更强**——`rust-verus-projects.md` 要求的「Verus↔Rocq 翻译一致性义务」正是我留下的最大漏洞。因此最有价值的改进不是加功能，而是**把已写进 references 的强约束变成会拒签的硬闸门**（P0-1、P1-1），以及**让 agent 不必先读 345 行才知道这些约束**。
