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
| 我实际用到的 | **6 个**：`design`、`check`、`refactor_prove`、`refactor_verify`、`preflight`（批次四 2 次，子任务）、`proof_audit`（批次四 2 次，子任务） | 实测（`fm-reports/sub-batch4-lifecycle.md` §6 运行总账 + 会话记录） |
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

### 2.3 未使用的（14 个；原写 16 个，`preflight`/`proof_audit` 经查已用过，见下）

| 未用工具 | 它本该解决的问题 | 我实际怎么替代的 |
|---|---|---|
| ~~`preflight`~~ | ~~提供可用证据路线~~ | **更正：批次四由子任务真跑过 2 次**（结果 L4 `BLOCKED_INPUT`）；我后续批次没再用 |
| ~~`proof_audit`~~ | ~~清点假设与信任边界~~ | **更正：批次四真跑过 2 次**（`INCOMPLETE` / `NO_RUST_SOURCES`，因目标是 C++ 非 Rust）；信任面表 §7 仍是我手写 |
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
| **N1（毒化后 reconcile 通道不可达）—— §1 确认可达缺陷之一** | 由**fm-witness `check` 的 M1-TOX 性质模型机械抓出**：20 状态最短反例，`word_idle False expected True`，digest `61e74f57…` | **这是工具的直接发现**，且随后被性质化为 Rocq High 的可达性命题 |
| B2 的挂死是真的（毒化门必需） | **M1-MUT 变异体**：移除毒化门后 caller 死等 `done_cv`（119 态反例） | **工具的直接贡献**：把「上游注释自认的取舍」变成机械证据 |
| M2-MUT：撤回跳过 `leader_running` 检查 → 整批楔死（142 态） | **`check` 变异体** | **直接贡献**：证明该检查必需 |
| M3-MUT：release 丢锁外 notify → `alloc_blocked` 永卡（398 态） | **`check` 变异体** | **直接贡献**：证明通知协议必需 |
| B1 / B2 / B3 / B4 / C2 / C3 | 批次四 L4 分析（`design`×3 → READY，`check`×13 基线模型 + `fm-reports/sub-hierarchical-comm.md`、`sub-batch4-lifecycle.md`） | **流程贡献**：是这条 L4 路线把「该审哪一层、审到什么深度」定下来的 |
| MPSC `tail` 双推进（我自己替换引入的缺陷） | **我写的 8×200 并发 smoke** | **零**（此前我在英文文档里写成「模型暴露」是错的，已修正） |
| consume gate 双份实现 | **只读子任务盘点 + 我读码** | **零** |
| `admits` 漏「未毒化」、ring 差一、`unmap` 陈述、host_log token 上界 | **Rocq 证明失败逼出来的** | **间接但关键**：`Print Assumptions` 的闭包判定 + 证据打包让「规格不成立」变成必须处理的硬失败 |
| 并发协议的守卫纪律被显式化、模型判别力被证明 | **`design` + `check`** | **这是工具的直接贡献** |
| 证据不可否认（同 sha 重跑一致） | **`refactor_prove` 的打包与 digest** | **直接贡献，且难以自行复刻** |

结论：**本轮 realized value 集中在「证据纪律」与「守卫纪律显式化」，而「找 bug」这一项是零。**

---

### 4.5 最大的一块工具贡献：它指挥了整条流程

§4 的归因表只回答了「产物是谁写的」，没有回答「**是谁决定要做这些产物的**」。后者才是本次的主项。

事实是：这套垂直切片（CSL design → 带变异体的 check → Verus `--no-cheating` → FFI → Rocq High/Low + Extract + oracle → `refactor_prove` → 证据校验）**不是我发明的**。它是 fm-witness 的 `SKILL.md` + `references/` 给出的 L1–L4 证据阶梯和每阶段验收判据，我只是执行者。具体到「没有它就不会做」的动作有 8 条，逐条列在 §5.2 的表里——其中第 3 条（**模型必须能被一个自造变异体抓破，其「无违反」才算数**）和第 5 条（**非 closed 一律不算，靠 `Print Assumptions` 判**）是两条最不直观、也最能防自欺的规则，而它们都不会自己出现在一个工程师的直觉里。

这也解释了为什么我在 §4 里能诚实地写「两个真 bug 不是它找到的」而不减损它的价值：**它的贡献不在「替你搜 bug」，而在「让你生产出足以让 bug 无法藏身的证据结构」**。把这两个不同的东西混在一个分数里，就是初版 2.8 分的错误来源。

## 5. 价值判断

### 5.1 加权评分（本次使用形态 = 插件 + C++/Rocq/Verus 目标）

