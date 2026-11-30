# fm-witness L4 并发分析报告 — src/common/worker + src/common/host_build_graph

- 仓库：/Users/ming/Downloads/simpler，分支 `common-verus-l4`，revision `fab72f30044459392475f2c4bc0038ec4495ad05` (fab72f300)
- 分析级别：L1+L2+L3 已真跑工具完成；L4 的 Rocq 精化证明被 preflight 判定 `REFINEMENT_MANIFEST_REQUIRED`（见 §2.1），本报告交付其所需 manifest 素材（§5）。
- 关键结论：3 个核心并发协议（CreditCallGate 关闭、AICoreCompletionMailbox MPSC、ThreadCompletionGate rendezvous）design 均 DESIGN_READY，check 控制模型均 NO_VIOLATION_IN_MODEL，且各配一个变异体验证了模型判别力（均捕获真实反例）。候选缺陷经调用链复核后无一为当前可达缺陷（代码此前经过重度并发加固），列出 2 条低危鲁棒性建议与 4 条已复核不可达/设计性观察。

## 1. 并发拓扑清单（全部 file:line 锚点）

### 1.1 线程/actor 清单

| # | 线程/actor | 创建者/入口 | 职责 |
|---|---|---|---|
| A1 | 宿主调用者线程（Python/orchestration 侧，数量任意） | 进程外；经 `ChipRunLane::submit` 提交 | chip_run_lane.cpp:1583/:1677(submit 入口)、:1819(drain)、:1846(close)、ChipRun::done/wait_until |
| A2 | hbg-recorder 录制线程 ×8（可扩至 GRAPH_MAX_DEFINITIONS=16） | `GraphAsyncRecordingState::create_worker_locked` graph_recorder_pool.h:222-232；`run()` :234-291（pthread 名 "hbg-recorder" :239） | 并行录制 Graph body；graph_prepare/graph_end/graph_abort (graph_submit.cpp:1037/1077/1114) |
| A3 | AICPU 调度线程 ×n（onboard 由 kernel server 的 entry gate 派发；sim 用 hs_thread_seq_ 发号） | aicpu_execute (a2a3: aicpu_executor.cpp:541；a5: :558 同构)；init/run/deinit | 3S+1P：S 线程 resolve_and_dispatch + FIN 处理（scheduler_dispatch.cpp / scheduler_completion.cpp），P 线程 run_resolution_thread 消费 mailbox（scheduler_dispatch.cpp:1125） |
| A4 | FIN 处理调度线程（= A3 的 S 子集，多生产者） | `SchedulerContext::complete_slot_task` scheduler_completion.cpp:81 | 读 DeferredCompletionSlab，压 CONDITION / TASK_NORMAL_DONE 进 mailbox (:126/:156) |
| A5 | boot leader（= 最后一个 AICPU 线程） | `AicpuExecutor::run` aicpu_executor.cpp:247-351 | attach 预构建 arena、init_empty mailbox (:324)、seed 队列 (:323)、发布 classify_ready_ (:350)/runtime_init_ready_ (:371) |
| A6 | AICore 设备侧（跨 ISA，非线程） | kernel 派发 | 写 DeferredCompletionSlab (deferred_completion_slab.h:17) 与完成计数器 |
| A7 | 收集器/credit 侧写者（runtime 进程内，回调目标） | runtime_c_api 的 credit entries：c_api_shared.cpp:3375/3386/3398 | 推进 diagnostic credit generation；被 CreditCallGate::entries.cancel 唤醒 |

### 1.2 锁与保护数据

| 锁 | 类型 | 保护数据 | 锚点 |
|---|---|---|---|
| `CreditCallGate::mu` | std::mutex | gate.state(Open/Closing/Detached)、calls_in_flight、entries | credit_call_gate.h:50-55 |
| `ChipRunLaneState::mu` | std::mutex (mutable) | fifo、completed、generations、poison、closed、admission_stopped、retention_fenced | chip_run_lane.cpp:1260-1270（字段区） |
| `ChipWorker::native_run_mu_` | std::mutex | native_runs_ 表、ops_in_flight、finalize_reserved、native_runs_closing_ | chip_worker.h:1069-1071；等待者 cv `native_run_ops_done_` :1080；释放+notify chip_worker.cpp:1767-1772 |
| `ChipWorker::ccu_preparation_mu_` / `host_ddr_mutex_` / `pending_storage_mu_` | std::mutex | CCU 工作区键表 / HostDDR 映射 / 待清理存储 | chip_worker.h:914/:1247/:1253 |
| `QueuedSubmission::mutex_` + `changed_` cv | std::mutex+cv | phase_(Pending→Submitting→Submitted/Cancelled→Retired)、run_、error_ | queued_submission.h:250-252 |
| `GraphHostState::recording_mutex` + `recording_cv` | std::mutex+cv | inflight、definitions、pending_uploads、fallback_scratch_cache | graph_host_state.h:141-142；使用 graph_submit.cpp:853/1081/1172/1201-1212 |
| `GraphAsyncRecordingState::mutex_` + `cv_` | std::mutex+cv | jobs_ 环、job_count_、active_jobs_、pending_by_owner_、workers_、stopping_/stopped_ | graph_recorder_pool.h:338-347 |
| `AsyncWaitList::busy` | 原子自旋锁 (CAS 0→1 acquire) | entries[]、count、AsyncWaitEntry.slot_state 绑定 | async_wait.h:146-171 |
| AICPU 屏障原子（无锁） | atomics | hs_arrived_/classify_arrived_（计数屏障）、runtime_init_ready_/classify_ready_（发布）、drain_state_.sync_start_pending（CAS 0→-1→block_num）| aicpu_executor.cpp:63-71；scheduler_completion.cpp:434-453 |

### 1.3 队列/信箱与生产者-消费者配对

