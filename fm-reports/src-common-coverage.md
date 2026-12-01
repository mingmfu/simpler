# src/common 替换覆盖清单与最终收尾（批次十二后 · 定稿）

交付口径：每件都走完整垂直切片 —— **fm-witness design+check 真跑（含变异体负控制）→ Verus `--no-cheating` 全绿 → FFI 替换（原锁序与内存序原样保留）→ CMake 挂接 → 并发 smoke → Rocq High/Low + Extract + oracle → refactor_prove THEOREMS_CHECKED → 证据完整性逐文件重算校验**。

基线 `fab72f300`（origin/common-verus-l4），分支 `common-verus-l4`，**41 个本地提交（未 push）**。

---

## 1. 已验证组件清单（14 个核心 / 28 个 Rust 源文件 / **169 条 Verus 义务**）

| # | 组件 | 被替换的判定位置 | Verus | FFI | Rocq 定理 | 证据 sha256 前缀 |
|---|---|---|---|---|---|---|
| 1 | ThreadCompletionGate | `utils/thread_completion_gate.h` | 4 | 4 | 14 | cbe85a9a |
| 2 | CreditCallGate | `worker/credit_call_gate.h` | 13 | 8 | 12 | 26a271ae |
| 3 | MPSC 完成后邮箱 | `full_arena/aicore_completion_mailbox.h` | 9 | 5 | 13 | ab096360 |
| 4 | 生命周期（fatal latch + retained） | `utils/fatal_shutdown_latch.h`、`retained_scheduler_storage.h` | 7 | 5 | 19 | b92eeda |
| 5 | 控制命令状态机（B2） | `hierarchical/worker_manager.cpp` | 11 | 10 | 9 | 8718666e |
| 6 | MPI 批 rendezvous（P2） | `hierarchical/remote_endpoint.cpp` | 14 | 13 | 8 | 7dff73b7 |
| 7 | 环形分配器（P3） | `hierarchical/ring.cpp` | 12 | 5 | 6 | a2d07be1 |
| 8 | 控制 payload reconcile | `hierarchical/worker_manager.cpp` | 10 | 3 | ↑#5 | — |
| 9 | comm_sim barrier/撤离 | `platform_comm/comm_sim.cpp` | 10 | 3 | 7 | 683b4f2a |
| 10 | host_log 队列 + 唤醒记账 | `log/host_log.cpp` | 17 | 5 | 8 | d7150182 |
| 11 | 任务生命周期（P0 组） | `hierarchical/{types,scheduler,orchestrator}.cpp` | 30 | 10 | 10 | da2b07a5 |
| 12 | MPI 传输信用门 + exchange 分类 | `hierarchical/{mpi_direct_transport,remote_endpoint}.cpp` | 18 | 8 | 8 | a8f4d94d |
| 13 | tensormap overlay | `hierarchical/tensormap.cpp` | 7 | 4 | 7 | 8e26dc76 |
| 14 | **CCU 模块缓存** | `platform_comm/ccu/ccu_native_module.cpp` | **7** | **2** | **7** | **51b53c59** |

**Verus 合计 169 / 0 errors**（14 件全部 `--no-cheating`）。
**Rocq 合计 128 条定理 closed**，13 个证据包（每包 27 artifacts，sha256 逐文件重算匹配）。
> 说明：本表数字由脚本从 13 个 `fm-witness-refinement.json` 直接求和 + 逐组件跑 Verus 门禁得出，非人工累计；批次十一文档曾写「121 定理」为累计笔误，本版已更正为 128。

### 批次十二新增
- **#14 CCU 模块缓存**：`NativeModuleCache::load`（命中即丢弃并发构建的候选）与 `prune_expired`（只删过期）。**这是本批盘点中 ccu 唯一真正加锁的判定集**（`:232`、`:242`）。附带证明「单身份活条目 ≤1」「被丢弃候选不会被 hand-out」。
  边界如实记录：`ccu_native_module.cpp` 只在 Linux onboard 与 Linux-only UT 中编译，**本机 macOS sim 构建不链接它**；因此用「直接编译 + 链接归档（3 符号解析）+ 决策 smoke」作真实验证，而非依赖构建绿。

---

## 2. 分档信任面汇总（明确列出，不含糊）

