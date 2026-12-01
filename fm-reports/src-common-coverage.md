# src/common 替换覆盖清单与收尾总结

本文件是「用形式化验证代码替换 src/common 并发实现」这一工作的最终交付清单：
已替换组件、验证资产、**尚未替换的并发面（如实列明与理由）**、分档信任面汇总、提交列表。

基线：`fab72f300`（origin/common-verus-l4），当前分支 `common-verus-l4`，32 个本地提交（未 push）。

---

## 1. 已替换组件（10 个验证决策核心 / 20 个 Rust 源文件）

每一件都是同一垂直切片：**fm-witness design+check 真跑 → Verus `--no-cheating` 全绿 → FFI 替换 → CMake 挂接 → 并发 smoke → Rocq High/Low 精化 → refactor_prove 证据包 + 完整性校验**。

| # | 组件 | Verus | FFI 调用点 | Rocq 定理 | 证据包（sha256 前缀） |
|---|---|---|---|---|---|
| 1 | ThreadCompletionGate（`utils/thread_completion_gate.h`） | 4 | 4 | 14 closed | bswq97xm / cbe85a9a |
| 2 | CreditCallGate（`worker/credit_call_gate.h`） | 13 | 8 | 12 closed | mi66cxwb / 26a271ae |
| 3 | MPSC 完成后邮箱（`full_arena/aicore_completion_mailbox.h`） | 9 | 5 | 13 closed（1 条引 funext 公理已剔除并注记） | 8n78ytz6 / ab096360 |
| 4 | 生命周期（`utils/fatal_shutdown_latch.h`、`retained_scheduler_storage.h`） | 7 | 5 | 19 closed | 8x68grfw / b92eeda |
| 5 | 控制命令状态机（`hierarchical/worker_manager.cpp`，B2） | 11 | 10 | 9 closed | pxnv4e7n / 8718666e |
| 6 | MPI 批 rendezvous（`hierarchical/remote_endpoint.cpp`，P2） | 14 | 13 | 8 closed | o_jwvmpe / 7dff73b7 |
| 7 | 环形分配器（`hierarchical/ring.cpp`，P3） | 12 | 5 | 6 closed | xqhjdmh5 / a2d07be1 |
| 8 | 控制 payload reconcile（`worker_manager.cpp` 的 payload 半部） | 10 | 3 | —（由 #5 的 High/Low 覆盖同一状态机） | — |
| 9 | comm_sim 跨进程 barrier/撤离（`platform_comm/comm_sim.cpp`） | 10 | 3 | 7 closed | wtz172wz / 683b4f2a |
| 10 | host_log MPSC 队列 + 写线程记账（`log/host_log.cpp`） | 17 | 5 | 8 closed | aau7nstp / d7150182 |

**Verus 总计：107 verified / 0 errors**（十件全部 `--no-cheating`）。
**Rocq 总计：96 定理 closed**，9 个证据包（每包 27 artifacts，均经独立重算 sha256 校验）。

覆盖的并发原语面：完成闸门/信用门/MPSC 邮箱/毒化与保留存储/控制命令状态机/批 rendezvous/环形 bump 与 FIFO 回收/控制 payload 归属/跨进程 barrier 与撤离/日志队列与唤醒记账。

---

## 2. 尚未替换的并发面（如实列明）

以下面经盘点确认存在并发判定，但**本轮未替换**，原因分三类：