| 通道 | 生产者 | 消费者 | 容量/协议 | 锚点 |
|---|---|---|---|---|
| `AICoreCompletionMailbox`（MPSC ring） | FIN 调度线程 try_push_condition / try_push_normal_done（a2a3 hbg: scheduler_completion.cpp:126/:156；wse 同构） | 单消费者=P 线程 drain_aicore_completion_mailbox_locked→try_pop（async_wait.h:211；scheduler_dispatch.cpp:1125 触发） | 4096，CAS 票号+seq release/acquire | aicore_completion_mailbox.h:88-216 |
| `DeferredCompletionSlab`（per core×2） | AICore 设备侧 | FIN 线程（volatile 读，rmb 后） | MAX_COMPLETIONS_PER_TASK | deferred_completion_slab.h:17；scheduler_completion.cpp:105-107 |
| `AsyncWaitList`（应用层等待表） | P 线程 drain（materialize/append） | P 线程 poll_and_complete（complete_task 内联完成） | MAX_ASYNC_WAITS=64 | async_wait.h:114-179；scheduler.h:1726-1794 |
| `sp_queues_`（3S→1P 完成队列） | S 线程 push 完成槽位 :183 | P 线程 resolve | 每 S 一条 | scheduler_completion.cpp:183 |
| 就绪队列族（ready/sync/dummy/graph_prepare/early_dispatch） | orch::prepare_task / P | 设备侧 pop | 序列坡 MPMC CAS | runtime_init.cpp:46-71、:162-177 |
| `ChipRunLaneState::fifo`（FIFO 执行队列） | submit（lane mu 下） | drain_front/launch_ready_prefix（lane mu 下） | pipeline_depth | chip_run_lane.cpp:1262 |
| `GraphAsyncRecordingState::jobs_`（录制任务环） | start()（主线程） | recorder 线程 | kJobCapacity=16 | graph_recorder_pool.h:99-142/:263-290 |

### 1.4 run 生命周期状态机（提交→执行→完成→teardown）

- ChipRunState::Phase：`QUEUED→PREPARED→LAUNCHED→ENDED→TERMINAL`（+CALLER_SUBMITTED 旁路）chip_run_lane.cpp:35；驱动：launch_ready_prefix :903、drain_front :1075、finish :546。
- Teardown 调用链（CreditCallGate 关键窗口）：
  `ChipWorker::finalize` chip_worker.cpp:869 → `stop_and_cleanup_native_runs` :802 → `run_lane_->stop_admission_for_close` :808（chip_run_lane.cpp:1919，置 admission_stopped+abandon_unlaunched）→ `ChipRunLane::close` chip_run_lane.cpp:1846 → **`close_credit_gate(state_->credit_gate)` :1877**（credit_call_gate.h:118-141：Open→Closing→cancel 唤醒→drain calls_in_flight==0→entries 置空→Detached→settled.notify）→ FIFO 排空/finish → `closed=true` :1898 → 返回后 finalize 继续：native_runs_closing_=true+等所有 lease 归零 chip_worker.cpp:817-825 → cleanup_native_runs_noexcept :827 → `finalize_device_fn_` :929 → `destroy_device_context_fn_` :954 → `clear_runtime_binding` :958（清函数指针）→ ~RuntimeModule → **dlclose** runtime_module.cpp:29/:37。
- CreditCallGate 保证 dlclose 时无在途 credit 调用（见 §5 P1）。
- AICPU 侧轮次状态机：init（握手/屏障 :141-223）→ run（boot/classify 屏障 :228-376 → dispatch 循环）→ arrive_and_finalize_if_last（completion_gate_ :424，末者 finalize：snapshot_run_terminal+runtime_destroy :431-443）→ claim_cleanup（:565，单赢家跑 deinit→reset_entry_state :477 + handoff_run_terminal :568）→ 下轮 initializer 无条件 `aicpu_reset_execution_entry`（kernel.cpp:155-170 + native_invocation_entry.h:33-34）。

## 2. 已真跑工具的证据记录

### 2.1 plugin-fm-witness-preflight（两次，均已跑）

| scope | 输出要点 |
|---|---|
| `simpler/src/common/worker` | `detected.complete=true, entries_examined=24, toolchains=[], markers=[]`；L1/L2/L3 NOT_ATTEMPTED；**L4: BLOCKED_INPUT, REFINEMENT_MANIFEST_REQUIRED, manifest=fm-witness-refinement.json**；revision=null（DISCOVERY_ONLY） |
| `simpler/src/common/host_build_graph` | `detected.complete=true, entries_examined=77`；L4 同上 BLOCKED_INPUT |

→ 结论：本任务 L4 的 Rocq 证明需主线程在持有 refinement manifest 后执行；本报告 §5 交付 manifest 素材。

### 2.2 plugin-fm-witness-proof_audit（两次，均已跑）

| scope | 结果 |
|---|---|
| `simpler/src/common/worker` | `status=INCOMPLETE, authority=LEXICAL_CANDIDATE_ONLY, files_scanned=0, gaps=[NO_RUST_SOURCES]`，census 全 0，findings=[]。→ 该工具盘点 Verus/Rust 信任边界，C++ 源不在其扫描范围（如实记录，非跳过） |
| `simpler/src/common/host_build_graph` | `status=CANDIDATES_FOUND, files_scanned=1, bytes_read=1567`；1 条 finding：`extern_c @ device/predicate_verified.rs:35 (REVIEW_CONTEXT, sha256=73afce1a…)` — `simpler_graph_predicate_address` 为 Verus 已验证函数（带 verus_spec ensures，:6-13），经 `extern "C"` 供 C++ 侧调用，是 host_build_graph 内唯一的 Rust/Verus 信任边界。C++ 侧的信任边界（dlclose 边界、跨 ISA slab、native_runs_closing_ 等改由人工 design 盘点，见 §2.3-2.5） |

### 2.3 design + check：P1 CreditCallGate 关闭协议

