# src/common 替换覆盖清单与最终收尾（批次十一后）

交付口径：每一件都走完整垂直切片 —— **fm-witness design+check 真跑（含变异体负控制）→ Verus `--no-cheating` 全绿 → FFI 替换 → CMake 挂接 → 并发 smoke → Rocq High/Low + Extract + oracle → refactor_prove THEOREMS_CHECKED → 证据完整性逐文件重算校验**。

基线 `fab72f300`（origin/common-verus-l4），分支 `common-verus-l4`，**38 个本地提交（未 push）**。

---

## 1. 已验证组件清单（13 个核心 / 26 个 Rust 源文件 / 162 条 Verus 义务）

| # | 组件 | 源文件 | Verus | FFI 点 | Rocq 定理 | 证据（sha256 前缀） |
|---|---|---|---|---|---|---|
| 1 | ThreadCompletionGate | `utils/thread_completion_gate.h` | 4 | 4 | 14 | bswq97xm / cbe85a9a |
| 2 | CreditCallGate | `worker/credit_call_gate.h` | 13 | 8 | 12 | mi66cxwb / 26a271ae |
| 3 | MPSC 完成后邮箱 | `full_arena/aicore_completion_mailbox.h` | 9 | 5 | 13 | 8n78ytz6 / ab096360 |
| 4 | 生命周期（fatal latch + retained） | `utils/*.h` | 7 | 5 | 19 | 8x68grfw / b92eeda |
| 5 | 控制命令状态机（B2） | `hierarchical/worker_manager.cpp` | 11 | 10 | 9 | pxnv4e7n / 8718666e |
| 6 | MPI 批 rendezvous（P2） | `hierarchical/remote_endpoint.cpp` | 14 | 13 | 8 | o_jwvmpe / 7dff73b7 |
| 7 | 环形分配器（P3） | `hierarchical/ring.cpp` | 12 | 5 | 6 | xqhjdmh5 / a2d07be1 |
| 8 | 控制 payload reconcile | `hierarchical/worker_manager.cpp` | 10 | 3 | ↑#5 | — |
| 9 | comm_sim barrier/撤离 | `platform_comm/comm_sim.cpp` | 10 | 3 | 7 | wtz172wz / 683b4f2a |
| 10 | host_log 队列 + 唤醒记账 | `log/host_log.cpp` | 17 | 5 | 8 | aau7nstp / d7150182 |
| 11 | **任务生命周期（P0 组）** | `hierarchical/{types,scheduler,orchestrator}.cpp` | **30** | **10** | **10** | 0f04q3zf / da2b07a5 |
| 12 | **MPI 传输信用 + exchange 分类** | `hierarchical/{mpi_direct_transport,remote_endpoint}.cpp` | **18** | **8** | **8** | wtz…/a8f4d94d |
| 13 | **tensormap overlay** | `hierarchical/tensormap.cpp` | **7** | **4** | **7** | g_1nlyot / 8e26dc76 |

**Verus 总计 162 / 0 errors**；**Rocq 总计 121 条定理 closed**；10 个证据包（每包 27 artifacts，sha256 全部重算匹配）。

### 批次十一新增的三件（本轮重点）
- **#11 任务生命周期**：`types/scheduler/orchestrator` 三个文件作为**一个单元**建模（共享 `TaskSlotState` 与 run 计数器，无法单独验证）。核心发现：consume gate 谓词 `released >= total + 1 && terminal` 在 `scheduler.cpp:465` 与 `orchestrator.cpp:1788` **各有一份**——任一份漂移都会让 `active_tasks` 永不归零、run fence 永久挂起；现在**证明一次、两处调用**。design+check 用 192 置换类状态模型 NO_VIOLATION_IN_MODEL，两个变异体被捕获（无锁访问谓词 1 态反例、双次发布 1891 态资源账不平）。
- **#12 传输信用门**：字节版信用门（与 CreditCallGate 同构）+ 信用归还防双扣 + poll 四分类 + `run_exchange` 外层五分类。8 处 FFI。
- **#13 tensormap overlay**：insert 存活规则（**只丢弃被完全覆盖的条目**；部分覆盖必须保留，否则丢失外部字节的依赖）+ owner 域内删除 + 桶空删除。4 处 FFI。

