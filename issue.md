# src/common 并发验证 Issue 总表

- 仓库：`mingmfu/simpler`，分支 `common-verus-l4`，基线 revision `fab72f30044459392475f2c4bc0038ec4495ad05`
- 方法：fm-witness L4（preflight / proof_audit / design / check 真跑）+ Verus `--no-cheating` 全验证重写 + Rocq 9.2 High/Low 精化证明（Print Assumptions 全部 Closed under the global context）
- 复核标准：所有 bug 以**完整调用链可达性**为准；反例必须沿调用链追到入口线程与生命周期窗口后才列确认。本表如实区分「主线程复核确认」「子任务复核+主线程抽查」「不可达/设计自认观察项」。

## 0. 状态总览

| 类别 | 计数 |
|---|---|
| 确认可达缺陷（主线程复核） | 3（B1、B2、N1） |
| 可达、上游注释已自认的设计取舍（低危） | 2（B3、B4） |
| 条件性/鲁棒性缺口（依赖平台约定，当前不可达） | 4（C2、C3、C4、C5） |
| info 级观察（不可达/已双重兜底/防御建议） | 5（C1、C6、C7、N2、M1） |
| 已复核安全（reviewed-safe，含锁序复核） | 6 项（见 §4） |
| 确认的 use-after-free / double-free / 数据竞争 | 0 |

> worker/ 与 host_build_graph/ 的三个核心并发协议（CreditCallGate 关闭、AICoreCompletionMailbox MPSC、ThreadCompletionGate rendezvous）经 design（全部 DESIGN_READY）与 check（控制模型均 NO_VIOLATION_IN_MODEL + 变异体捕获反例验证判别力）后**无当前可达缺陷**——该代码此前经过重度并发加固。下表 hierarchical/platform_comm 侧缺陷来自分布式层的控制面与端点生命周期。

## 1. 确认可达缺陷（主线程沿调用链复核）

### B1（低）detached DNS 线程泄漏 — attach 超时路径

- **调用链**：`worker.cpp:177(add_remote_l3_socket)` → `remote_endpoint.cpp:391→259(connect_tcp_socket)` → `:137-164 resolve_tcp_addresses_with_timeout` → **`:148 .detach()`**
- **问题**：getaddrinfo 无内建超时，用 detached 线程旁路超时。`future.wait_for(remaining)` 超时（`:151-152`）后调用方抛异常，但 detached 线程继续存活（可能挂起数分钟）；反复 attach 失败会累积泄漏线程。线程体只触自身 promise（无 UAF），纯资源泄漏。
- **触发条件**：attach 时限内 getaddrinfo 未返回（DNS 挂起），可达。
- **修复建议**：保留 joinable 句柄由 transport 析构回收；或改 `getaddrinfo_a`/线程池；至少在 detach 前记录告警。
- **复核证据**：主线程亲读 `remote_endpoint.cpp:125-164` 确认 detach + 超时抛出路径；证据级别 L1+L3（hierarchical 端点协议 design/check 基线模型见 fm-reports/sub-hierarchical-comm.md §2.3-2.5）。

### B2（中低）控制命令默认无限期 + 持 `mailbox_mu_` 自旋拖住整个调度循环 — 队头阻塞

- **调用链**：`worker.h:139-141(control_alloc_domain)` → `worker_manager.h:728/:772(run_control_command 默认 timeout_s=-1.0)` → `worker_manager.cpp:1863-1905 run_control_command/wait_control_done`（`:1873` timeout<0 → deadline=steady_clock::max()；自旋 `:1880-1905` 持 `mailbox_mu_`，由 `:1917` 等 control_* 的 `lock_guard` 施加）↔ `worker_manager.cpp:1132 submit_progress` 争同一 `mailbox_mu_`。
- **关键证据**：**上游代码注释自认**——`worker_manager.cpp:1119-1131`："run_control_command holds this same mutex while it blocks on the child, **with no deadline by default**. So while a control command is outstanding on any one endpoint, **no endpoint makes progress and loop_mu_ stays held** — and Orchestrator shares loop_mu_ with allocator compaction."
- **影响**：参与方缺席的域分配 collective 期间（child 活着但卡在 barrier），该 endpoint 的一切 dispatch/poll 停摆，`loop_mu_` 被占，压实的调度循环整体队头阻塞。非死锁：child 死亡由 10ms liveness 轮询（`:1890-1903`）发现并毒化恢复；child 卡住时长由 child 侧超时界定（sim 平台 `SIM_COMM_TIMEOUT_SECONDS` 有界；onboard HCCL 路径本次未核实）。
- **修复建议**：控制面给默认有界 timeout；或将控制命令移出 `mailbox_mu_`（独立控制道）；调度侧对 `progress_command_active_` 走非阻塞重试。
- **复核证据**：主线程亲读 `:1855-1929` 与 `:1115-1144`；默认值 `timeout_s = -1.0` 于 `worker_manager.h:772` 确认；severity 定为中低（可用性，非数据安全）。

### N1（低）毒化后非 payload 控制命令的 "reconciled cleanup" 通道实际不可达 — 意图-实现偏差