| 信任面 | 位置 | 为什么不在证明内 |
|---|---|---|
| 物理原子指令与内存序 | 所有 FFI 边界 | 证明的是**决策**；`__atomic_*`/CAS 语义按架构契约信任 |
| 互斥量 / 条件变量实现 | 全部 | 锁正确性按 pthread 信任；已验证**持锁期间的不变式**与分类 |
| mmap / shm / munmap 生命周期 | `ring.cpp`、`comm_sim.cpp` | 系统调用语义不在模型内；已验证**何时**调用 |
| f64 时钟比较 | control-command、各超时 | 由指针序同构承载，nat 快照抽象；数值精度不在证明内 |
| mailbox CAS 物理层 | #3 完成后邮箱 | `open_atomic_invariant` 单原子操作限制；升级唯一路径是 token-machine 工程（≈重写物理层）。**维持分档** |
| 设备侧 volatile / 屏障发布 | `ccu_device_submission.h:115-138`、`ccu_completion.h:25-41` | 正确性 = 设备内存模型 + `dcci/dsb` 语义；形式化只能证「我按此顺序写」，不能证「设备看到了」 |
| 域所有权状态机 | `ccu_domain_owner.cpp`、`ccu_run_lifecycle.cpp` | 裸 bool 无锁，依赖**每域单线程约定**；改原子属接口语义变更，验证「假设单线程」的状态机收益低于成本（见 C6） |
| aicpu_loader 命名隔离 | `aicpu_loader/`（README、`load_aicpu_op.cpp:93-96`） | 源码**无任何并发原语**（两轮 grep 复核：mutex/atomic/CAS/memory_order/once_flag 全 0 命中）；历史 P0 缺陷靠 device_id 文件名隔离，依赖**目录创建原子性**，无运行时校验 → **假设依赖，非已解决** |
| 子进程 fork/exec/waitpid | `worker_manager.cpp` | 进程语义不在模型内；已验证**死亡判定后的处置**（#8） |
| 信号量计数累积 | host_log | token 无上界是真实语义；wf 只断言 `consumed <= published` |

---

## 3. 缺陷与缺口分类（issue.md 为准，此处摘要）

| 类别 | 条目 |
|---|---|
| **确认可达缺陷**（主线程复核） | B1（detached DNS 线程泄漏）、B2（控制命令默认无限期 + 持 `mailbox_mu_` 自旋队头阻塞）、N1（毒化后 "reconciled cleanup" 通道不可达） |
| **上游注释自认的取舍**（低危） | B3（MPI group 超时 → 远端孤儿执行）、B4（`close()` 最长阻塞 `runtime_timeout_s`） |
| **条件性缺口**（当前不可达） | C2（AICPU 越界早退跳过 arrive）、C3（`init` 领导者屏障无逃生）、**C4**（`can_stage_run_on_worker` 读 BUILDING 未发布字段）、**C5**（`drained()` 在 close 后恒 false，reclaim 闸门语义反向） |
| **info 观察** | C1、**C6**（无锁 bool 状态机的单线程约定依赖）、**C7**（`Worker::initialized_` 非原子）、N2、M1 |
| **已在本仓修复的真 bug** | MPSC 邮箱 `tail` 双重推进（1600 条并发消费 smoke 抓出，dup=0/missing=0） |

### 批次十二的调用链复核细节（C4 / C5）
- **C4**：槽位置 BUILDING 即入 `run->task_slots`（[orchestrator.cpp:1212-1215](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L1212-L1215)），而 `target_worker_ids` 到 [:1278](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L1278) 才写。但 `begin_run` 在 [:84](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L84)/[:102](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L102) 对第二 builder 直接 throw（**同时只允许一个 run 处于 building**），且扫槽位前有 `if (!submission_closed) return false`（[:567](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L567)）。唯一窗口是失败路径 [:421→:424→:431](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L421-L431) 之间。**修复建议（一行零风险）**：可扫集合收窄为 `{PENDING, READY}`（BUILDING 槽不在任何 ready 队列，永不会被 stage）。
- **C5**：`drained()` 的 `!closed_` 是 `backend_` 置空后的**空指针短路保护**，副作用是 close 成功后 `drained()` 恒 false，而 7 处调用点全以 `!drained()` 作**拒绝**闸门（`comm_hccl.cpp:1075/1076/1085/2762/2804/2877/2912/2917`）——已 close 的 owner 是最 drained 的状态却被永久拒绝。**修复建议**：`if (closed_) return true;` 保留空指针保护，不改变 `close()` 自身前置判定。

---

## 4. 遗留待办与理由（不跳过、不粉饰）