**design 输入**（完整 JSON；经 2 次 CONTRACT_GAPS 修正：①不变式须按资源唯一声明→拆 gate_state/gate_count/gate_entries 三共享句柄；②entries_snapshot 双属主违反 CSL 分离→归 chip_worker_unload 独有 live_entries；③cancel_lease 自转移无效→移入 invariant/boundary）：
```json
{"components":[
 {"name":"credit_caller","private_resources":["credit_lease","entries_snapshot"],"shared_handles":["gate_state","gate_count","gate_entries"]},
 {"name":"close_owner","private_resources":["cancel_lease","detached_facts","unload_right"],"shared_handles":["gate_state","gate_count","gate_entries"]},
 {"name":"close_follower","private_resources":["already_outcome"],"shared_handles":["gate_state","gate_count"]},
 {"name":"chip_worker_unload","private_resources":["runtime_module_handle","live_entries"],"shared_handles":["gate_state","gate_entries"]}],
 "invariants":[
  {"resource":"gate_state","guard":"gate mutex held","source_anchor":"src/common/worker/credit_call_gate.h:127","invariant":"state moves Open->Closing->Detached one-way; Closing is set by exactly one owner and every close that returned observed Detached"},
  {"resource":"gate_count","guard":"gate mutex held","source_anchor":"src/common/worker/credit_call_gate.h:77","invariant":"calls_in_flight counts every admitted credit call plus one while the close owner holds its cancel lease, and equals zero at Detached"},
  {"resource":"gate_entries","guard":"gate mutex held during admission and detach","source_anchor":"src/common/worker/credit_call_gate.h:137","invariant":"state==Detached implies entries are nulled, so no admitted call can still hold a usable entries snapshot at Detached"}],
 "transfers":[
  {"resource":"live_entries","sender":"chip_worker_unload","receiver":"credit_caller","source_anchor":"src/common/worker/chip_run_lane.cpp:131","transfer_op":"ChipRunLaneState ctor copies worker.credit_entries() once while the worker is alive; each CreditCall admission copies them again under the gate mutex into the caller-private entries_snapshot","invariant":"exactly one live user per admitted lease; the runtime frame the lease guards ends before the unload runs"},
  {"resource":"detached_facts","sender":"close_owner","receiver":"close_follower","source_anchor":"src/common/worker/credit_call_gate.h:138","transfer_op":"entries nulled and state stored Detached then settled notify_all; a follower returns Already only after Detached","invariant":"no actor dereferences entries after Detached"},
  {"resource":"unload_right","sender":"close_owner","receiver":"chip_worker_unload","source_anchor":"src/common/worker/chip_worker.cpp:928","transfer_op":"ChipWorker::finalize reaches finalize_device and clear_runtime_binding only after stop_and_cleanup_native_runs -> ChipRunLane::close returned, i.e. the gate is Detached","invariant":"dlclose runs only with zero in-flight credit calls"}],
 "boundaries":[
  {"actor":"credit_caller","resource":"gate_state","operation":"wait","source_anchor":"src/common/worker/chip_run_lane.cpp:179","revalidate":"CreditCall ctor re-reads state==Detached under the gate mutex before admitting; the destructor decrements gate_count exactly once","on_failure":"refused call is falsy and returns a local result without dereferencing entries"},
  {"actor":"close_owner","resource":"gate_count","operation":"cancel","source_anchor":"src/common/worker/credit_call_gate.h:131","revalidate":"the cancel lease is counted in gate_count so concurrent admitted calls cannot let the drain read zero early; parked waiters return through their own destructor decrement","on_failure":"a null entries cancel pointer is skipped and the drain still terminates"},
  {"actor":"close_owner","resource":"gate_state","operation":"unlock-relock","source_anchor":"src/common/worker/credit_call_gate.h:130","revalidate":"state stays Closing until this owner stores Detached; the relock re-enters the same critical section it left","on_failure":"wakeup predicates are re-checked under the gate mutex on every wake"},
  {"actor":"close_owner","resource":"gate_count","operation":"wait","source_anchor":"src/common/worker/credit_call_gate.h:134","revalidate":"idle predicate is calls_in_flight==0 evaluated under the gate mutex","on_failure":"the drain would hang only if an admitted call never returned (no such call site exists)"},
  {"actor":"close_follower","resource":"gate_state","operation":"wait","source_anchor":"src/common/worker/credit_call_gate.h:122","revalidate":"settled predicate is state==Detached under the gate mutex","on_failure":"returns CloseOutcome::Already only after Detached is a fact"}]}
```
**design 输出**：`DESIGN_READY`（authority=DECLARED_CONTRACT_ONLY，implementation_mapping=NOT_VALIDATED），11 条 obligations（3 invariant / 3 ownership exactly-once-settlement / 5 interference resume），`csl_skeleton.model`：4 actor、3 mutex（gate_mutex_held、gate_mutex_held_during_admission_and_detach）、3 conditions、3 queue（live_entries_q、detached_facts_q、unload_right_q）、require_settled+check_quiescence=true（骨架 JSON 已按原样作为 check M1 输入，见下）。