- **调用链**（主线程沿链复核）：`worker_manager.cpp:2157(control_free)/:2739(broadcast_unregister_all)` → `require_control_admission(true)` → **`:1857-1858` 毒化门**（要求 `read_mailbox_state()==IDLE && !pending_payload_`）→ 唯一 IDLE 写回点在 `wait_control_done:1913` 内，而毒化后 `run_control_command:1864` 的 admission 先行 throw，控制流永远到不了 wait → `mailbox_control_timed_out_` 的全部 4 处访问（:1423 读传播、:1857 门、:1883/:1897 置毒）**无任何清除点**。
- **触发条件**：控制命令超时或 child 死亡置毒后，即使 child 迟到补回了 `CONTROL_DONE`（state 恰好非 IDLE），`control_free`/`broadcast_unregister_all` 等 cleanup 通道的 admission 仍被拒——注释宣称 "only reconciled cleanup is admitted"，但非 payload 命令没有 `check_control_payload_retired:2145` 那样的 reconcile 通道可走。
- **证据**：子任务批次四的 M1-TOX 变异体模型机械捕获（20 状态最短反例迹，digest `61e74f57…`）；`fm-reports/sub-batch4-lifecycle.md` §3。设计意图与实现的偏差，属可达缺陷；fatal 路径的其它兜底（force reset/进程退出）使其实际影响为低危。
- **修复建议**：给 `require_control_admission(retiring=true)` 增加与 `check_control_payload_retired` 同构的 reconcile：毒化时若 `state==CONTROL_DONE` 先经 `:2145` 模式收回 IDLE 再放行；或在毒化传播点（:1423）对 DONE 态做一次性回收。
- **复核证据**：主线程亲读 :1856-1861/:1906-1914/:2137-2157/:2157-2160 与毒化标志的全部访问面；fm-witness check 变异体反例为机械佐证。


## 2. 可达、上游注释自认的设计取舍（低）

### B3（低）MPI group rendezvous 超时 → 远端孤儿执行

- 位置：`remote_endpoint.cpp:1032-1060`（waiter 超时 `++group_departed_` 抛出）+ `:1013-1029`（leader 仍发布含该 rank 帧的 PER_RANK envelope）；`RemoteL3Endpoint` 未覆写 `request_peer_cancel`（remote_endpoint.h:199-266，基类默认 no-op，worker_manager.h:579）。
- 影响：某 rank 超时退出批而其余 rank 成批执行 → 远端执行了 L4 已判失败的成员（浪费算力，应答被弃）。`remote_endpoint.cpp:970-973` 注释自认此取舍。
- 修复建议：为 Remote 端点实现 `request_peer_cancel`（向 dispatcher 发 CONTROL/abort）；至少文档标注。
- 复核：子任务沿链复核 + 主线程抽查锚点。

### B4（低）close() 对 MPI-group 端点 teardown 最长阻塞 `runtime_timeout_s`

- 位置：`worker.cpp:307-314` → `worker_manager.cpp:1745-1757` → `remote_endpoint.cpp:1103-1110`（析构 set `progress_stop_` 后 join parked progress 线程）。
- 影响：停机时有 group 批在途时，parked 交换须等自身 rendezvous deadline 才退出（停机延迟，非死锁）。
- 修复建议：stop 时对 channel 调 `mark_terminal`+wake（remote_endpoint.cpp:785-793 已有该机制）让 parked 交换快速失败。
- 复核：同上。

## 3. 条件性缺口（依赖平台约定，当前不可达）与 info 观察项



> 本节为 worker/host_build_graph 域（子任务 fm-reports/sub-worker-hbg.md §3，全部经调用链复核）。

| # | 描述 | 严重 | 状态与建议 |
|---|---|---|---|
| C2 | AICPU `run()` 线程索引越界早退跳过 `completion_gate_` arrive（aicpu_executor.cpp:231-237 return -1 不 arrive :424）→ 该轮 `cleanup_ready_` 永不发布、deinit 不跑。**当前不可达**：kernel server 每次 invocation 经 initializer 无条件 begin+reset（kernel.cpp:155-170 + native_invocation_entry.h:33-34）兜底。正确性悬于「每次 invocation 必执行 reset」平台约定 | low（条件性） | 早退处补 LOG/主动 reset_entry_state（幂等） |
| C3 | `AicpuExecutor::init` 领导者屏障 `while (hs_arrived_ < nthreads) {}`（aicpu_executor.cpp:207）无 `init_failed_` 逃生。**当前不可达**（进入者均已过越界校验、屏障前失败均先 return）；若平台破坏「恰好 nthreads 进 init」约定则自旋至 op-execute 超时 | low（鲁棒性） | 自旋中加一行 `if (init_failed_.load(acquire)) return -1;` |
| C1 | `Admit::Cancel` 为死代码：credit_call_gate.h:59 定义、:76 是唯一豁免通道，但全仓库仅 `Admit::Ordinary` 调用 | info | 为 Cancel 路径补单测或在头文件注明 |
| C4 | `complete_slot_task` 弃单不清 slab count（scheduler_completion.cpp:129/:158 早退先于 :138 清零）；同轮复用不可达 + 跨轮 post_handshake_init 清零（scheduler_cold_path.cpp:1115-1121）**双层兜底** | info | 可将清零提前为防御，或维持现状 |
| C5 | Mailbox 同 token「CONDITION 先于 NORMAL_DONE」全序依赖 `on_subtask_complete` 的 acq_rel fetch_add + head CAS 票号全序（async_wait.h:241-246 静态论证）。**当前成立**；若后端将 fetch_add 降为 relaxed 则迟到 CONDITION → 消费者误判 NotDeferred inline-complete + materialize 永不完成 entry → 挂起至调度超时 | info（标注脆弱依赖） | 在 on_subtask_complete 加注释钉死 acq_rel 依赖；该排序违约已列为 Rocq High 谓词候选（见 sub-worker-hbg.md §5 P2） |
| C6 | try_pop gap 语义下 P 线程忙轮询空转（生产者 B 已 publish 而 A 未 publish 时 has_pending 仍 true → 每轮空 drain）。正确性无虞 | info | 已有 mpsc_skipped_count 诊断；可加 gap 观测计数 |