| 面 | 状态 | 理由 / 后续路径 |
|---|---|---|
| `platform_comm/remote_wire.cpp` | **不在 platform_comm** | 实际位于 `hierarchical/remote_wire.cpp`；经复核**零并发原语**（mutex/atomic/CAS 全 0 命中），无需替换 |
| `comm_host` | **不存在** | 全仓 `find` 零结果；platform_comm 实际 17 个文件已全部盘点 |
| `aicpu_loader/` | 无并发原语 | 唯一同步设施是 `aicpu_dispatcher.cpp` 的 `wmb()`/`cache_flush_range()` 与 POSIX `EEXIST` 原子性；信任面已记 §2 |
| `hierarchical/scope.cpp` | 零并发原语 | `scope.h:20` 原文「single-threaded, no locking required」；另记 `ScopeFrame&` 跨 `release_fn` 回调存活的悬垂风险为 info（未列入缺陷表，需构造特定用法） |
| `hierarchical/worker.cpp` | 仅 `std::call_once` | `initialized_` 非原子但 init/close 单线程（C7） |
| `run_exchange` 的 DONE 臂载荷校验 | 保留原样 | 三条校验各有不同诊断消息；属**报文校验**而非并发判定，边界如实记录 |
| `on_consumed` 幂等双 CAS | 未单独替换 | 「恰好一次」由 #11 的 consume gate 引理承担；双 CAS 语义按硬件契约信任 |
| `build/ut` 中 8 个目标链接失败 | 基线预存 | `*_diagnostic_capacity_refusal_phase`、`*_sim_region_banks` 缺 `runtime_collect_completion_feedback_impl`；已在 stash 基线树复现同样失败 |

---

## 5. 证明过程暴露的规格偏差与缺陷（证明的实际收益）

1. 控制命令 `admits` 谓词漏「未毒化」前提（#5）——Low 对应证明卡死暴露。
2. 环形分配器 `low_step_fn` 差一（#7）——depart 应比较事后计数。
3. `unmap_is_last` 单支陈述不可证（#9）——改析取形式（early departure 留 `gone+1 = nranks`）。
4. host_log token 上界不自保持（#10）——信号量可累积，收紧为 `consumed <= published`。
5. **MPSC 邮箱 `tail` 双重推进真 bug**（#3）——1600 条并发消费 smoke 抓出并修复。
6. **consume gate 双份实现**（#11）——`scheduler.cpp:465` 与 `orchestrator.cpp:1788` 各一份，任一漂移会让 `active_tasks` 永不归零、run fence 永久挂起；现已证明一次、两处调用。
7. **`drained()` 极性可疑**（批次十二，C5）——`!closed_` 是空指针保护但造成 reclaim 闸门语义反向。
8. **`can_stage_run_on_worker` 扫 BUILDING 未发布字段**（批次十二，C4）——结构性成立、当前不可达，附一行修复。

---

## 6. 终检（批次十二）

- **全量构建**：`pip install --no-build-isolation .` **rc=0**（须设 `VERUS_ROOT`，`PATH` 含 `/opt/homebrew/bin`）。
- **Verus 门禁**：14 组件 **169 verified / 0 errors**。
- **C++ UT**：全树构建后 **211 个二进制全部运行，唯一「失败」是 `test_fake_child_kernel.so`（这是夹具 bundle，不是测试可执行文件）⇒ 210/210 测试可执行全部通过**。8 个目标链接失败为基线预存。
- **pytest**：`tests/ut/py` **37 collection errors**，全部 `ModuleNotFoundError: No module named 'torch'` —— 预存环境缺口，与本项目改动无关，如实记录。
- **磁盘**：构建前可用 14Gi（批次十一清理 `jest_dx` 8.6G + `pytest-of-ming` 2.3G 后保持），未触发 ENOSPC。

---

## 7. 提交列表（41 个，本地未 push）

`git log --oneline origin/common-verus-l4..HEAD` 可完整列出。最近 8 条：

```
8bf1e7674 Update: record the CCU module-cache refinement evidence in issue.md
f3d739454 Update: record C4-C7 from batch 12's call-chain review in issue.md
6a73dfb25 Add: Verus-verified CCU module-cache decisions with Rocq refinement
4a307bc50 Update: final src/common replacement coverage manifest after batch 11
7a87b89e1 Update: link the new verified components into the UT tree
5b16698f1 Update: record the explicit grading rationale for the ccu/aicpu_loader surfaces
3343d474e Add: Verus-verified tensor-map overlay bookkeeping with Rocq refinement
8c0caeca9 Add: Verus-verified MPI transport credit gate and exchange classification
0cb7d052d Add: Verus-verified hierarchical task-lifecycle decisions with Rocq refinement
```

---

## 8. 结论

src/common 的**决策层**并发逻辑已系统替换并证明：**14 个验证核心、169 条 Verus 义务、128 条 Rocq 定理、13 个可复算完整性的证据包、210/210 UT 通过**。

边界可审计：**判定被证明，物理层被逐项显式信任**（§2）；未替换的面全部给出理由（§4）——包括「文件其实不在声称的目录」「文件根本不存在」这类盘点纠错，也包括设备侧与命名隔离属**信任面而非遗漏**（判据落在硬件/文件系统层，不在 C++ 内存模型层，§2 已写明）。

证明产出了 8 项规格偏差与缺陷（§5），其中 MPSC `tail` 双推进与 consume gate 双份实现是真实可达缺陷 —— 这是「线上跑的就是被证明的那个实现」这一目标的实际收益。