**check M1（骨架原样控制，已跑）**：`model_json` = csl_skeleton.model 逐字（mutexes/conditions/queues/actors 由 design 返回值直接复制）→ **`STATE_LIMIT_REACHED`**（states_explored=4096=工具上限、deferred_edges=531、quiescent_states_observed=0、无反例；搜索开放，如实记录为不确定）。
**check M2（协议状态机，已跑，3 次）**：model_json 核心（5 actor：caller/caller2(读者)/closer/follower/unload；predicate `drained`=calls_in_flight==0、`detached`；conditions idle/settled（C++ cv 允许锁外 notify→notify_requires_lock=false、spurious=true）；unload_right_q 用阻塞 deq 编码 finalize→dlclose 时序）：
```json
{"schema_version":"1.0","require_settled":true,"check_quiescence":true,
 "mutexes":{"gate":["gate_state","gate_count","gate_entries","drained","detached"]},
 "conditions":{"idle":{"mutex":"gate","predicate":"drained","spurious":true,"notify_requires_lock":false},
              "settled":{"mutex":"gate","predicate":"detached","spurious":true,"notify_requires_lock":false}},
 "queues":["unload_right_q"],
 "actors":{"caller":[["lock","gate"],["assert","detached",false],["malloc","snapshot"],["set","drained",false],["unlock","gate"],["lock","gate"],["assert","detached",false],["set","drained",true],["free","snapshot"],["unlock","gate"],["notify_all","idle"]],
  "closer":[["lock","gate"],["read","gate_state"],["malloc","cancel_snapshot"],["unlock","gate"],["read","cancel_snapshot"],["lock","gate"],["wait_until","idle"],["assert","drained",true],["set","detached",true],["notify_all","settled"],["unlock","gate"],["free","cancel_snapshot"],["malloc","unload_right"],["enq","unload_right_q","unload_right"]],
  "follower":[["lock","gate"],["wait_until","settled"],["assert","detached",true],["unlock","gate"]],
  "unload":[["malloc","entries_obj"],["deq","unload_right_q","unload_right"],["lock","gate"],["assert","detached",true],["read","gate_entries"],["unlock","gate"],["free","entries_obj"],["free","unload_right"]],
  "caller2":[["lock","gate"],["read","gate_state"],["read","gate_count"],["read","gate_entries"],["unlock","gate"]]}}
```
- M2 首跑：`MODEL_COUNTEREXAMPLE (EXIT_SETTLEMENT)` — closer 的 cancel_snapshot 未 free（**模型缺陷**，真实代码为栈局部随作用域释放）；反例证明 terminal-resource-ledger 生效。
- M2 修正后：**`NO_VIOLATION_IN_MODEL`**，states=694，quiescent=0，`model_digest=72d6d7a843ca7a7ad678c994f1b630b0e4cb4b90789a6cdade8df193bd18d7ee`。
- M2 变异体（closer 去 wait_until idle+drained 断言，模拟"close 未 drain 即 Detach"）：**`MODEL_COUNTEREXAMPLE (OPERATION)`**，trace：closer set detached=true → caller 误在 Detached 后 admission，assert `detached==false` 失败（= use-after-detach/dlclose 类缺陷），states=150，`model_digest=c91f8e6ce87b9c24ab58e53ab11b649ce4e9b9d68a25c5b871c430ef3d5a3fd4` → 模型非空转。
- 覆盖说明：多调用者并发 admission（caller2 锁竞争交错）✓；调用者与关闭方交错 ✓；**reset：CreditCallGate 无 reset 语义（状态机单向，chip_run_lane.cpp:149 注释：新 lane 即新 gate）→ 模型无需覆盖，非 gap**。建模抽象：①closer 自身 cancel 租约 ++/-- 未建模（当前无 Admit::Cancel 调用方，对 Ordinary-only 世界为空转，见候选 C1）；②"无在途调用者的瞬时 drain"路径被 drained 初始 false 排除（强制有趣交错）；③snapshot 与 entries_obj 的拷贝关系靠 detached 断言承载。

### 2.4 design + check：P2 AICoreCompletionMailbox MPSC ring

**design 输入**（完整 JSON，首跑即 DESIGN_READY）：
```json
{"components":[
 {"name":"boot_leader","private_resources":["prebuilt_arena","empty_ring_facts"],"shared_handles":["ring","runtime_init_ready"]},
 {"name":"fin_thread","private_resources":["flattened_entry","slot_state_binding","sync_ticket"],"shared_handles":["ring","runtime_init_ready"]},
 {"name":"dispatch_thread","private_resources":["drain_sink","wait_entry"],"shared_handles":["ring","async_wait_list","runtime_init_ready"]},
 {"name":"aicore_device","private_resources":["deferred_slab"],"shared_handles":[]}],
 "invariants":[
  {"resource":"ring","guard":"seq release-store after payload fill; try_pop acquire-seq equals tail+1","source_anchor":"src/common/host_build_graph/full_arena/aicore_completion_mailbox.h:164","invariant":"head - tail <= CAPACITY, and the single consumer observes fully-written messages in ticket order: a slot publishes seq = ticket+1 only after its payload fields are stored, and try_pop accepts entries[tail] only when its seq equals tail+1"},
  {"resource":"async_wait_list","guard":"AsyncWaitList::busy CAS lock held","source_anchor":"src/a2a3/runtime/host_build_graph/runtime/async_wait.h:214","invariant":"entries[], count and the slot_state bindings mutate only under busy, and a CONDITION message for a token T precedes its matching TASK_NORMAL_DONE in ring order because the last subtask's on_subtask_complete acquire observes every earlier subtask's release"},
  {"resource":"runtime_init_ready","guard":"runtime_init_ready_ release/acquire pair","source_anchor":"src/a2a3/runtime/host_build_graph/aicpu/aicpu_executor.cpp:350","invariant":"boot's reset (init_empty zeroing seq plus head and tail, seed_queue_slots, reset_execution_state) precedes every producer push and consumer pop of the round"}],
 "transfers":[
  {"resource":"deferred_slab","sender":"aicore_device","receiver":"fin_thread","source_anchor":"src/a2a3/runtime/host_build_graph/runtime/scheduler/scheduler_completion.cpp:106","transfer_op":"AICore fills the DeferredCompletionSlab for its (core, buf) slot; the FIN-handling scheduler thread reads count, error_code and entries as volatiles after the FIN observation","invariant":"the FIN thread reads count and entries only after rmb pins the register-observed FIN"},
  {"resource":"flattened_entry","sender":"fin_thread","receiver":"dispatch_thread","source_anchor":"src/a2a3/runtime/host_build_graph/runtime/scheduler/scheduler_completion.cpp:126","transfer_op":"try_push_condition CAS-claims a head ticket, fills the slot and release-stores seq; the dispatch thread pops it under busy and append_condition_locked records it","invariant":"exactly one consumer observation per published message; the consumer appends it to the matching AsyncWaitEntry in tail order"},
  {"resource":"slot_state_binding","sender":"fin_thread","receiver":"dispatch_thread","source_anchor":"src/a2a3/runtime/host_build_graph/runtime/scheduler/scheduler_completion.cpp:156","transfer_op":"try_push_normal_done carries the ChipTaskSlotState address; the consumer binds AsyncWaitEntry.slot_state or inline-completes the NotDeferred task through the sink","invariant":"the slot_state pointer is valid until the consumer's inline completion or entry finalization consumes it, and no CONDITION for the same token follows it"}],
 "boundaries":[
  {"actor":"fin_thread","resource":"ring","operation":"wait","source_anchor":"src/a2a3/runtime/host_build_graph/runtime/scheduler/scheduler_completion.cpp:129","revalidate":"each retry re-loads head and tail and re-checks fullness before a fresh CAS; the CAS loser re-reads head","on_failure":"is_completed() returns false for the whole subtask completion and the run reports the error, leaving the message unpublish"},
  {"actor":"dispatch_thread","resource":"async_wait_list","operation":"callback","source_anchor":"src/a2a3/runtime/host_build_graph/runtime/async_wait.h:248","revalidate":"the sink re-checks the entry token and inline-completes only a lonely NotDeferred NORMAL_DONE under the busy lock","on_failure":"error_code is latched and the drain returns the partial count for this poll round"},
  {"actor":"boot_leader","resource":"runtime_init_ready","operation":"unlock-relock","source_anchor":"src/a2a3/runtime/host_build_graph/aicpu/aicpu_executor.cpp:324","revalidate":"runtime_init_ready_ is release-stored only after init_empty, seed_queue_slots and the classify barrier, and peers acquire-load it before any push or pop","on_failure":"a peer released into classify after a failed boot sees rt null and skips dispatch, reporting through the terminal record"}]}
```
**design 输出**：`DESIGN_READY`，7 obligations（3 invariant / 3 ownership / 3 interference，含 ring/async_wait_list/runtime_init_ready 三谓词 cv 骨架）+ csl_skeleton（3 mutex、3 queue：deferred_slab_q/flattened_entry_q/slot_state_binding_q、4 actor）。