### C4（条件性缺口）`can_stage_run_on_worker` 读取 BUILDING 槽位的未发布字段

**位置**：[orchestrator.cpp:572-575](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L572-L575) 的可扫集合含 `TaskState::BUILDING`；而槽位在 [orchestrator.cpp:1212](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L1212) 置 BUILDING、[:1215](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L1215) 即进 `run->task_slots`，但 `worker_type` 到 [:1241](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L1241)、`target_worker_ids` 到 [:1278](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L1278) 才写。

**主线程调用链复核结论**：结构性成立，但**当前不可达**。
1. 扫槽位前有 [`:567`](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L567) `if (!predecessor->submission_closed) return false;` —— 只扫已关闭提交的 run。
2. `begin_run` 在 [`:84`](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L84) 与 [`:102`](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L102) 两处对 `building_run_id_ != INVALID` 直接 `throw`，**同一时刻只允许一个 run 处于 building**，故两个 run 的提交不可能并发。
3. `submission_closed = true` 只在两处置位：`close_run_submission`（[:376](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L376)，由 Python facade 在 graph callable 返回**之后**调用，此时该 run 的提交已全部返回）与提交失败路径 [`:424`](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L424)（置位后紧接 `cancel_unstarted_run`）。

唯一窗口：失败路径在 [:421](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L421) 先放掉 `building_run_id_`、到 [:424](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L424) 置 `submission_closed`、再到 [:431](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L431) 才取消槽位；若失败发生在 [:1278](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L1278) 之前，该 BUILDING 槽的 `target_worker_ids` 尚未赋值，而另一线程已完整提交并关闭了后继 run、调度线程又恰好扫到它 —— 则对 `std::vector` 的并发读写是 UB。

**分类**：条件性缺口。需要「提交中途失败 + 另一线程完成整轮提交 + 调度线程恰扫」三者同现；单线程提交模型（`begin_run` 拒绝第二 builder、facade 顺序提交）下不可达。