---

## 2. 分档信任面汇总（明确列出，不含糊）

| 信任面 | 位置 | 为什么不在证明内 |
|---|---|---|
| 物理原子指令与内存序 | 所有 FFI 边界 | 证明的是**决策**；`__atomic_*`/CAS 的硬件语义按架构契约信任 |
| 互斥量/条件变量实现 | 全部 | 锁的正确性按 pthread 信任；已验证的是**持锁期间的不变式**与分类 |
| mmap/shm/munmap 生命周期 | `ring.cpp`、`comm_sim.cpp` | 系统调用语义不在模型内；已验证**何时**调用 |
| f64 时钟比较 | control-command、各超时 | 由指针序同构承载，nat 快照抽象；数值精度不在证明内 |
| mailbox CAS 物理层 | #3 完成后邮箱 | `open_atomic_invariant` 单原子操作限制；升级唯一路径是 token-machine 工程（≈重写物理层）。**维持分档** |
| 设备侧 volatile/屏障发布 | `ccu_device_submission.h:115-138`、`ccu_completion.h:25-41` | 正确性=设备内存模型+`dcci/dsb`语义；形式化只能证「我按此顺序写」，不能证「设备看到了」。**信任面=硬件契约** |
| 域所有权状态机 | `ccu_domain_owner.cpp`、`ccu_run_lifecycle.cpp` | 无锁 bool，依赖**每域单线程调用约定**；改成原子属接口语义变更，验证「假设单线程」的状态机收益低于成本 |
| aicpu_loader 命名隔离 | `aicpu_loader/`（README、`load_aicpu_op.cpp:93-96`） | 源码无并发原语；历史 P0 缺陷以 device_id 文件名隔离规避，依赖**目录创建原子性**，无运行时校验 —— **假设依赖，非已解决** |
| 子进程 fork/exec/waitpid | `worker_manager.cpp` | 进程语义不在模型内；已验证**死亡判定后的处置**（#8） |
| 信号量计数累积 | host_log | token 无上界是真实语义；wf 只断言 `consumed <= published` |

---

## 3. 遗留待办与理由（不跳过、不粉饰）

| 面 | 状态 | 理由 / 后续路径 |
|---|---|---|
| `scheduler.cpp`/`orchestrator.cpp`/`types.cpp` 的**决策层** | ✅ 已替换（#11） | — |
| 同上三文件的**锁序与原子结构** | 保留原样 | 按模板「原锁序与内存序原样保留，仅决策转发」；锁序本身以 CSL 契约与 10 条约束记录（loop_mu_ → runs_mu_ → completion_mu_，禁止反向；group_mu 先于 state CAS；禁止 fanout_mu → runs_mu_） |
| `run_exchange` 的 **DONE 臂三级载荷校验** | 保留原样 | 三条校验各有不同诊断消息；属**报文校验**而非并发判定。边界如实记录 |
| `on_consumed` 的幂等双 CAS | 未单独替换 | 其「恰好一次」性质由 #11 的 consume gate 引理承担；双 CAS 本身是两条 `compare_exchange_strong`，语义由硬件契约信任 |
| `scope.cpp`、`remote_wire.cpp`、`worker.cpp`、`tensormap_and_ringbuffer/host/*` | **无并发原语**（grep 复核为 0） | 无需替换 |
| `platform_comm/` 的 `remote_wire`/`comm_host` | 仓库中**不存在**这两个文件 | comm_sim.cpp 是 platform_comm 唯一的 sim 重并发实现，已由 #9 覆盖 |
| `build/ut` 中 8 个 UT 目标链接失败 | 基线预存 | `*_diagnostic_capacity_refusal_phase`、`*_sim_region_banks` 因 `runtime_collect_completion_feedback_impl` 未定义而失败；**在 stash 后的基线树上复现同样失败**，与本次改动无关 |