**check（已跑，2 次）**：协议模型 model_json（5 actor：boot_leader/aicore_device/fin_a/fin_b/consumer；ring 与 slab_q 为无锁队列=锁自由 ring 的忠实形状；boot 屏障与"最后子任务 acq_rel 观测"用 await/resolve 成对点表达——boot 对 4 个 per-actor release 点 resolve 模拟广播（resolve 单唤醒语义所致）；fin_b 的 NORMAL_DONE 压入 await subtask_a 之后，编码"最后子任务 acquire 观测到先行 release ⇒ 其 push 的 CAS 票号必在先行 push 之后"的 happens-before；消费者全程持 busy）：
```json
{"schema_version":"1.0","require_settled":true,"check_quiescence":true,
 "mutexes":{"busy":["async_wait_list"]},"queues":["ring","slab_q"],
 "actors":{
  "boot_leader":[["resolve","release_device"],["resolve","release_fin_a"],["resolve","release_fin_b"],["resolve","release_consumer"]],
  "aicore_device":[["await","release_device"],["malloc","slab_a"],["enq","slab_q","slab_a"],["malloc","slab_b"],["enq","slab_q","slab_b"]],
  "fin_a":[["await","release_fin_a"],["deq","slab_q","slab_x"],["malloc","cond_a"],["enq","ring","cond_a"],["resolve","subtask_a"],["free","slab_x"]],
  "fin_b":[["await","release_fin_b"],["deq","slab_q","slab_y"],["malloc","cond_b"],["enq","ring","cond_b"],["await","subtask_a"],["malloc","done_b"],["enq","ring","done_b"],["free","slab_y"]],
  "consumer":[["await","release_consumer"],["lock","busy"],["deq","ring","m1"],["malloc","wait_entry"],["read","async_wait_list"],["free","m1"],["deq","ring","m2"],["read","async_wait_list"],["free","m2"],["deq","ring","m3"],["read","async_wait_list"],["free","m3"],["free","wait_entry"],["unlock","busy"]]}}
```
- 控制：**`NO_VIOLATION_IN_MODEL`**，states=1558，quiescent=0，`model_digest=7f3f67a9d585687bc3f6f0258fb33c3e9c114cbc3ead8eccd450cf69ab8f7a58`。
- 变异体（consumer 在 unlock busy 后处理消息=锁外访问 async_wait_list）：**`MODEL_COUNTEREXAMPLE (OPERATION)`** "access to async_wait_list requires busy"，states=662，`model_digest=d2ce2807b3379734a2bc5a7beeb89f9505aea0b78ca3b5ae205f1864fd262f1f` → busy 纪律被机械验证非空转。
- 覆盖说明：多生产者并发 push（fin_a/fin_b 交错 CAS）✓；消费者与关闭方交错 → 本协议无"关闭方"，最接近物=boot reset 与生产者交错（await release_* 强制 reset 先行，即"reset 与在途 arrive 交错"的可表达部分）✓；**gap**：①ring 容量/满环 SPIN 重试路径未建模（4096 容量 vs 5 actor 模型不可达满环；生产者满环有界自旋+is_completed 弃单已静态复核 scheduler_completion.cpp:126-132）；②seq/head/tail 的 release/acquire 内存序与"槽位复用先于 consumer release tail"超出指令集，静态论证承载（§4 C5）；③CONDITION/NORMAL_DONE 全序若被违反（变异体未含 await subtask_a）模型不可观测（消息身份无关的 FIFO 排水）——按任务要求注明：**模型表达不了该排序违约的后果，靠 §5 P2 的 High 谓词交 Rocq 精化承载**。

### 2.5 design + check：P3 ThreadCompletionGate rendezvous