| 维度 | 权重 | 得分（/5） | 依据 |
|---|---|---|---|
| **流程知识传递**（知道该做什么、做到什么程度算完成） | **30%** | **5.0** | **这是最大的一块价值，见 §4.5。**L1–L4 证据阶梯、每阶段验收判据（design 要 READY；check 必须配变异体才算判别力；L4 必须做 oracle 对账）、manifest/证据包规范形状都由它给出。没有它我不会走这条路 |
| **缺陷发现力**（含机械证据，不只是"找到 bug"） | **25%** | **4.0** | **N1 由 M1-TOX 机械抓出（§1 确认可达缺陷之一）**；M1-MUT / M2-MUT / M3-MUT 各自把一道闸门证成必需（119/142/398 态反例）；M1a/M2a/M2b/M3a 四个基线清掉三条核心协议。扣分：我的批次 9–12 用法没再出新发现 |
| 证据不可否认性与可复现 | 20% | **4.5** | 13 包全部重算匹配、sha 重跑一致；扣分仅在无 commit 可对账 |
| 证据链完整性（定理 → 实现） | 12% | **1.0** | `implementation-review.json` **13/13 包全量核对**为空，工具不拦 |
| 使用成本（越高越好用） | 8% | **2.0** | opam 绕过、工具消失、schema 靠试错 |
| 文档可发现性 | 5% | **2.5** | references 写得很实，但都藏在我没读的 345 行里 |
| **加权合计** | | **3.8 / 5** | |

> **评分修订轨迹（如实留痕，不悄悄改数）**
> - **初版 2.8/5**：只按「它帮我找到几个 bug」计分，且错记为「check 零发现」。**度量对象错误 + 事实错误。**
> - **二版 3.5/5**：加「流程知识传递 30%」修正度量对象，但沿用了「check 零发现」的错误事实。
> - **本版 3.8/5**：核实 `sub-batch4-lifecycle.md` §6 后，**恢复「缺陷发现力」25% 并给 4.0**——N1 确由 M1-TOX 机械抓出，三个 MUT 变异体各自证成一道闸门必需。同时把 `preflight`/`proof_audit` 从「未用」更正为「批次四用过 2 次」。
> 三次修订的净效果：从 2.8 → 3.8，**全部来自纠正我自己的错误陈述，与工具无关**。

### 5.2 结论：价值大，但它的大在「方法论」而非「查 bug」

**最强证据（这是主项）**：下面这 8 件事，**如果没有 fm-witness 指挥，我不会做，很多人也不知道要做**——

| # | 具体动作 | 不知道会怎样 |
|---|---|---|
| 1 | 写 Verus 之前先跑 CSL design，声明 actor / private resource / shared handle / 每 resource 的 guard | 直接上手写 Verus，不变式凭直觉挑，漏掉「哪一个共享对象由哪把锁守护」这一层 |
| 2 | design 必须 `DESIGN_READY` 才算过；`CONTRACT_GAPS` 要补声明 | 把「我大致想清楚了」当成完成，后面证明阶段才发现前提不成立 |
| 3 | check 先跑对照模型，**再人为加一个变异体，必须被抓到** | 得到一个 `NO_VIOLATION_IN_MODEL` 就以为模型对了——而一个抓不到任何东西的模型，其「无违反」毫无意义。这一条是本方法论里最不直观、也最能防自欺的一步 |
| 4 | L4 的定义包含**「提取的 oracle 与实际实现对账」**，不只是「定理过了」 | 停在「证完了」，但没有证据说明证明覆盖的是线上跑的那份逻辑 |
| 5 | 用 `Print Assumptions` 判 closed，非 closed 一律不算 | 我 `ControlHigh` 里那个 `Admitted` 残留会被当成「已证明」交付——**这是本工具实际救回来的一处** |
| 6 | 证明产物必须打成 27 件证据包 + digest，可被第三方重算 | 只有一堆 `.v` 文件和一句「我证过了」，评审无从下手 |
| 7 | manifest 的规范形状（裸文件名、必须含 `Extract.v`/`oracle_main.ml`、`compile_order`） | 每换一个项目就要重新发明一套组织方式，且证据不可机器校验 |
| 8 | 存在 `step_refinement` / `QUEUE_REFINEMENT_CHECKED` 这种「更强的一档」 | 我不知道还能要求 typed step correspondence，只能停在手写 `low_step_correspondence` |

把这 8 条换成一句话：**它给的不是「答案」，是「该问哪些问题、答到什么程度算数」。**这恰恰是形式化验证最难传承的部分——绝大多数团队卡住的不是技术，是不知道该从哪一步开始、什么时候可以停。