### 2.1 规模（单文件级状态机，需独立多批次）
| 位置 | 内容 | 风险 | 说明 |
|---|---|---|---|
| `hierarchical/scheduler.cpp`（835 行，全文件） | `run` 唤醒/代次/drain 循环、`worker_done` 组聚合、`claim_for_dispatch` CAS、`try_consume` 阈值、组队头阻塞 | P0 | 与 orchestrator 共享 `TaskSlotState`，必须与 #2.2 同批建模 |
| `hierarchical/orchestrator.cpp`（1823 行，全文件） | `submit_impl` 发布 CAS、`on_consumed` 幂等消费 CAS、run 原子计数到零、`compact_if_quiescent` 双锁序、`begin_run` FIFO 容量 | P0 | 同上；两文件的共享状态耦合使其无法单独验证 |
| `hierarchical/types.cpp` | `try_mark_ready` / `claim_task_failure` 的 fanout CAS 循环 | P0 | 是上两者的共同底层 |
| `hierarchical/mpi_direct_transport.cpp` | `enqueue` 字节信用门（与 CreditCallGate 语义同构）、`receive`/`poll_outbound` 队列等待 | P0 | 信用门可直接复用 #2 的证明骨架，但槽位与 tag 路由需另建模型 |
| `hierarchical/remote_endpoint.cpp` `run_exchange` | 跨进程自旋 + 响应向量三级校验 + 超时 kill | P0 | 跨进程邮箱协议，需要与 group_mailbox (#6) 合并为一个 Low 层模型 |
| `worker_manager.cpp` `submit_progress`/`poll_progress`/`try_publish_activation` | 跨进程邮箱 entry 状态机 + CAS | P0 | 与 #5 的 mailbox 层同构但独立于控制命令 |

### 2.2 设备侧/硬件协议（形式化收益低）
| 位置 | 内容 | 理由 |
|---|---|---|
| `platform_comm/ccu/ccu_device_submission.h`、`ccu_completion.h` | volatile MMIO 读 + `dcci/dsb` 发布栅栏 + 完成事件 | 正确性由硬件内存模型与屏障指令保证，Verus 模型无法表达真实设备的可见性语义；分档为「信任硬件契约」 |
| `platform_comm/ccu/ccu_domain_owner.cpp`、`ccu_run_lifecycle.cpp` | 无锁 bool 状态机 | 无原子保护，依赖「每域单线程」调用约定；已作为**约定依赖风险**记入 issue.md §3b |
| `aicpu_loader/` | 设备侧 SO 字节下发 | 源码无并发原语（复核成立）；历史 P0 并发缺陷以 device_id 文件名隔离规避，正确性依赖目录创建原子性，**无运行时校验**——已如实记为假设依赖 |

### 2.3 已确认无并发（无需替换）
- `task_interface/` 全 26 文件（纯数据布局/wire 协议/ABI 头），两轮复核结论一致。
- `utils/` 其余 9 个纯函数/单线程文件；`log/unified_log_host.cpp` 及全部 log 头文件。

---

## 3. 分档信任面汇总（哪些**没有**被证明，但被显式信任）

| 信任面 | 所在 | 为何分档 |
|---|---|---|
| 物理原子指令与内存序 | 全部 FFI 边界 | Verus 证明的是决策，`__atomic_*`/`compare_exchange` 的硬件语义按编译器与架构契约信任 |
| mmap / shm / munmap 生命周期 | `ring.cpp`、`comm_sim.cpp` | 系统调用语义不在模型内；已验证的是**何时**调用（#7/#9） |
| 互斥量与条件变量实现 | 全部（cv 协议、嵌套锁序） | 锁的正确性按 pthread 实现信任；已验证的是**持锁期间的不变式** |
| 时钟与 deadline 数值比较 | control-command（f64）、ring/comm 超时 | `f64` 比较由指针序同构承载，nat 快照抽象；数值精度不在证明内 |
| mailbox CAS **物理层** | #3 完成后邮箱 | Verus `open_atomic_invariant` 的单原子操作限制：升级唯一路径是 token-machine 工程（把每个 CAS 拆为 token 转移引理集），工程量约等于重写物理层。**维持分档，理由已记入 issue.md** |
| 设备侧 volatile/屏障 | ccu | 见 §2.2 |
| 子进程 fork/exec/waitpid | `worker_manager.cpp` `check_child_death` | 进程语义不在模型内；已验证的是**死亡判定后的处置**（#8 payload retire） |
| 信号量计数累积 | host_log | token 无上界是真实语义；wf 只断言 `consumed <= published`，token 角色由 gap 保留/单记录消费两引理承担 |

---

## 4. 证明过程中修正的规格偏差与 bug（价值证明）

1. **High `admits` 谓词漏「未毒化」前提**（#5）——Low 对应证明卡死暴露；修正后由可执行布尔钉死。这是精化证明抓到**规格错误**的实例。
2. **环形分配器 `low_step_fn` 差一**（#7）——depart 应比较事后计数（C++ 的 `fetch_add+1`），修正后 oracle 才在最后一次 depart 给出 last 判定。
3. **`unmap_is_last` 单支陈述不可证**（#9）——early departure 留下 `gone+1 = nranks`，陈述修正为析取形式。属**证明边界发现**。
4. **host_log token 上界不自保持**（#10）——`tokens <= published - consumed + 1` 在 gap wait 下失效（信号量可累积），如实收紧不变量。
5. **MPSC 邮箱 tail 双重推进真 bug**（#3，早期批次）——8 生产者×200 消息恰一消费 smoke 抓出，修复后 1600 条 dup=0 missing=0。
6. 上游确认的可达缺陷：B1（detached DNS 线程泄漏）、B2（控制命令默认无限期 + 持锁自旋队头阻塞）、N1（毒化后无清除点、"reconciled cleanup" 通道不可达）、N2（leader 标志依赖约定）——均经主线程沿完整调用链复核后记入 issue.md §1，B2 的 payload/控制两半已由 #5/#8 承载。

---

## 5. 验证与终检

- **全量构建**：`pip install --no-build-isolation .` rc=0（注意：`VERUS_ROOT` 必须设置，`PATH` 需含 `/opt/homebrew/bin`）。
- **Verus 门禁**：10 组件 107 verified / 0 errors（`--no-cheating`）。
- **C++ UT**：`tests/ut/cpp` 树内覆盖已验证组件的目标全过——credit gate 11、mailbox a2a3/a5 各 10、scheduler retirement a2a3 30 / a5 23、mix admission 48、graph activation 8（合计 140）；另抽样 60 个 UT 二进制无失败。
- **全树扫描**（前批）：仅 `graph_submit_failure`(4)、`device_phase_capture_env_off`(1) 失败，**均在上游基线 worktree 复现**，属预存问题。
- **pytest**：`tests/ut/py` 37 个收集错误，全部为 `ModuleNotFoundError: No module named 'torch'`——**预存环境缺口，与改动无关**，如实记录。
- **磁盘**：构建期间系统盘曾满（100%），清理本机 `build/ut` 与 pip 缓存后恢复；此提示后续构建需留 ≥2G 余量。

---

## 6. 提交列表（32 个，本地未 push）

```
1b01181b3 Update: record the comm_sim refinement evidence in issue.md
27ed3350b Add: Verus-verified comm_sim barrier/evacuation decisions with Rocq refinement
378eb5bdc Update: record the host_log refinement evidence in issue.md
6073d35c4 Add: Verus-verified host_log queue decisions with Rocq refinement
11b51a557 Update: record the full UT-tree sweep result in issue.md
a2d35d1d7 Update: record the ring-allocator refinement evidence in issue.md
71f0b0a27 Add: Verus-verified ring-allocator decisions with Rocq refinement
3385d87b4 Add: Verus-verified control-payload reconcile decisions; record the remaining-surface survey
87c862c41 Add: Rocq refinement for the control-command decision core
... （前 23 个见 git log origin/common-verus-l4..HEAD）
```

`git log --oneline origin/common-verus-l4..HEAD` 可完整列出。

---

## 7. 结论

src/common 的**决策层**并发逻辑已系统替换为形式化验证实现：10 个验证核心、107 条 Verus 证明义务、96 条 Rocq 定理、9 个可复算完整性的证据包。替换的边界是明确的：**判定被证明，物理层被信任并逐项列明**（§3）。

剩余未替换面集中在 `hierarchical/scheduler.cpp` + `orchestrator.cpp` + `types.cpp` 这一组强耦合的 P0 共享状态机（需同批建模）、跨进程邮箱的 progress 路径，以及设备侧协议（形式化收益低）。这些不是「遗漏」，而是有明确理由与后续路径的待办——已记入 issue.md §3b。