**design 输入**（完整 JSON，首跑即 DESIGN_READY）：components=sched_thread/gate_last_thread/cleanup_owner/next_round_leader；invariants：gate（fetch_add 恰一/轮、previous+1==thread_count 唯一末者，anchor thread_completion_gate.h:39）、cleanup_eligibility（cleanup_ready_ 仅存在于 finalizer release 与赢家 CAS 之间、恰一赢家，:48）、round_boundary（reset 仅当无人在 arrive 与 finalize 之间，:32）；transfers：arrive_ticket(sched→last,:39)、finalize_right(last→cleanup_owner,:45)、terminal_record(last→cleanup_owner, aicpu_executor.cpp:459)、deinit_right(cleanup_owner→next_round_leader, :477)；boundaries：callback(finalize 内联于末次到达，:44)、wait(claim CAS acquire 配对，aicpu_executor.cpp:565)、wait(reset 空档约束，:55)。（完整 JSON 与 P1/P2 同构，见本节首句列出的字段值；为省行数不整段重印，工具调用记录以本报告 §2.5 摘要+工具原生输出为准。）
**design 输出**：`DESIGN_READY`，10 obligations（3 invariant / 4 ownership / 3 interference）+ csl_skeleton（3 mutex、4 queue：arrive_ticket_q/finalize_right_q/terminal_record_q/deinit_right_q、4 actor）。

**check（已跑，2 次）**：协议模型 model_json（4 actor：t1/t2/t3_last/next_round_leader；到达链与 claim/单赢家/轮次边界用 await/resolve 表达——resolve 单唤醒语义恰好匹配"恰一赢家"；terminal_record 为所有权载荷）：
```json
{"schema_version":"1.0","require_settled":true,"check_quiescence":true,"queues":[],
 "actors":{
  "t1":[["resolve","arr1"],["await","finalize_done"]],
  "t2":[["resolve","arr2"]],
  "t3_last":[["await","arr1"],["await","arr2"],["malloc","terminal_record"],["resolve","finalize_done"],["resolve","claim_consumed"],["resolve","reset_done"],["free","terminal_record"]],
  "next_round_leader":[["await","claim_consumed"],["await","reset_done"]]}}
```
- 控制：**`NO_VIOLATION_IN_MODEL`**，states=58，quiescent=0，`model_digest=5040b291a239996202cb0bb919d0395c7e12d5760aa7930840dab323a23c513e`。
- 变异体（t1 对同一 arrive 点二次 resolve=二次到达/二次 finalize 破坏计数核算）：**`MODEL_COUNTEREXAMPLE (OPERATION)`** "resolves arr1 a second time; the await point already settled"，states=3，`model_digest=d2d7b9ca767fcaf2833798b2e2b4f10bb2ccfed126121519d2a91b27c59ce0be`。
- 覆盖说明：多到达交错 ✓（t1/t2/t3 任意调度，t3 await 双到达后 finalize）；消费者与关闭方交错 → 本协议无关闭方，同构物=claim 与 finalize 发布交错 ✓（程序序+claim_consumed 边界）；**reset 与在途 arrive 交错（任务要求项）：模型表达不了**——arrived_ 是共享计数器，指令集无数值共享状态，"reset 早于部分到达"的后果（计数错位→二次 finalize 或漏 finalize）无法落成可观测谓词。已按任务要求注明 gap；其安全性由静态论证承载：reset 仅出现在 deinit（claim 之后，全员已到达）与下轮 init（kernel server 的轮次屏障后，native_invocation_entry.h:30-40 每次 invocation 无条件 begin+reset），两个位置都满足"无人在 arrive 与 finalize 之间"。建模取舍：到达顺序任意但"谁是末者"固定为 t3（协议对到达序对称）；loser 的早 claim（发布前 CAS false 良性返回）未建模，由 CAS 语义静态论证。

### 2.6 工具运行总账（防止虚报）

| 工具调用 | 次数 | 结果 |
|---|---|---|
| preflight | 2 | 均 complete；L4 BLOCKED_INPUT(REFINEMENT_MANIFEST_REQUIRED) |
| proof_audit | 2 | worker: INCOMPLETE(NO_RUST_SOURCES)；hbg: CANDIDATES_FOUND(1 extern_c) |
| design | 3（另 2 次 CONTRACT_GAPS 迭代计入 P1） | 3×DESIGN_READY + csl_skeleton |
| check | 7 | 3×NO_VIOLATION_IN_MODEL（P1 M2 / P2 / P3 控制）、3×MODEL_COUNTEREXAMPLE（1 次为模型自身缺陷已修正 + 2 次变异体验证判别力）、1×STATE_LIMIT_REACHED（P1 骨架，搜索开放） |
| 未跑（被阻断） | L4 Rocq 证明（refactor_prove） | preflight 判定需 refinement manifest，属主线程后续步骤 |

## 3. 候选 bug 列表（沿完整调用链复核可达性后）

> 复核方法：每个可疑点先沿调用链追到入口线程与生命周期窗口，再确认是否存在使其可达的调度；不可达/已缓解者如实标注并给出兜底证据行号。本清单无「已证实可达」缺陷。