**同时它的问题也是真的**（不因此上修而淡化）：
1. ~~本轮它没直接发现 C++ 缺陷~~ —— **这条我写错了，必须先更正**：`issue.md` §1 的确认可达缺陷 **N1** 正是 fm-witness `check` 的 **M1-TOX 变异体用一个 20 状态反例机械抓出来的**（`word_idle False expected True`，digest `61e74f57…`），而且它被进一步性质化成 Rocq High 里的「reconcile 通道可达性」命题。此外 **M1-MUT / M2-MUT / M3-MUT 三个变异体各自把一道闸门证成「必需」**（分别 119 / 142 / 398 态反例），这本身也是发现——它把「上游注释自认的取舍」升级成机械证据。真正的情况是：**批次四那条 L4 分析线上，check 是有发现的；只是我后续批次 9–12 的用法没收成，我误把「我后几批没抓到」写成了「它没抓到」。**
2. **可追溯性闸门形同虚设**：13/13 包 `implementation-review.json` 全空、状态 `PENDING_HUMAN_REVIEW`，而 `refactor_prove` 照样 `THEOREMS_CHECKED`、校验照样通过。**「线上跑的就是被证明的那个实现」这个最关键对应关系，工具只给了一张空白表格。这是它当前最该修的一处。**
3. **最强的集成能力我没用上，工具也没提醒**：`references/rust-verus-projects.md` 要求「Rocq 转移与 Verus 规格之间的翻译一致性作为独立义务，用穷尽对照表 + Rocq 证书闭合，并保留 OCaml 作差分 oracle」。我的 Verus 核心与 Rocq Low 是**两份互不机械关联的手写物**，用「同构」二字带过——这是本轮方法论上最大的洞。
4. **这些知识都躺在 345 行 references 里**，而 agent 实际只自动加载 87 行 SKILL.md。所以「方法论的传递」在本次是**打了折扣的传递**。

### 5.3 证伪条件（什么样的观察会推翻上面的判断）

- 若有人能**在不接触 fm-witness 的前提下**自主走完 design→check(变异体)→Verus→FFI→Rocq High/Low→prove→verify 并交付可复算证据 → 「流程知识传递 5.0」严重高估，总分应回落到 3.0 以下。
- 若 `implementation-review.json` 实际填满后 `refactor_verify` 返回 `TRACEABILITY_INCOMPLETE` 或同等拒签 → 「证据链完整性 1.0」低估，总分上调约 0.4。
- 若 `step_refinement` 路线能自动生成我手写的 Low + `low_step_correspondence` → 我的手写成本被工具覆盖，「流程知识传递」的含金量进一步上升，总分上调至 4.0 左右。
- 若插件形态（网关）的 opam/工具注册问题只是本机环境问题、CLI 形态正常 → 「使用成本 2.0」低估，总分上调约 0.2。
- 若 §5.2 那 8 条里有一半其实是我原有的习惯而非技能所授 → 「流程知识传递 5.0」需下调；**这条是本报告最该被质疑的一条断言**，因为它依赖我对自身「不知道会怎样」的判断。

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
3. ~~若两个真 bug 中有一个确系 `check` 模型发现~~ → **已证实**：N1 确由 M1-TOX 抓出，归因表已改，总分由 3.5 上调至 3.8。此条已关闭。
4. 若 `funext` 被剔出审计集的记录有误（即实际未引用公理）→ §2.1 中 `refactor_prove` 那行的描述需改。

### 7.4 本次复盘暴露的、我自己必须修的**四处**错误陈述（已修）

**其中两处是「漏报」（比过宽断言更该罚）**：
- 原写「本轮没靠它找到任何 C++ 缺陷」——**事实错误**：`issue.md` §1 的 **N1** 正是 `check` 的 M1-TOX 变异体机械抓出的（20 态反例，digest `61e74f57…`）。我把「我后几批没抓到」写成了「它没抓到」。
- 原写「`preflight`/`proof_audit` 从未使用」——**事实错误**：`sub-batch4-lifecycle.md` §6 记录两者各真跑 2 次（`L4 BLOCKED_INPUT` / `NO_RUST_SOURCES`）。

**另两处是「过宽」**：

- `docs/verified-common.md` §2 原写「a model of the MPSC pop decision exposed the tail double-advance」——**错**，是 smoke 发现的。已改为点名 smoke，并明确「本轮模型未直接发现 C++ 缺陷」。
- 同文件 §4.3 原写「Three replacements *did* change behaviour」——**错**：tail 是我自己替换引入又移除（净零），ring 与 `admits` 改在模型里、未改交付路径。已改为「**No shipped behaviour change**」并逐条说明范围。

---

## 8. 一句话结论

fm-witness 在这个 C++/Rocq/Verus 项目上是**「方法论 + 证据流水线」，加权 3.8/5**。

它的价值有三块，按分量排：①**流程知识传递**——它指挥了整条 design→check(变异体)→Verus→FFI→Rocq→prove→verify 路线与每阶段验收判据，这套东西原本只在少数人脑子里；②**缺陷发现力有实证**——`issue.md` §1 的确认可达缺陷 **N1 由 `check` 的 M1-TOX 性质模型机械抓出**（20 态反例），另有三个变异体各自把一道闸门证成必需；③**证据不可否认**——13 包 ×27 产物、sha 重跑一致。

剩下的真问题只有一个，但很关键：**它的可追溯性闸门（`implementation-review.json`）在 13/13 包全空时依然放行 `THEOREMS_CHECKED` 与 `integrity-verified`**。而它的**设计意图比我的执行更强**——`rust-verus-projects.md` 要求的「Verus↔Rocq 翻译一致性义务」正是我留下的最大漏洞。

因此最有价值的改进不是加功能，而是：**把已写进 references 的强约束变成会拒签的硬闸门**（P0-1），**让 agent 不必先读 345 行才知道这些约束**（P1-1），以及**把 `step_refinement` 这类更强档位显式提示出来**（P2-1）。