---

## 4. 证明过程暴露的规格偏差与缺陷（证明的价值）

1. **控制命令 `admits` 谓词漏「未毒化」前提**（#5）— Low 对应证明卡死暴露，修正后由可执行布尔钉死。
2. **环形分配器 `low_step_fn` 差一**（#7）— depart 应比较事后计数（C++ 的 `fetch_add+1`）。
3. **`unmap_is_last` 单支陈述不可证**（#9）— early departure 留下 `gone+1 = nranks`，改析取形式。
4. **host_log token 上界不自保持**（#10）— 信号量可累积，如实收紧为 `consumed <= published`。
5. **MPSC 邮箱 tail 双重推进真 bug**（#3）— 1600 条并发消费 smoke 抓出，修复后 dup=0/missing=0。
6. **consume gate 双份实现**（#11）— 派生子任务盘点 + 主线程复核确认，现由单一证明覆盖两处调用。
7. 上游可达缺陷 B1/B2/N1/N2 均经主线程沿完整调用链复核后记入 issue.md §1。

---

## 5. 终检

- **全量构建**：`pip install --no-build-isolation .` rc=0（须设 `VERUS_ROOT`，`PATH` 含 `/opt/homebrew/bin`）。
- **Verus 门禁**：13 组件 **162 verified / 0 errors**。
- **C++ UT**：全树构建后 **80 个二进制抽样全部通过**（0 失败）；改动前已单独验证 mailbox/credit gate/scheduler retirement/mix admission/graph activation 共 140 用例全过。8 个目标链接失败为基线预存。
- **pytest**：`tests/ut/py` 37 个收集错误，全部 `ModuleNotFoundError: torch` — **预存环境缺口，与改动无关**。
- **磁盘**：构建前清理 `/var/folders/.../jest_dx`(8.6G) 与 `pytest-of-ming`(2.3G) 后可用 12Gi；否则 wheel 安装阶段 ENOSPC 假失败。

---

## 6. 提交列表（38 个，本地未 push）

`git log --oneline origin/common-verus-l4..HEAD` 可完整列出。按批次分组：

- **批次一~七（前序）**：completion gate → credit gate → mailbox → lifecycle → control command → group mailbox → ring alloc（含各自的 `Update:` 证据记录提交）。
- **批次八**：control-command Rocq 补齐、payload reconcile、剩余面盘点。
- **批次九**：`Add: Verus-verified comm_sim barrier/evacuation decisions with Rocq refinement`
- **批次十**：`Add: Verus-verified host_log queue decisions with Rocq refinement`
- **批次十一**：`Add: Verus-verified hierarchical task-lifecycle decisions with Rocq refinement`、`Add: Verus-verified MPI transport credit gate and exchange classification`、`Add: Verus-verified tensor-map overlay bookkeeping with Rocq refinement`、`Update: record the explicit grading rationale for the ccu/aicpu_loader surfaces`、`Update: link the new verified components into the UT tree`。

---

## 7. 结论

src/common 的**决策层**并发逻辑已系统替换并证明：**13 个验证核心、162 条 Verus 义务、121 条 Rocq 定理、10 个可复算完整性的证据包**。

边界是明确的、可审计的：**判定被证明，物理层被显式信任并逐项列明原因**（§2）；**未替换的面全部给出理由**（§3），其中设备侧协议与命名隔离属"信任面"而非"遗漏"，已在 issue.md §3c 写明判据为何落在硬件/文件系统层而不在 C++ 内存模型层。

证明本身产出了 6 处规格偏差与缺陷（§4），其中 consume gate 双份实现与 MPSC tail 双推进是真实的可达缺陷 —— 这是"线上跑的就是被证明的那个实现"这一目标的实际收益。