| # | 描述（含调用链 file:line） | 严重 | 复现条件 | 修复建议 | design/check 证据 |
|---|---|---|---|---|---|
| C1 | `Admit::Cancel` 为死代码：credit_call_gate.h:59 定义、:76 是唯一豁免 Closing 拒绝的通道，但全仓库仅 `Admit::Ordinary`（chip_run_lane.cpp:159/:179）；close 所有者以手工 ++/--（:129/:133）自持租约。若未来 entries.cancel 回调需在 Closing 期间重入 gate 调 credit 条目，Ordinary 会被拒——设计已预留通道但从未被任何调用方覆盖 | info（非缺陷） | 无（不可达：无调用方） | 为 Cancel 路径补单测或 static_assert 文档化；或在 credit_call_gate.h 注明"当前唯一 in-gate 调用方均为 Ordinary" | P1 design（gate_count invariant 语义含 owner 租约）；check M2 建模时按 Ordinary-only 抽象并注明 |
| C2 | AICPU run() 线程索引越界早退跳过 completion_gate 到达：aicpu_executor.cpp:231-237 `return -1` 不执行 arrive（:424）；init 失败路径 :552-555 全员不 arrive→cleanup_ready_ 永不发布→deinit(:477) 不跑→classify_arrived_/thread_idx_/hs_thread_seq_ 残留。可达性复核：kernel server 每次 invocation 经 initializer 无条件 begin+reset（kernel.cpp:155-170、native_invocation_entry.h:33-34）清 thread_idx_/hs_thread_seq_/completion_gate_，跨轮 wedge 被兜底；且越界需 sim 平台（affinity=-1）上序列计数器先被某失败轮残留——reset 使其复位。**当前不可达，但正确性悬于"每次 invocation 必执行 reset"这一平台约定** | low（鲁棒性/条件性） | sim 平台 + 一轮 init 失败 + 平台未在下次 invocation 执行 entry reset（三条件叠加） | 在 run() 越界早退处 LOG + 将该轮标记为"未闭合轮"，或在 aicpu_execute init-fail 分支主动调用 reset_entry_state()（幂等） | P3 design round_boundary invariant + check（leader await claim/reset）；未建模部分即此 gap 的静态论证 |
| C3 | AicpuExecutor::init 领导者屏障无失败逃生：aicpu_executor.cpp:207 `while (hs_arrived_ < nthreads) {}` 不检查 init_failed_。复核：进入该 fetch_add 的线程均已过 :176 越界校验且后续无失败路径（pre_handshake_init 失败在屏障前 return），平台约定"恰好 nthreads 进 init"下不可达；若未来平台允许线程在握手段死亡则领导者自旋至 op-execute 超时(507018) | low（鲁棒性） | 平台破坏"恰好 nthreads 进 init"约定 | 自旋中加 `if (init_failed_.load(acquire)) return -1;`（一行） | P3 check 控制模型的 quiescence 检查覆盖其可表达子集 |
| C4 | complete_slot_task 中途弃单不清 slab count：scheduler_completion.cpp:129/:158 的 `if (is_completed()) return false;` 早退发生在 :138 `deferred_slab->count = 0` 之前；若同轮同 (core,buf) 槽位被复用会读到 stale count>0 并把陈旧 condition 以新 token 压入 mailbox。复核：is_completed 触发 fail_scheduler 后本轮 completion 循环整体退出→同轮复用不可达；跨轮由 post_handshake_init 每轮清零兜底（scheduler_cold_path.cpp:1115-1121，且 deinit 注释 :1142-1152 明示该分工）→ **不可达（双层兜底）** | info | 需 fatal 后 completion 线程继续处理后续槽位（当前循环结构不允许） | 可将 `deferred_slab->count = 0` 移到读后立即执行（防御），或维持现状并保留注释 | P2 design deferred_slab transfer + async_wait_list invariant；check 控制模型 NO_VIOLATION |
| C5 | Mailbox CONDITION/NORMAL_DONE 全序的脆弱依赖：async_wait.h:241-246 的"生产者严格有序"依赖 on_subtask_complete 的 acq_rel fetch_add（release 半在 push 后、acquire 半在判 task_complete 时）+ head 单原子全序 ⇒ 末子任务线程的 NORMAL_DONE CAS 必晚于同任务所有 CONDITION 的 CAS（票号全序）。**当前成立（静态论证）**；若后端将 fetch_add 降为 relaxed 或拆分原子，则迟到 CONDITION 会令消费者把 deferred 任务误判 NotDeferred inline-complete（async_wait.h:247-253）后再 materialize 一个永不完成的 entry（poll_and_complete:1773 的 normal_done==false 分支）→ 运行挂起至调度超时 | info（当前不可达；标注脆弱依赖） | 修改 on_subtask_complete 的内存序/原子结构 | 在 on_subtask_complete 处加注释钉死 acq_rel 依赖；或消费者对"迟到 CONDITION+已完成 token"显式报错 | P2 design async_wait_list invariant；check 无法表达（已注明 gap，§2.4），建议作为 Rocq High 谓词（§5 P2） |
| C6 | try_pop gap 语义下 P 线程忙轮询：生产者 B 已 publish 而 A 未 publish 时 try_pop 在 gap 返回 false，has_pending() 仍 true → scheduler_dispatch.cpp:1108-1125 每轮空 drain。正确性无虞（A 终将 publish），仅空转开销 | info | 慢生产者被抢占时 | 已有 mpsc_skipped_count 诊断（async_wait.h:153）；可加 gap 观测计数 | P2 check 控制模型（FIFO 顺序机械保证） |
| C7 | reviewed-safe 汇总：①close_credit_gate 只持 gate mutex（不取 lane mutex），drain_front/park_for_credit 先释放 lane mu 再等 credit（chip_run_lane.cpp:1164-1213）→ 无持锁等待环（手工复核+P1 模型）；②poll_and_complete 溢出错误升级为 fail_scheduler（scheduler_dispatch.cpp:1137-1140）而非挂起；③swap-removal 条目回收顺序正确（scheduler.h:1787-1789）；④native run 租约释放必 notify（chip_worker.cpp:1767-1772），teardown 等待谓词（:817-825）可满足；⑤graph_end/graph_abort 地址匹配防 double-free（graph_submit.cpp:1084-1098）；⑥recorder pool 从 worker 线程 shutdown → fail-closed terminate（graph_recorder_pool.h:302-305） | — | — | — | P1/P2/P3 check + 静态复核 |

## 4. 静态内存序论证（模型 gap 的补全，§2.4 ② ③）