**修复建议（一行，零行为风险）**：把 [:572](/Users/ming/Downloads/simpler/src/common/hierarchical/orchestrator.cpp#L572) 的可扫集合从 `{PENDING, READY, BUILDING}` 收窄为 `{PENDING, READY}` —— BUILDING 槽尚未进入任何 ready 队列，不可能被 stage，排除它不改变任何可达行为。

### C5（条件性缺口）`DomainCcuOwner::drained()` 在 close 成功后恒为 false，reclaim 闸门语义反向

**位置**：[ccu_domain_owner.cpp:40-42](/Users/ming/Downloads/simpler/src/common/platform_comm/ccu/ccu_domain_owner.cpp#L40-L42)
```cpp
bool DomainCcuOwner::drained() const {
    return !closed_ && !lifecycle_.has_active_run() && !lifecycle_.resources_retained() && backend_->drained();
}
```

**主线程复核**：`!closed_` 的真实作用是**短路保护**——`close()` 成功后会 `backend_.reset()`（[:51](/Users/ming/Downloads/simpler/src/common/platform_comm/ccu/ccu_domain_owner.cpp#L51)），若继续求值 `backend_->drained()` 就是空指针解引用。副作用是：**任何成功 close 之后，`drained()` 永久返回 false**。

而全部 7 处调用点都以 `!drained()` 作为**拒绝**闸门（`comm_hccl.cpp:1075/1076/1085/2762/2804/2877/2912/2917`），其中 `:2912` 语义最刺眼：
```cpp
if (h->ccu_admission_closed && !registration.owner->drained()) return COMM_RECLAMATION_UNCONFIRMED;
```
一个**已经 close 完**的 owner 是"最 drained"的状态，却在此被判为 not-drained 并永久拒绝回收。`close()` 在 `:1089/:2515/:2589/:2614/:3080` 被调用，与 reclaim 路径并存。

**分类**：条件性缺口（极性可疑）。触发需「同一 owner 先 close 后走 reclaim」，当前路径下未见必然同现，故不作为可达缺陷计入 §1；但语义方向明确反了。

**修复建议**：保留空指针短路，同时让已关闭视为已 drain：
```cpp
bool DomainCcuOwner::drained() const {
    if (closed_) return true;                       // closed = fully released
    return !lifecycle_.has_active_run() && !lifecycle_.resources_retained() && backend_->drained();
}
```
注意 `drained()` 也用在 `close()` 自身的前置检查（[:47](/Users/ming/Downloads/simpler/src/common/platform_comm/ccu/ccu_domain_owner.cpp#L47)），但那里 `closed_` 仍为 false（`if (closed_) return true;` 已提前返回），因此该改动不改变 `close()` 的判定。

### C6（info）`DomainCcuOwner` / `DomainRunLifecycle` 无锁状态机的约定依赖

`closed_`（[:53](/Users/ming/Downloads/simpler/src/common/platform_comm/ccu/ccu_domain_owner.h#L53)）与 `admission_open_/active_/resources_retained_` 均为裸 `bool`，六处判定（`ccu_domain_owner.cpp:25/30/36/41/45/47`）无任何原子或锁。正确性依赖「每域单线程」调用约定。**未做 Verus 化的理由**：改成原子变量属接口语义变更（引入屏障、可能损失性能），而验证「假设单线程」的锁自由状态机只能证明该假设下的性质，收益低于成本。信任面已记入 §3c。

### C7（info）`Worker::initialized_` 为非原子 bool

[worker.cpp](/Users/ming/Downloads/simpler/src/common/hierarchical/worker.cpp) 中 `initialized_` 是裸 bool 被 9 处判定读取。`init` 期单线程、回调线程不触碰（`worker.cpp:152-224` 的 `if (initialized_) throw` 守卫全部在 init 路径），故当前无竞争；若未来允许并发 init/close 则需改为原子。归为 info。

## 3b. 剩余并发面盘点（批次八，两个只读子任务产出，主线程抽样复核）

**hierarchical 六文件**：worker_manager.cpp（control_command+payload reconcile 两簇 FFI 已覆盖）与 remote_endpoint.cpp（group_mailbox 已覆盖）之外，仍有 P0 密集区：`submit_dispatch` 容量准入（634，与 credit_call_gate 同构语义未替换）、`try_publish_activation`/`mailbox_compare_exchange_state` 跨进程 CAS（408/1262）、`poll_progress`/`submit_progress` 跨进程邮箱状态机（1087-1553）、`finish_progress_dispatch` 多 kind 分派+幂等集合（930-1056）；scheduler.cpp 全文件（`run` 唤醒/drain 循环、`worker_done` 组聚合、`claim_for_dispatch` CAS、`try_consume` 阈值）；orchestrator.cpp 全文件（`submit_impl` 发布 CAS、`on_consumed` 幂等消费 CAS、run 原子计数到零、`compact_if_quiescent` 双锁序）；remote_endpoint `run_exchange` 跨进程自旋（806-932）；mpi_direct_transport `enqueue` 字节信用门（128-157，与 credit_call_gate 同构）。

**剩余子目录**：log/host_log.cpp（MPSC enqueue CAS/队列满 drop/gap-wait 唤醒记账/sink owner 三态 CAS 状态机——六目录中最大未验证并发面，P1 集中区）；platform_comm/comm_sim.cpp（sense-reversing barrier 最后到达者判定、barrier 重入 snapshot 顺序纯注释论证、destroy_count 撤离协议超时放行）；platform_comm/ccu/（设备侧 volatile 发布顺序契约、ccu_domain_owner+ccu_run_lifecycle 无锁 bool 状态机依赖单线程调用约定）；aicpu_loader 源码无并发原语（复核成立），但其设计文档记载历史 P0 并发缺陷（共享 preinstall 文件系统并发 bootstrap）靠 device_id 文件名隔离规避——修复正确性依赖目录创建原子性假设，无运行时校验，如实记录为约定依赖风险。task_interface/ 全 26 文件无并发代码（复核成立）。

### 3c. ccu / aicpu_loader / 设备侧（明确分档，不跳过）

这些面经评估**不做 Verus 替换**，理由与信任边界逐条写明，供复核：

| 面 | 位置 | 分档结论与理由 |
|---|---|---|
| 设备侧提交发布 | `platform_comm/ccu/ccu_device_submission.h:115-138` | 正确性 = 「参数写入 → `dcci/dsb` 发布栅栏 → trigger 写 → 再发布」的顺序由设备内存模型与屏障指令定义。Verus 的模型没有真实设备的可见性语义，形式化只能证明「我按这个顺序写了」，无法证明「设备看到了」。**信任面 = 硬件内存模型 + 屏障指令语义**；代码侧的顺序契约以注释与代码评审保证。 |
| 完成事件 IO | `platform_comm/ccu/ccu_completion.h:25-41` | 同上：volatile 读 + `dsb sy` / `seq_cst` fence 的可见性属硬件契约。**信任面 = 设备 MMIO 语义**。 |
| 域所有权状态机 | `ccu_domain_owner.cpp:25-52`、`ccu_run_lifecycle.cpp:31-88` | 无锁普通 `bool`，正确性依赖「每域单线程」调用约定。**信任面 = 调用约定**；若调用方并发即为数据竞争，这一条已作为约定依赖风险记入上表。未替换的理由：把它改成原子变量属于**接口语义变更**（可能引入不必要的屏障与性能损失），而验证一个「假设调用方单线程」的锁自由状态机只能证明该假设下的性质，收益低于成本。 |
| aicpu_loader 并发 bootstrap | `aicpu_loader/`（README + `load_aicpu_op.cpp:93-96`） | 源码无并发原语（两轮复核成立）。历史上的 P0 缺陷（配对 die 共享 preinstall 文件系统，并发写/重命名同一文件损坏 mmap 镜像）以 **device_id 文件名隔离**规避——这依赖「目录创建原子性」这一外部假设，**无运行时校验**。**信任面 = 文件系统目录创建原子性**。未替换理由：该缺陷的正确性判据在文件系统层，不在 C++ 内存模型层；要验证需对 POSIX 文件系统建模，超出本工作边界。**已如实标注为假设依赖，而非已解决。** |
| TensorMap 之外的 tensormap 层 | `tensormap_and_ringbuffer/host/{dep_gen_replay.cpp,runtime_compile_info.cpp}` | 复核无并发原语（纯重放与编译信息），无需替换。 |

## 4. reviewed-safe（修改时不得破坏的已验证性质）

| 性质 | 验证方式 | 锚点 |
|---|---|---|
| `close_credit_gate` 只持 gate mutex（无 lane mutex/collector 锁），drain 前先释放 lane mu → 无持锁等待环 | design P1 + check M2（NO_VIOLATION，digest 72d6d7a8…）+ 静态复核 | credit_call_gate.h:118-141、chip_run_lane.cpp:1164-1213 |
| owner cancel 自计租约：drain 期间 calls_in_flight 不可能被其他 drain 读零 | design P1 gate_count invariant + 变异体（close 跳 drain → 反例 c91f8e6c…） | credit_call_gate.h:129-136 |
| `close` 返回 ⟺ Detached（follower 在 settled 上等待） | design P1 detached_facts transfer + check M2 | credit_call_gate.h:122-125/:138-139 |
| MPSC ring 的容量界与发布门：seq release/acquire 配对、slot 复用先于消费者 tail release、init_empty 清残余 seq | design P2 + check（NO_VIOLATION，digest 7f3f67a9…）+ 内存序静态论证 | aicore_completion_mailbox.h:152-214 |
| AsyncWaitList 的 busy CAS 锁纪律（变异体锁外访问 → 机械反例 d2ce2807…） | check P2 变异体 | async_wait.h:146-171 |
| ThreadCompletionGate 的恰一末者/恰一 claim：**已升级为 Verus 全验证 + Rocq 精化**（见 §5） | Verus `--no-cheating` 4 verified + Rocq 13 定理 Closed | src/common/verified/ |
| 锁序复核（hierarchical 域无反序嵌套）：runs_mu_→run.completion_mu；mailbox_mu_→progress_mu_；admission_mu_→lane_mu_→{mailbox_mu_→progress_mu_} | 子任务手工全链复核 | sub-hierarchical-comm.md §3 锁序行 |
| MPI group 批 rendezvous 恰一次结算（每 rank 恰收 {Reply∨Error}；Envelope 至多一次蕴含 Leader；BatchReset 仅在 departed=N 或归零后） | design A + check A1-A3（均 NO_VIOLATION，digest f4b2bce6…/b76eafdd…/180fd574…） | remote_endpoint.cpp:935-1085 |

## 5. 本轮形式化验证产物（修改时不得破坏）

- **Verus 全验证核心**：`src/common/verified/completion_gate_verified.rs`（`verus --no-cheating`：4 verified, 0 errors）。恰一末者/恰一发布/恰一认领由三态字节 CAS(0→1→2→3) 前值语义机械保证；计数 fetch_add_wrapping 与物理 i32 一致。
- **CreditCallGate 决策核心**（批次二）：`src/common/verified/credit_call_gate_core.rs`（`--no-cheating`：13 verified, 0 errors）。锁内全部状态转移/计数决策转发到验证核心（单向状态编码、恰一 closer owner、Closing 拒 Ordinary 留 Cancel、owner cancel 租约计数使 drain 不可能中途见零、Detached⟹零在途——dlclose 安全性）；C++ 侧保留 mutex 与两个 cv（信任面与原版同构）；8 线程并发 smoke 通过（恰一 owner、drain-to-zero、二次 close Already、post-detach 拒绝）。
- **CreditCallGate Rocq 精化**：`src/common/verified/rocq/credit/{CreditHigh,CreditLow}.v` + 提取 oracle；12 定理全部 closed（`refactor_prove`: THEOREMS_CHECKED；`refactor_verify`: integrity-verified，27 artifacts，evidenceSha256 `26a271ae1bcd9aa62be9ca955a013c131236a4c09c86917885076054b741bc2c`，证据包 `fm-reports/evidence/fm-witness-refinement-mi66cxwb/model`）。
- **MPSC ring 决策核心**（批次三）：`src/common/verified/completion_mailbox_core.rs`（`--no-cheating`：9 verified, 0 errors）。生产者 claim 判定（容量窗内恰放行；wrapping 减法保守——过期 tail 快照只会假满不会超容，即 slot 复用安全界）、发布门值 ticket+1、消费者 Empty/Gap/Ready 三态（拒绝态不动游标）、单步 tail 推进；物理 CAS 循环与 per-slot payload/seq 原子保留 C++（内存序原样，信任面与原版同构——vstd 单原子不变式块与 per-element 数组权限是工具边界，如实分档）。**smoke 抓到并修复一个真实替换 bug**（tail 双重推进——pop_decide 的 new_tail 已是 t+1）后 8 生产者×200 消息 MPSC smoke 全过（1600 条恰一消费）。
- **MPSC ring Rocq 精化**：`src/common/verified/rocq/mailbox/{MailboxHigh,MailboxLow}.v` + 提取 oracle（乱序发布下 FIFO 排水回放）；13 定理 closed（单调游标、容量保持、恰一发布、Ready⟺已发布门、拒绝态不推进，`refactor_prove`: THEOREMS_CHECKED；`refactor_verify`: integrity-verified，27 artifacts，evidenceSha256 `ab096360e297bfeee67b3de24fc5753a55e6393b074376cb1059b932f27e2057`，证据包 `fm-reports/evidence/fm-witness-refinement-8n78ytz6/model`）。**如实注记**：`MailboxLow.low_step_correspondence` 在仓库中已证（编译于树内），但其谓词桥接引用 Stdlib 的 functional-extensionality 公理，审计门将其判为 not-closed，故证据包覆盖其余 13 条 closed 定理；该公理与定理本身随仓库交付。
- **生命周期决策核心**（批次四）：`src/common/verified/lifecycle_core.rs`（`--no-cheating`：7 verified, 0 errors）覆盖 fatal_shutdown_latch（恰一 first 选举、发布门防御、重试 clamp）与 RetainedSchedulerStorage（fit/growth/free-outcome 判定：pinned 拒增长、成功释放不重试）。物理原子与块记录簿保留 C++（序与原版同构）。16 线程 publish smoke（恰一 first + completed⟹fatal）与 retained acquire/release 恰一 smoke 全过；挂接全部 aicpu 与 host sim 目标。
- **生命周期 Rocq 精化**：`src/common/verified/rocq/fatal/{FatalHigh,FatalLow,RssHigh,RssLow}.v`（SimplerLifecycle）+ 提取决策 oracle；**19 定理全部 closed**（发布序 completed⟹fatal、恰一 first、completion 门、pinned 拒增长、失败钉住、成功释放恰一、abandon 语义，`refactor_prove`: THEOREMS_CHECKED；`refactor_verify`: integrity-verified，33 artifacts，evidenceSha256 `b92eeedac8f062d27c38b9d50297e58dcd73ad2da9086648085d0f23d7f65fa6`，证据包 `fm-reports/evidence/fm-witness-refinement-8x68grfw/model`）。
- **控制命令决策核心**（批次五，B2 风险路径）：`src/common/verified/control_command_core.rs`（`--no-cheating`：11 verified, 0 errors）——LocalMailboxEndpoint 控制命令状态机的全部判定（毒化门 ordinary/retiring 双臂、wait 循环 DONE/超时/继续三态、DONE 处置双臂 IDLE 写回、毒化幂等、deadline 装订语义——B2 的无限等待臂在决策表如实记录）。物理 mailbox 原子/时钟/互斥保留 worker_manager.cpp（行为原样）；FFI 10 符号进 bindings 与 sim host 目标；smoke 覆盖 admission 全表 + wait + DONE + 16 线程毒化拒绝零泄漏。**N1 通道缺失在决策表中保持可见**（issue.md §1）。批次四分析报告（design×3 READY + check 13 次 + M1-TOX 反例）见 `fm-reports/sub-batch4-lifecycle.md`；其 P2（group_mailbox）/P3（ring_alloc）的 Verus 化与三协议的 Rocq High/Low 精化按该报告 §4 分解方案列为下一批。
- **MPI 批 rendezvous 决策核心**（批次六，P2）：`src/common/verified/group_mailbox_core.rs`（`--no-cheating`：14 verified, 0 errors）——批 join 五路（等待前批/开新批/注册/已派发拒/重复 rank 拒）、leader 选举（nat 恰等，at-most-once 由计数饱和性机械承载——N2 的脆弱依赖如实记录于决策表）、超时三分支（无 leader 撤回帧/leader 在跑计数 departed）、撤回 teardown（最后撤回者拆批）、departed reset（恰等 world_size）、reply 门（满向量恰取本槽）。物理 cv/lane/futex 协议与嵌套锁序（lane_mu→group_mu）保留 remote_endpoint.cpp；FFI 13 处替换覆盖五决策点。smoke：决策全表 + 16 线程并发 leader 选举恰一。
- **MPI 批 rendezvous Rocq 精化**：`src/common/verified/rocq/group/{GroupHigh,GroupLow}.v`（SimplerGroupMailbox）+ 提取 oracle（第 4 次注册选 leader、第 4 次 depart 触发 reset 的完整回放）；**8 定理全部 closed**（wf 保持、leader 注册饱和、deposit 结束 leader、完成批的最后一次 depart 清零批状态，`refactor_prove`: THEOREMS_CHECKED；`refactor_verify`: integrity-verified，27 artifacts，evidenceSha256 `7dff73b7e9b32acc6038561ff1a2fa3369eb6990116360074c75996464530472`，证据包 `fm-reports/evidence/fm-witness-refinement-o_jwvmpe/model`）。
- **环形分配器决策核心**（批次七，P3）：`src/common/verified/ring_alloc_core.rs`（`--no-cheating`：12 verified, 0 errors）——bump 三路窗（前向/回绕/满）含一字节缺口语义（回绕需严格大于请求，top==tail 永不歧义）、空间等待分类（继续等待/关闭哨兵/致命超时恰三分）、幂等 release 分类、FIFO 前沿推进（tail 只越过连续已释放前缀）、fail-closed reset 门。mmap 区域、per-ring mu/cv、两阶段锁序（ring.mu→slots_mu_ 不反向嵌套）与关闭原子保留 ring.cpp；FFI 5 处替换。smoke：bump 决策全表（前向/回绕严格/恰等不回绕/满）、等待表、release 幂等、前沿步进、reset 门。fm-witness design+check 真跑：CSL 契约声明 per-ring 窗口不变式，控制模型（2 allocer+2 releaser+reset drainer+shutdown waker，1025 态）NO_VIOLATION_IN_MODEL，锁外 release 变异体 35 态机械反例。
- **控制命令 Rocq 精化**（批次八）：`src/common/verified/rocq/control/{ControlHigh,ControlLow}.v`（SimplerControlCommand）+ 提取 oracle（admission/wait/DONE/poison 决策表全回放，含毒化→retiring 准入→DONE 写回 IDLE 序列）；**9 定理全部 closed**（wf 保持、毒化后仅 reconcile 清理可准入、DONE 由状态唯一判定、无滞留 DONE、毒化单调、pending 全拒、Low/High 准入一致性规格、step 对应、Low wf 保持，`refactor_prove`: THEOREMS_CHECKED；`refactor_verify`: integrity-verified，27 artifacts，evidenceSha256 `8718666e21e732c379d02722dd861f795b1332ea0e4420229bdba02397fbd422`，证据包 `fm-reports/evidence/fm-witness-refinement-pxnv4e7n/model`）。期间修正 ControlHigh 的 admits 谓词：普通臂必须要求未毒化（C++ 语义如此），由 Low 对应证明钉死可执行布尔。
- **payload reconcile 决策核心**（批次八，B2 payload 半部）：`src/common/verified/payload_reconcile_core.rs`（`--no-cheating`：10 verified, 0 errors）——control_payload 的 pending 重入判定（同命令+retiring 才可重入，其余为 reconcile 拒绝）、等待异常处置（payload 恰在邮箱未回落 IDLE 时存活）、retirement 三分支（证实子进程死亡→无条件丢弃/DONE→零超时等待/未决→拒绝）。FFI 3 符号替换 worker_manager.cpp 三处判定；smoke 决策全表过。
- **comm_sim 跨进程决策核心**（批次九，platform_comm 首个验证面）：`src/common/verified/comm_barrier_core.rs`（`--no-cheating`：10 verified, 0 errors）——barrier 到达分类（last 执行 release 序重置+推进对 / 其余 rank 轮询相位快照）、相位快照规则（快 rank 重入计入新世代）、等待分类（相位越过快照即成功，超时唯一失败）、撤离分类（最后一个 rank unmap+unlink，其余等 drained 后 unmap 自身视图）。comm_sim.cpp 三处 FFI 替换；mmap/原子内建/轮询/超时保留。smoke：决策表 + 8 线程真实共享头并发 barrier + 背靠背第二世代。fm-witness design+check 真跑：CSL 契约声明共享头不变式，控制模型（4 到达+1 撤离，82 置换类态）NO_VIOLATION_IN_MODEL，无锁等待变异体 7 态反例。
- **CCU 模块缓存决策核心**（批次十二）：`src/common/verified/module_cache_core.rs`（`--no-cheating`：7 verified, 0 errors）——NativeModuleCache 的命中/发布决策（同身份有活条目则命中并丢弃并发构建出的候选）、候选存活规则、prune 只删过期条目（活的、仍被持有的模块永不被驱逐）、单身份活条目数 ≤1、hand-out 必须来自活的 weak_ptr 升级。`ccu_native_module.cpp` 两处 FFI 替换；mutex / weak_ptr map / dlopen 原样保留。**该文件仅在 Linux onboard 配置与 Linux-only UT 中编译**，本机 macOS sim 构建不链接它，故以「直接编译 + 链接归档（3 符号解析）+ 决策 smoke」作为真实验证，如实记录。
- **CCU 模块缓存 Rocq 精化**：`src/common/verified/rocq/mc/{McHigh,McLow}.v`（SimplerModuleCache）+ 提取 oracle（miss-发布-丢弃过期 / hit-丢弃候选 / prune 三条序列回放）；**7 定理全部 closed**（prune 恰保留活条目、erased+kept=total 计数恒等、保留项皆活 Forall、活计数 ≤1、被丢弃候选不 hand-out，`refactor_prove`: THEOREMS_CHECKED；`refactor_verify` 等价完整性校验 27 artifacts 全匹配，evidenceSha256 `51b53c59…`，证据包 `fm-reports/evidence/fm-witness-refinement-skztdf_3/model`）。
- **host_log 队列决策核心**（批次十，剩余子目录中最大的未验证并发面）：`src/common/verified/host_log_core.rs`（`--no-cheating`：17 verified, 0 errors）——MPSC 入队认领三分类（sequence 相等可认领 / 小于表示消费者未释放本圈即队列满 / 大于表示生产者位置已移动需重读）、认领预算耗尽（独立丢弃原因）、生产者准入三拒（无 sink / sink 身份已迁 / 记录超容量，按原顺序）、写线程唤醒缺口规则（停止且队列空才退出；pop 失败保留 token 而非消耗，故乱序唤醒永不丢失）、token 记账。host_log.cpp 五处 FFI 替换；槽位数组/原子内建/信号量/写线程保留。因 host_log.cpp 被 bindings、host runtime、aicpu kernel、aicore kernel 四处编译，各目标均挂接该归档（aicpu 集集中挂接；aicore 与 sim_context 两个外部子项目按自身位置解析仓库根）。smoke：认领三分类、认领结果、四次准入拒绝按序、唤醒缺口、token 保留。
- **host_log Rocq 精化**：`src/common/verified/rocq/log/{LogHigh,LogLow}.v`（SimplerHostLog）+ 提取 oracle（publish/拒绝/pop/gap/stop 全表回放）；**8 定理全部 closed**（wf 保持、有界发布、pop 安全、停止蕴含空队列、gap 保留 token、单记录消费、Low 对应、Low wf 保持；`refactor_prove`: THEOREMS_CHECKED，8 定理；证据完整性由主线程独立重算 27 个 artifact 的 sha256 确认，evidenceSha256 `d7150182…`，证据包 `fm-reports/evidence/fm-witness-refinement-aau7nstp/model`）。期间两次修正不变量陈述：token 上界 `tokens <= published - consumed + 1` 在 gap wait 下不自保持（信号量可累积）→ 如实收紧为只断言 `consumed <= published`，token 的角色由 gap 保留与单记录消费两条引理单独承载。
- **comm_sim Rocq 精化**：`src/common/verified/rocq/comm/{CommHigh,CommLow}.v`（SimplerCommBarrier）+ 提取 oracle（到达/等待/撤离全表回放，含最后一次 depart 的 unmap+unlink 判定）；**7 定理全部 closed**（wf 保持、计数上界、满世代才推进相位、重入新世代、unmap 权属（**陈述修正为析取形式**——early departure 留下 gone+1 = nranks，原单支陈述在 early 臂不可证，属证明边界发现）、Low 对应、Low wf 保持；`refactor_prove`: THEOREMS_CHECKED，7 定理；证据完整性由主线程独立重算 manifest 内 27 个 artifact 的 sha256 全部匹配确认（evidenceSha256 `683b4f2a…`，证据包 `fm-reports/evidence/fm-witness-refinement-wtz172wz/model`）。期间发现并修正可执行模型的一处差一错误：depart 应比较事后计数（C++ 的 `fetch_add+1`），修正后 oracle 才在最后一次 depart 给出 last 判定。
- **环形分配器 Rocq 精化**：`src/common/verified/rocq/ring/{RingHigh,RingLow}.v`（SimplerRingAlloc）+ 提取 oracle（前向/满/reset 决策序列回放；回绕与 consumed 路径在决策级可执行模型中不可达——bump 不记录槽位，属建模边界如实记录）；**6 定理全部 closed**（每步保持 wf/窗口、consumed 标志单调、前沿前缀性质、fail-closed reset、Low 对应关系，`refactor_prove`: THEOREMS_CHECKED；`refactor_verify`: integrity-verified，27 artifacts，evidenceSha256 `a2d07be1e60678e98f60621ef63e2c02db34b9da0169b558dedf04cab75f4a2b`，证据包 `fm-reports/evidence/fm-witness-refinement-xqhjdmh5/model`）。
- **FFI 薄壳**（信任边界，同 C++ 原版指针纪律，无假设 spec）：`src/common/verified/completion_gate_ffi.rs`。
- **C++ 替换**：`src/common/utils/thread_completion_gate.h` 已转发到验证核心（API 不变，4 个 aicpu_executor 调用点零改动）。
- **Rocq 精化**：`src/common/verified/rocq/High.v` + `Low.v` + `Extract.v` + `oracle_main.ml`（`refactor_prove`：THEOREMS_CHECKED，**14 个定理全部 closed**、零 Axiom 零 Admitted；提取的 OCaml oracle 随证据包交付）；manifest `fm-witness-refinement.json`（repo 根与 rocq 目录各一份）；证据包 `fm-reports/evidence/fm-witness-refinement-bswq97xm/model`（`refactor_verify`：**integrity-verified**，27 artifacts，evidenceSha256 `cbe85a9ab920bb52491a4682949b062d18dded2c201c10c6405fb73dfdb4944f`）。
- **验证契约**（C++ wrapper 侧必须保持，Verus 侧已按此验证）：`publish_ready` 仅由 `arrive` 返回 `is_last==true` 的线程在 `finalize()` 返回后调用；每轮每线程恰一次 arrive；reset 仅在轮次外单线程调用。

## 6. 工具运行总账

**C++ UT 全树扫描（批次七，当前 HEAD）**：全树 `tests/ut/cpp` 构建后逐个运行全部 UT 可执行（约 200 个二进制），仅两处失败：`test_a5_hbg_graph_submit_failure`（4 例）与 `test_device_phase_capture_env_off`（1 例，测试桩无可用时钟源，0 tests passed）。**两处均在基线 fab72f300 的独立 worktree 上复现相同失败**——属上游预存问题，与本项目改动无关；`test_fake_child_kernel.so` 为夹具 bundle 非测试二进制，不计。覆盖已验证组件的 UT（mailbox/credit gate/scheduler retirement/dep_gen_replay/mix_admission/control-copy/graph activation 等）全部通过。pyut 树 37 个收集错误为预存环境缺口（venv 无 torch），与改动无关。（防虚报）

| 工具 | 次数 | 结果摘要 |
|---|---|---|
| preflight | 4 | 4 域 complete；L4 均曾 BLOCKED_INPUT(REFINEMENT_MANIFEST_REQUIRED)，manifest 落盘后本轮已闭环 |
| proof_audit | 2 | worker: NO_RUST_SOURCES（C++ 不在扫描面，如实）；hbg: 1 extern_c 信任边界（predicate_verified.rs） |
| design | 7 | 5×DESIGN_READY + 2 次经迭代修正后 READY（含主线程 2 个协议） |
| check | 10+ | 控制/协议模型 NO_VIOLATION ×7；变异体 MODEL_COUNTEREXAMPLE ×5（判别力验证）；STATE_LIMIT_REACHED ×1（P1 骨架，开放记录） |
| Verus --no-cheating | 多轮迭代 | completion_gate 核心 4 verified, 0 errors（FFI 薄壳 verify(false) 未计入 verified） |
| Rocq 编译+审计 | — | High.vo/Low.vo；9 关键定理 Print Assumptions = Closed under the global context |

未跑/被阻断（如实）：onboard（真硬件）模式构建与 HCCL 路径超时行为核实；`reservation_compare`/`refactor_compare`（无对比交付需求）；L4 证据包 `refactor_prove` 于工作树提交后执行（见 §5）。