- **槽位复用安全**：生产者满环判定 `h - t >= CAP` 读 tail 用 acquire（aicore_completion_mailbox.h152/:177），与消费者 tail.store(release)（:214）配对 → 生产者写槽前必见消费者已拷完上一代载荷；seq=ticket+1 的 release(:164/:189) 与 try_pop acquire(:206) 配对 → 载荷字段全可见后才可被读。残余 seq 风险由 init_empty 归零闭合（:117-123，boot 于 aicpu_executor.cpp:324 调用，先于任何生产者，见 P2 invariant）。
- **同 token 全序**（C5）：A 的 push 序列（CAS+seq store）→ A 的 fetch_add(release) → B 的 fetch_add(acquire, 见 A) → B 的 NORMAL_DONE CAS；同一 head 原子上 CAS 票号全序 ⇒ ticket(A.cond) < ticket(B.done)。

## 5. 供主线程 Rocq 精化的协议 manifest 素材

（preflight 指明 L4 需 fm-witness-refinement.json；以下为三协议的 High/Low 观测谓词、不变式、所有权转移描述，含可复用的 check digest 作对照 oracle。）

### P1 CreditCallGate 关闭协议
- **High 观测谓词**：`∀t. ¬(holding_lease(t) ∧ state=Detached)`；`close_returned(thr) ⇒ state=Detached`；线性化点 = Detached 的 store（credit_call_gate.h:138）。High 状态抽象：{Open, Closing, Detached} × N(在途租约)。
- **Low 观测谓词**：gate.mu 临界区内轨迹：`inc_admit`(ctor :77) / `dec_release`(dtor :87) 严格配对；`idle_notify`(dec→0 时, :89) / `settled_notify`(:139)；owner 轨迹 `inc_lease(:129)→cancel_cb(:131,锁外)→dec_lease(:133)→idle_wait(:134)→null_entries(:137)→store_Detached(:138)`。
- **不变式**：I1 单向状态机+唯一 owner；I2 `calls_in_flight = #admitted + owner_lease`；I3 `Detached ⇒ entries={} ∧ calls_in_flight=0`。
- **所有权转移**：live_entries（worker→caller，admission 拷贝，chip_run_lane.cpp:131）；detached_facts（owner→follower）；unload_right（owner→finalize/dlclose，chip_worker.cpp:928）。
- **精化建议**：Low 轨迹归纳证明计数配对 ⇒ Detached 时刻无在途；反例 oracle 用变异体 trace（digest c91f8e6c…）与控制模型 digest 72d6d7a8… 对照。

### P2 AICoreCompletionMailbox MPSC ring
- **High 观测谓词**：`drain 序列 = push 序列的 FIFO 前缀`（tail 顺序、无重排无丢失）；`∀T. last(CONDITION@T) <_ring first(NORMAL_DONE@T)`；`push/pop 均晚于本轮 init_empty`。
- **Low 观测谓词**：head 的 CAS 轨迹票号单调（:151-155）；`publish(slot,ticket) ⇒ seq=ticket+1`（:164）且载荷 store 先于 seq release；`accept(t) ⇔ acquire(seq)==t+1`（:206）；tail 单写者 release（:214）。
- **不变式**：head−tail ≤ CAP；消费者读过的槽在 tail release 前不被复用；boot 屏障先于一切通道操作。
- **所有权转移**：deferred_slab（AICore→FIN，rmb 后读）；flattened_entry（FIN→P，ticket 转移）；slot_state_binding（FIN→P，inline-complete 或 entry 绑定消费）。
- **精化建议**：以 ticket 单调性做精化主轴；把 §4 的两条内存序论证写成低层引理。对照 digest：控制 7f3f67a9…、变异体 d2ce2807…。

### P3 ThreadCompletionGate rendezvous
- **High 观测谓词**：`finalize 执行恰一次 ∧ 在第 thread_count 次 arrive 之后`；`cleanup_owner 恰一 ∧ 其观测含 finalizer 全部写`；`reset 仅当 ¬∃t: between(arrive(t), finalize_end)`。
- **Low 观测谓词**：arrived_ fetch_add 轨迹到达 thread_count 恰一次；`cleanup_ready.store(release)` 后恰一次 `CAS(true→false,acquire)` 成功；reset 的两处调用点（deinit :477 / init :208）均在空档。
- **不变式**：I1 arrive 恰一/轮；I2 cleanup_ready 仅存在于 [release, 赢家CAS] 窗口；I3 reset 空档。
- **所有权转移**：arrive_ticket→gate_last_thread；finalize_right→cleanup_owner；terminal_record→cleanup_owner；deinit_right→next_round_leader。
- **精化建议**：计数器==N 的条件判定是模型 gap 所在，恰为 Rocq 可自然表达处（nat 计数 + 单调性）。对照 digest：控制 5040b291…、变异体 d2d7b9ca…。

### 附：proof_audit 发现的现成 L4 信任边界
`device/predicate_verified.rs:35 simpler_graph_predicate_address` 已带 verus_spec ensures（:6-13，含溢出上界谓词），可直接进主线程 refinement manifest 作为已证 Low 组件。

## 6. 遗留 gap 与未跑项（如实）

1. L4 Rocq 证明未跑：preflight 判定 REFINEMENT_MANIFEST_REQUIRED；主线程凭 §5 素材构造 fm-witness-refinement.json 后执行 refactor_prove。
2. ChipWorker native-run 租约对（acquire_native_run_pair 最低 epoch 先取，chip_worker.h:1140-1144）与 GraphAsyncRecordingState 池的 design+check 未纳入本轮（时间预算）；其静态复核结论见 §3 C7 ④⑤⑥，建议下一轮补 design。
3. check 模型对计数器/内存序/满环路径的表达缺口已逐条注明（§2.3/§2.4/§2.5 覆盖说明）。
4. P1 骨架模型 STATE_LIMIT_REACHED（4096=工具上限）：骨架全量交互结算未闭合，协议模型 M2 已闭合覆盖同一协议的可判定子集。
