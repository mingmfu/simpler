# fm-witness L4 并发分析报告 — hierarchical/ + platform_comm/

- 仓库：`/Users/ming/Downloads/simpler`，分支 `common-verus-l4`，HEAD `fab72f30044459392475f2c4bc0038ec4495ad05`
- 范围：`src/common/hierarchical/`（orchestrator、worker、worker_manager、scheduler、ring、mpi_group_mailbox、remote_endpoint、remote_wire、mpi_direct_transport、types、tensormap、scope）与 `src/common/platform_comm/`（comm.h、comm_sim.cpp、ccu/）；顺带检查 `task_interface/` 与 `aicpu_loader/`。
- 分析方式：代码精读（并发拓扑、锁序、调用链可达性复核）+ **真跑 fm-witness 工具**（preflight×2、proof_audit×2、design×2、check×8，其中 6 个协议模型 + 2 个变异对照）。
- 「已跑 / 被阻断」如实标注，见 §5。

## 1. 并发拓扑清单

### 1.1 线程 / actor（谁创建、入口 file:line）

| Actor | 创建点 / 入口 | 职责 |
|---|---|---|
| Facade(Orch) 线程 | 用户 Python/绑定线程；`Worker::init` 之后 | `begin_run/submit_*/wait_run`（orchestrator.cpp:50/1109+）、控制面 `control_*`（worker.h:133-260）、teardown `Worker::close`（worker.cpp:307） |
| Scheduler 线程 | `Scheduler::start` scheduler.cpp:122 创建 `sched_thread_(&Scheduler::run)`；worker.cpp:301 启动 | run 循环（scheduler.cpp:265）：poll 端点 → 排空 completion → dispatch；是**唯一** dispatch/progress 驱动线程 |
| fork 子进程（chip/SUB child） | Python facade fork，mailbox 由 parent 写、child 读（worker_manager.h:64-87） | `_chip_process_loop/_sub_worker_loop`；mailbox 状态机 IDLE→TASK_READY→TASK_DONE… |
| `broadcast_register_all`/`broadcast_control_all` 短命线程池 | worker_manager.cpp:2710/2744/2790 | 并行 fan-out 控制命令，join 于同函数 |
| `health_thread_` | remote_endpoint.cpp:437（`start_health_monitor`） | socket 健康帧监视；`stop_health_monitor`:485 join |
| **detached DNS 线程** | remote_endpoint.cpp:142-148（`resolve_tcp_addresses_with_timeout`） | getaddrinfo 超时旁路；**detach**，见候选 B1 |
| `progress_thread_`（每 MPI-group endpoint 一个） | remote_endpoint.cpp:1136（`MpiGroupMailboxTransport::start_progress`） | 承载 group rendezvous `exchange_group_task`，析构 :1103-1110 join |
| mpirun dispatcher 进程（范围外，Python） | 读 `OFF_REQUEST_STATE` futex 字（mpi_group_mailbox.h:63-105） | PER_RANK envelope 执行与应答 |

`task_interface/`（grep 无 thread/mutex/cv）、`aicpu_loader/`（同）**不含并发代码，未纳入**。`platform_comm/ccu/` 为设备侧事件字轮询 + `NativeModuleCache`（ccu_native_module.cpp:232,242 单 mutex），`comm_sim.cpp` 为跨进程 shm 原子 barrier + 进程级 `global_domain_allocations_mutex`（:225）。

### 1.2 锁 / 条件变量 / 原子量与保护数据

| 同步原语 | 位置 | 保护对象 |
|---|---|---|
| `Ring::slots_mu_` | ring.h:193 | `next_task_id_`、`slot_states_`（alloc Phase2 :202，release :220，reset_to_empty :254） |
| `HeapRing::mu/cv`（×4） | ring.h:171 | 每 ring 的 top/tail/released/slot_heap_end；alloc 背压 wait_until（ring.cpp:178），release notify（:236） |
| `Ring::shutdown_` | ring.h:200（atomic） | 唤醒所有 alloc 等待者（ring.cpp:337-342） |
| `TaskSlotState::fanout_mu` | types.h:389 | BUILDING/PENDING→READY/FAILED 迁移、fanin_count/fanout_total/失败消息（types.cpp:62-96） |
| `TaskSlotState::group_mu` | types.h:449 | group 成员状态向量（types.cpp:105；scheduler.cpp:165/635/744） |
| `Scheduler::completion_mu_/completion_cv_` | scheduler.h:170-172 | `completion_queue_`、`wake_generation_`（scheduler.cpp:246-258/315） |
| `Scheduler::loop_mu_` | scheduler.h:166 | 每轮 slot-touching 主体（scheduler.cpp:306）；`release_run` 压实前先取（orchestrator.cpp:696-698） |
| `RunState::completion_mu/cv` | types.h:159 | physical_tasks、submission_closed、first_error（orchestrator.cpp:412-461/935-947） |
| `Orchestrator::runs_mu_/runs_cv_` | orchestrator.h:371 | runs_、run_fifo_、深度配置、active_run_id_ |
| `WorkerThread::admission_mu_` | worker_manager.h:1079 | shutdown_ 与端点发布的线性化（worker_manager.cpp:630） |
| `WorkerThread::lane_mu_` | worker_manager.h:1080 | lanes_（active+staged）（:522-595/856-886） |
| `LocalMailboxEndpoint::mailbox_mu_` | worker_manager.h:735 | mailbox 控制帧/任务帧发布互斥（:1132，控制命令 :1863） |
| `LocalMailboxEndpoint::progress_mu_` | worker_manager.h:737 | EntryRecord/request_frames_、poll/activate/observation（:1411） |
| `LocalMailboxEndpoint::child_mu_` | worker_manager.h:736 | waitpid 存活检查（:351） |
| `RemoteL3Endpoint::command_mu_/command_cv_` | remote_endpoint.h:249 | pending_task_、run_control 与 poll 互斥（remote_endpoint.cpp:1315/1346/1429） |
| `MpiGroupMailboxChannel::lane_mu_` | remote_endpoint.h:123 | mailbox 请求道（exchange :935、run_exchange :1015） |
| `MpiGroupMailboxChannel::group_mu_/group_cv_` | remote_endpoint.h:124-125 | 批量 rendezvous 状态（:978-1085） |
| `MpiGroupMailboxTransport::progress_mu_/cv_` | remote_endpoint.h:189 | 单飞行 progress 请求（:1131-1216） |
| `RemoteL3SocketTransport::health_mu_` 等 | remote_endpoint.h:76-88 | health 状态；progress_command_active_ **无锁单线程**（:604-708，仅 scheduler 线程触达） |
| mailbox 共享字（跨进程） | worker_manager.h:266-306；mpi_group_mailbox.h:39-60 | `__atomic_*` acquire/release；futex wake（mpi_group_mailbox.h:63）；aarch64 ldar/stlr（worker_manager.cpp:383-405） |
| `comm_sim` shm 原子 | comm_sim.cpp:379-981 | alloc_done/ready_count/barrier 计数（`__atomic_*`，SIM_COMM_TIMEOUT_SECONDS 有界） |

### 1.3 队列 / 信箱 / ring 与生产者-消费者配对

| 通道 | 生产者 → 消费者 | 位置 |
|---|---|---|
| `ReadyQueue`（SUB，按 RunId 分区） | Orch submit（types.cpp:155 push）→ Scheduler `dispatch_sub_ready`（scheduler.cpp:597 try_pop） | types.h:532-554 |
| `NextLevelReadyQueues`（每 worker 单队 + group 队） | Orch → Scheduler（scheduler.cpp:658/730/809） | types.cpp:229-296 |
| `completion_queue_` | 端点回调 `worker_done`（scheduler.cpp:248）→ 调度循环排空（:315） | scheduler.h:169 |
| mailbox 任务帧（2×64KiB request frames + entry 表） | Scheduler `submit_progress`（worker_manager.cpp:1236 发布）→ child 复制并回 echo `frame_consumed_generation`；frame 回收 `reclaim_consumed_request_frames_locked`（:470） | worker_manager.h:121/196-214 |
| `MailboxRunEntry`（每 run 一条，跨进程 POD） | parent 写身份（:1173-1197）→ child 写状态字/错误 → parent `poll_progress` 读终端（:1540） | worker_manager.h:145-184 |
| MPI group mailbox（32MiB shm：request/response/error 区） | L4 leader `run_exchange`（remote_endpoint.cpp:842-865 写 REQUEST_READY）→ mpirun dispatcher（futex 等待）→ 写 TASK_DONE → leader 读（:870-913） | mpi_group_mailbox.h:30-60 |
| group 批量缓存 `group_frames_[N]/group_replies_` | 各 rank progress 线程入帧（:999-1008）→ leader 移出组帧（:1008）→ leader 发布应答（:1019）→ 各 waiter 取走自身槽（:1070） | remote_endpoint.cpp:957-1085 |
| Ring HeapRing（4 层） | Orch alloc（ring.cpp:161-194）→ 任务的 slab；消费 `Ring::release`（:216-237）FIFO 推进 `last_alive` → 释放背压 | ring.h:12-51 |
| `MpiDirectTransportHub` outbound/replies 队列 | scheduler 发布帧（enqueue :128）→ Python MPI 泵（poll_outbound :159）→ deliver(:190) → receive(:248) | mpi_direct_transport.cpp |
| 控制面（control frame，经 `mailbox_mu_` 串行） | Facade `control_*` → child `CONTROL_DONE` | worker_manager.cpp:1828-1908 |

## 2. 已真跑工具的证据记录

### 2.1 preflight（两次，均真实执行）

- `scope_hint="simpler/src/common/hierarchical"` → `{"detected":{"complete":true,"entries_examined":23,"toolchains":[],"markers":[]},"toolchain_probe":"NOT_PROBED","levels":{"L1..L3":"NOT_ATTEMPTED","L4":{"status":"BLOCKED_INPUT","reason":"REFINEMENT_MANIFEST_REQUIRED","manifest":"fm-witness-refinement.json"}}}`
- `scope_hint="simpler/src/common/platform_comm"` → 同上，`entries_examined:18`。
- 结论：**L4 Rocq 证明路线被阻断**（工作区无 `fm-witness-refinement.json`）；L3 design/check 路线可用，本报告以此为准。

### 2.2 proof_audit（两次，均真实执行；如实记录：对 C++ 仓库为 INCOMPLETE）

- `scope_hint="simpler/src/common/hierarchical"` → `{"language":"verus","status":"INCOMPLETE","authority":"LEXICAL_CANDIDATE_ONLY","coverage":{"entries_examined":23,"files_scanned":0,"bytes_read":0,"complete":false,"gaps":["NO_RUST_SOURCES"]},"census":{全 0},"findings":[]}`
- `scope_hint="simpler/src/common/platform_comm"` → 同上，`entries_examined:18`。
- 释读：该审计器只扫描 Verus/Rust 源的信任边界标记；本仓库为 C++，故 census 全零属预期（**被阻断项，未虚报**）。C++ 侧信任边界由本报告人工清单替代：跨进程 mailbox 字（§1.2）、`MailboxRunEntry` 无版本字段（worker_manager.h:189-194 注释自认需同构建对）、futex 字（mpi_group_mailbox.h:63）、comm_sim shm 原子、`validate_buffer_descriptor`/`entry_identity_matches` 为接收侧门卫。

### 2.3 design A — MPI group mailbox 批量任务 rendezvous（DESIGN_READY）

完整输入（工具入参，紧凑 JSON）：
```json
{"components":[{"name":"rank0_progress_thread","private_resources":["frame0","reply_slot0"],"shared_handles":["channel_batch","mailbox_lane","group_replies"]},{"name":"rank1_progress_thread","private_resources":["frame1","reply_slot1"],"shared_handles":["channel_batch","mailbox_lane","group_replies"]},{"name":"mpi_dispatcher_process","private_resources":["reply_payload0","reply_payload1"],"shared_handles":["channel_batch","mailbox_lane","group_replies"]}],
"invariants":[{"resource":"channel_batch","guard":"group_mu_","invariant":"batch active implies each rank registered at most one frame, group_arrived equals registered frames, and the leader is the caller making arrived equal world_size; the batch resets only after all arrived ranks departed","source_anchor":"src/common/hierarchical/remote_endpoint.cpp:985"},{"resource":"mailbox_lane","guard":"lane_mu_","invariant":"the request-state word is IDLE before a new request is published and at most one mailbox exchange is in flight","source_anchor":"src/common/hierarchical/remote_endpoint.cpp:836"},{"resource":"group_replies","guard":"group_mu_","invariant":"the leader publishes replies and error before group_done_; each rank extracts exactly its own reply slot once, and only after group_done_ is true","source_anchor":"src/common/hierarchical/remote_endpoint.cpp:1018"}],
"transfers":[{"resource":"frame0","sender":"rank0_progress_thread","receiver":"mpi_dispatcher_process","transfer_op":"arrival registers the rank frame under group_mu_; last arriver becomes leader, takes lane_mu_ and publishes the PER_RANK envelope","invariant":"one live owner per step","source_anchor":"src/common/hierarchical/remote_endpoint.cpp:1003"},{"resource":"frame1","sender":"rank1_progress_thread","receiver":"mpi_dispatcher_process","transfer_op":"(同 frame0)","invariant":"one live owner per step","source_anchor":"src/common/hierarchical/remote_endpoint.cpp:1003"},{"resource":"reply_payload0","sender":"mpi_dispatcher_process","receiver":"rank0_progress_thread","transfer_op":"leader deposits per-rank replies and group_done_ under group_mu_; each waiter extracts its own reply slot","invariant":"exactly one delivery per rank","source_anchor":"src/common/hierarchical/remote_endpoint.cpp:1070"},{"resource":"reply_payload1","sender":"mpi_dispatcher_process","receiver":"rank1_progress_thread","transfer_op":"(同 reply_payload0)","invariant":"exactly one delivery per rank","source_anchor":"src/common/hierarchical/remote_endpoint.cpp:1070"}]}
```
输出要点：`status=DESIGN_READY, gaps=[]`；7 项 obligations（3 invariant `invariant-after-each-transition` + 4 ownership `exactly-once-settlement`，oracle 均已返回）；`csl_skeleton.model` 给出 mutexes `{group_mu:[channel_batch,group_replies], lane_mu:[mailbox_lane]}`、两组 condition、queues=[frame0_q,frame1_q,reply_payload0_q,reply_payload1_q] 与三个 actor 的 malloc/enq/deq/free 骨架（authority=MODEL_ONLY）。
（前两次调用返回 CONTRACT_GAPS——receiver 未声明 shared handle / 资源重复转移 / 单资源双接收，按提示修正后达标，过程如实计入。）

### 2.4 design B — Scheduler 派发/完成回流/teardown（DESIGN_READY）

完整输入（紧凑 JSON）：
```json
{"components":[{"name":"orch_submit_thread","private_resources":["task_slot0"],"shared_handles":["ready_queue","run_state","stop_flag"]},{"name":"scheduler_thread","private_resources":["args_blob0"],"shared_handles":["ready_queue","completion_queue","run_state","mailbox_region","stop_flag"]},{"name":"chip_child_process","private_resources":["args_copy0","terminal_receipt0"],"shared_handles":["mailbox_region"]},{"name":"facade_teardown","private_resources":[],"shared_handles":["run_state","stop_flag"]}],
"invariants":[{"resource":"ready_queue","guard":"ready_queue_mu_","invariant":"each slot is enqueued exactly once per READY transition and every enqueued slot is dequeued exactly once","source_anchor":"src/common/hierarchical/types.cpp:155"},{"resource":"mailbox_region","guard":"mailbox_mu_","invariant":"each request frame and run entry holds at most one live publication identified by an odd entry generation, and a stale reference is refused","source_anchor":"src/common/hierarchical/worker_manager.cpp:1132"},{"resource":"completion_queue","guard":"completion_mu_","invariant":"each dispatched task produces exactly one terminal completion and each completion is drained exactly once","source_anchor":"src/common/hierarchical/scheduler.cpp:246"},{"resource":"run_state","guard":"run_completion_mu_","invariant":"the active-task and acceptance counts never underflow and the run retires only after every registered task ended","source_anchor":"src/common/hierarchical/orchestrator.cpp:821"},{"resource":"stop_flag","guard":"std::atomic acquire/release","invariant":"once stop is requested no new slot enters a worker and already-dispatched work drains to terminal before join","source_anchor":"src/common/hierarchical/scheduler.cpp:352"}],
"transfers":[{"resource":"task_slot0","sender":"orch_submit_thread","receiver":"scheduler_thread","transfer_op":"claim_for_dispatch CAS READY to RUNNING then pop the ready queue","invariant":"exactly one claimant owns the dispatch","source_anchor":"src/common/hierarchical/scheduler.cpp:531"},{"resource":"args_blob0","sender":"scheduler_thread","receiver":"chip_child_process","transfer_op":"submit_progress publishes a request frame under mailbox_mu_; the child copies the blob and echoes the frame generation","invariant":"one live publication per frame; the frame is reclaimed only on the matching generation echo","source_anchor":"src/common/hierarchical/worker_manager.cpp:1236"},{"resource":"terminal_receipt0","sender":"chip_child_process","receiver":"scheduler_thread","transfer_op":"the child publishes TASK_DONE or TASK_FAILED into the run entry; poll_progress delivers one WorkerCompletion and releases the entry","invariant":"exactly one terminal per dispatched task","source_anchor":"src/common/hierarchical/worker_manager.cpp:1540"},{"resource":"task_slot0","sender":"scheduler_thread","receiver":"orch_submit_thread","transfer_op":"on_consumed_cb after the last fanout reference release transfers the slot to ring release","invariant":"cleanup runs exactly once per slot via the COMPLETED/FAILED to CONSUMED CAS","source_anchor":"src/common/hierarchical/orchestrator.cpp:1793"}]}
```
输出要点：`status=DESIGN_READY, gaps=[]`；9 项 obligations（5 invariant + 4 ownership）；`csl_skeleton.model` 含 5 个互斥映射与四 actor 骨架。
**勘误**：初次提交时第 4 条 transfer 的 `source_anchor` 误填 `orchestrator.cpp:1`，正确锚点为 `orchestrator.cpp:1793`（`Orchestrator::on_consumed`，已在上文 JSON 中修正）。

### 2.5 check（6 个协议模型 + 2 个变异对照，全部真实执行，`require_settled:true, check_quiescence:true`）

| # | 覆盖场景 | 结论 | states | model_digest |
|---|---|---|---|---|
| A1 | 正常流：2-rank 批量 rendezvous + PER_RANK envelope + 逐 rank 应答 | NO_VIOLATION_IN_MODEL | 137 | `f4b2bce60939dfaa4cb1095d2c6415c99da9b5cf7841d7a4d9c4d175b064a81d` |
| A2 | fatal：dispatcher 缺席（exchange 失败）→ leader 以错误扇出、每 rank 恰收 1 个 error | NO_VIOLATION_IN_MODEL | 107 | `b76eafddbd1ade4de9ed5a311e9b0097dac6ff5308ea3665a5869ef89d61f105` |
| A3 | teardown/超时撤回与同槽迟到者交错（timer resolve 两 deadline，任一交错序撤回自身帧） | NO_VIOLATION_IN_MODEL | 168 | `180fd5742c82d931aeb3afe2c7c27896fcbc3d05b2b0f05de48a557068cff7ef` |
| B1 | 正常流 + 双任务在途交错：claim→帧发布→child 回 echo（帧先回收、任务仍在跑）→terminal→fanout 回流 | NO_VIOLATION_IN_MODEL | 165 | `f2324be0e575e9e2b49c5c9406bffc8e32086fdfd5cee6c005036093a63b49db` |
| B2 | fatal：child 死亡（resolve child_death）→ 父活性轮询合成毒化完成，恰一次 | NO_VIOLATION_IN_MODEL | 42 | `160d2faaded38139177fe67f8137249e90485dcffda055cbd7b60a1c937845e9` |
| B3 | teardown：`set stop_flag` 与在途 terminal 交错，join 不丢 drained | NO_VIOLATION_IN_MODEL | 204 | `1c2a0dfbf29822d5f02b2e972b4e8b308e80ab058508e6eadb48f0e5a7158dda` |
| A1-M | 变异：leader 不持 lane_mu 写 mailbox_lane | **MODEL_COUNTEREXAMPLE**「access to mailbox_lane requires lane_mu」（counterexample_kind=OPERATION） | 41 | `b78814b63f95e6a081668ade37225c488d9835b77eff9d6d41d567314cdad26b` |
| B1-M | 变异：sched 在 enq frame_q 后再 `write a0`（发布后改帧） | **MODEL_COUNTEREXAMPLE**「write requires exclusive ownership, current owner ('queue','frame_q')」 | 17 | `33d3ccf60f73fe7db5ab966ef9c9a47fd616f40654d350a8c0aa298f4c849f39` |

中间过程如实记录：A1 首版模型 leader 漏取第二个 reply → QUIESCENCE 反例（digest `2a09dee5…`，定位为**建模缺陷**而非代码缺陷）；A2 首版漏 free 两个 frame → EXIT_SETTLEMENT 反例（digest `e620d090…`，同样为建模缺陷，对应真实代码中 run_exchange 异常展开 RAII 释放帧）。修正后如上表。变异对照证明模型具备检出能力（非空转）。

代表性 model_json（A1，其余 5 个模型结构同族，完整 JSON 已随工具调用存档于本对话）：
```json
{"schema_version":"1.0","mutexes":{"group_mu":["channel_batch","group_replies"],"lane_mu":["mailbox_lane"]},"conditions":{"batch_cv":{"mutex":"group_mu","predicate":"channel_batch","spurious":false,"notify_requires_lock":true},"done_cv":{"mutex":"group_mu","predicate":"group_replies","spurious":false,"notify_requires_lock":true}},"queues":["batch_q0","batch_q1","reply0_q","reply1_q","mbx_req_q","mbx_rep_q"],"require_settled":true,"check_quiescence":true,"actors":{"rank0_waiter":[["malloc","f0"],["lock","group_mu"],["enq","batch_q0","f0"],["set","channel_batch",true],["notify_all","batch_cv"],["unlock","group_mu"],["lock","group_mu"],["wait_until","done_cv"],["assert","group_replies",true],["deq","reply0_q","r0"],["unlock","group_mu"],["free","r0"]],"rank1_leader":[["malloc","f1"],["lock","group_mu"],["enq","batch_q1","f1"],["wait_until","batch_cv"],["deq","batch_q0","e0"],["deq","batch_q1","e1"],["unlock","group_mu"],["lock","lane_mu"],["write","mailbox_lane"],["enq","mbx_req_q","e0"],["enq","mbx_req_q","e1"],["deq","mbx_rep_q","d0"],["deq","mbx_rep_q","d1"],["unlock","lane_mu"],["lock","group_mu"],["enq","reply0_q","d0"],["enq","reply1_q","d1"],["set","group_replies",true],["notify_all","done_cv"],["unlock","group_mu"],["lock","group_mu"],["deq","reply1_q","r1"],["unlock","group_mu"],["free","r1"]],"mpi_dispatcher_process":[["deq","mbx_req_q","env0"],["deq","mbx_req_q","env1"],["free","env0"],["free","env1"],["malloc","d0p"],["malloc","d1p"],["enq","mbx_rep_q","d0p"],["enq","mbx_rep_q","d1p"]]}}
```
模型抽象声明（结论适用边界）：(1) child/dispatcher 对 mailbox 字的跨进程访问抽象为队列交接，父侧 lane_mu/mailbox_mu 串行被显式建模；(2) `exchange_group_task` 的角色（leader=最后到达者）按固定角色建模，交错探索覆盖到达次序与唤醒前后窗口；(3) claim 类 CAS（`claim_for_dispatch`/`claim_task_failure`/`try_mark_ready`/on_consumed 的 COMPLETED→CONSUMED）在模型中以互斥+单线程表达，其恰好一次语义由人工调用链复核背书（§3）。

## 3. 候选 bug（沿完整调用链复核可达性后定级）

| # | 位置（调用链 file:line） | 触发条件 | 严重程度 | 复核结论与修复建议 |
|---|---|---|---|---|
| B1 | **detached DNS 线程泄漏**：worker.cpp:177(add_remote_l3_socket) → remote_endpoint.cpp:391→259(connect_tcp_socket) → :137-164 `resolve_tcp_addresses_with_timeout` → **:148 `.detach()`** | attach 时限内在 getaddrinfo 超时 → 抛出而 detached 线程继续存活；反复 attach 失败累积线程 | **低**（资源泄漏/进程退出卫生；线程只触自身 promise，无 UAF） | 可达（attach 超时路径）。建议：保留 joinable 句柄由 transport 析构回收，或改 `getaddrinfo_a`/线程池；至少在 detach 前记录告警 |
| B2 | **控制命令默认无限期 + 持 mailbox_mu_ 阻塞拖住整个调度循环**：worker.h:139-141(control_alloc_domain) → worker_manager.cpp:2489-2493 → :1863-1905 `run_control_command/wait_control_done`（timeout=-1 → deadline=max，自旋持 mailbox_mu_）↔ scheduler.cpp:306+worker_manager.cpp:1132 `submit_progress` 争同一 mailbox_mu_（注释自认 :1119-1131） | 参与方缺席的域分配 collective：child 活着但 file barrier 等待（comm_sim 有界 SIM_COMM_TIMEOUT_SECONDS；onboard HCCL 路径未在本范围核实），期间该 endpoint 的一切 dispatch/poll 停摆，loop_mu_ 被占 | **中低**（可用性/队头阻塞，非死锁：child 死亡 10ms 内被 wait_control_done 存活检查发现并毒化） | 可达。建议：给控制面默认有界 timeout；或将控制命令移出 mailbox_mu_（独立控制道）；调度侧对 `progress_command_active_` 走非阻塞重试 |
| B3 | **MPI group rendezvous 超时造成远端孤儿执行**：remote_endpoint.cpp:1032-1060（waiter 超时 ++group_departed_ 并抛出）+ :1013-1029（leader 仍发布含该 rank 帧的 PER_RANK envelope）；且 `RemoteL3Endpoint` **未覆写** `request_peer_cancel`（remote_endpoint.h:199-266，基类默认 no-op，worker_manager.h:579） | 某 rank 的 exchange 在 leader 运行中自行超时，其余 rank 正常成批 → 远端执行了 L4 已判失败的成员 | **低**（浪费远端算力、应答被丢弃；代码注释 :970-973 自认此取舍） | 可达且为既定取舍。建议：为 Remote 端点实现 `request_peer_cancel`（向 dispatcher 发 CONTROL/abort），至少在文档标注 |
| B4 | **close() 对 MPI-group 端点的 teardown 最长阻塞 runtime_timeout_s**：worker.cpp:307-314 → worker_manager.cpp:1745-1757(stop→clear) → remote_endpoint.cpp:1103-1110(~MpiGroupMailboxTransport: set progress_stop_ 后 join progress_thread_) | 停机时有 group 批在途：parked progress 线程须等自身 rendezvous/exchange deadline 才退出 | **低**（停机延迟，非死锁） | 可达。建议：stop 时对 channel 调 `mark_terminal`+wake（remote_endpoint.cpp:785-793 已有该机制）让 parked 交换快速失败 |
| B5 | `Scheduler::worker_done` 对 `ring->slot_state()` 无空检查解引用：scheduler.cpp:148 ← worker_manager.cpp:1041(on_complete_) ← worker.cpp:237 | 端点为不存在的 slot 报 completion | **不列为 bug**（防御缺口，沿链不可达）：所有 worker_done 均在 scheduler 线程 loop_mu_ 内发生，slot_states_ 仅在 reset_to_empty（需各 ring 排空+压实持 loop_mu_，orchestrator.cpp:696-717）时清除，且 EntryRecord 身份校验/Remote pending 绑定排除外来 slot。建议仍加空检查（一行防御） |
| B6 | `Orchestrator::alloc` 的 BUILDING→COMPLETED 窗口理论上可被 `Scheduler::poison_task` 抢占后覆盖：orchestrator.cpp:1044(store BUILDING)→1101(store COMPLETED)；poison_task 走 scheduler.cpp:422-455+types.cpp:69-97 | alloc 槽进入某失败 producer 的 fanout_consumers | **不可达**：alloc 槽仅在 alloc 返回后的后续 submit 的 infer_deps（orchestrator.cpp:1294）才进入任何 fanout 列表；cancel_unstarted_run 仅在 submission 关闭后由单一构建线程调用。列为已复核 |
| — | 锁序复核（未发现反序）：`runs_mu_→run.completion_mu`（orchestrator.cpp:556/633/696-698）；`mailbox_mu_→progress_mu_`（worker_manager.cpp:1068-1069/1132-1133，wait_control_done 失败路径 :1885/:1898 同向）；`admission_mu_→lane_mu_→{mailbox_mu_→progress_mu_}` 单向；policy 回调在 request_observation 中**先解锁**（:1361-1367）。`MpiGroupMailboxTransport::pending_` 无锁访问（remote_endpoint.cpp:1112-1130/1219-1230）均在 command_mu_ 内或 scheduler join 之后 — 成立但脆弱，建议加注释断言 | — | — | 复核通过 |

未被模型覆盖、仅人工复核的协议点：`try_mark_ready`/`claim_task_failure` 的 CAS-重试环（types.cpp:61-97，与 submit 发布 :1324-1355 在同锁下配对，无双半可见）；worker_done 的 group 聚合去重（scheduler.cpp:170-239，终态成员重复到达被丢弃）；`preserve_terminal_results_on_exit_`（worker_manager.cpp:1446-1555，先确认死亡再读终态字，避免双完成）——B2 变体（child 先发真实 terminal 再死）因模型语言无分支，以两条独立场景人工复核替代。

## 4. 供 Rocq 精化的协议 manifest 素材

> 用途：编写 `fm-witness-refinement.json` 后走 refactor_prove；以下为 High/Low 观察谓词、不变式与所有权转移的素材（锚点均为本 HEAD 真实行）。

### 4.1 协议 A：MPI group mailbox 批量任务（world_size = N）

- **High 观察事件**：`Submit(slot, r, frame)` @remote_endpoint.cpp:1003；`Leader(slot)` @:1005-1010；`EnvelopePublished(slot, seq)` @:1015-1017（lane_mu_ 下）；`ReplyDelivered(slot, r, payload)` @:1070；`ErrorDelivered(slot, r)` @:1062-1083；`BatchReset(slot)` @:1074-1081；`TimeoutWithdraw(slot, r)` @:1036-1059。
- **High 谓词 P_group**：∀slot：每个到达 rank 恰好一次获得 {ReplyDelivered ∨ ErrorDelivered}；`EnvelopePublished(slot,·)` 至多一次且蕴含 Leader(slot)；`BatchReset` 仅在 departed=N 或（无 leader 且 arrived 归零）后发生；不同 slot 的批量互不传递帧（`group_task_slot_` 身份，:979-995）。
- **Low 状态机**：`group_{active,done,leader_running,task_slot,arrived,departed}` + `group_frames_[N]/group_replies_[N]/group_error_`（remote_endpoint.h:126-134）+ mailbox 字 `GROUP_STATE/REQUEST_STATE/SEQUENCE_ID`（mpi_group_mailbox.h:42-46；store/load acquire/release :745-753）。
- **Low 不变式**：I1 批量唯一性（group_mu_ 下 arrived = #{非空 frames[r]}∧|frames[r]|≤1）；I2 请求道串行（lane_mu_ 全程持有 run_exchange → REQUEST_STATE 转移 IDLE→READY→{DONE|FAILED|SHUTDOWN_DONE}→IDLE 全序；GROUP_STATE 单调 READY→TERMINAL :785-793）；I3 恰一次结算（每 rank 恰取 replies[r] 一次，last-departed 才复位）。
- **精化承担的开放假设**：futex wake/wait（mpi_group_mailbox.h:63-105，无 PRIVATE_FLAG、双方可伪唤醒须重读字）；mpirun dispatcher（Python，范围外）遵守请求字协议；`runtime_timeout_s` 为有限上界；调度线程是唯一发布驱动（can_dispatch/can_stage 前置，worker_manager.cpp:745-784）。
- **所有权转移链**：frame_r: rank线程→(group_mu)batch→leader envelope→dispatcher；reply_r: dispatcher→(lane_mu)leader→(group_mu)replies 表→rank 线程；error: leader→各 rank（批量扇出）。每链恰一 live owner（对应 design A 4 项 exactly-once obligations）。

### 4.2 协议 B：调度器派发/完成回流/teardown

- **High 观察事件**：`Submit(slot)`（orchestrator.cpp:1400-1402）；`Claim(slot)`（scheduler.cpp:531-536 CAS READY→RUNNING）；`Publish(dispatch_id, entry_gen, frame_gen)`（worker_manager.cpp:1173-1236）；`EchoConsumed(frame_gen)`（:494，level 非 pulse）；`Accepted(dispatch_id)`（:1470-1479）；`Ended(dispatch_id)`（:1521-1538）；`Terminal(dispatch_id, outcome)`（:1540-1550 → release_entry_locked :1576-1592 偶代发布）；`Consumed(slot)`（orchestrator.cpp:1793-1810 CAS）；`StopRequested()`（scheduler.cpp:125-133）/`Drained()`（:352-366）。
- **High 谓词 P_dispatch**：每个 Claim 出恰一个 Terminal（worker_done 聚合后每 slot 恰一终态入 completion 队列，scheduler.cpp:246-250/375-420）；entry 代际奇占用/偶空闲，陈旧引用被 `entry_identity_matches` 拒绝（worker_manager.cpp:1239-1250）；`Consumed` 恰一次（COMPLETED/FAILED→CONSUMED CAS）；StopRequested 后无新 Publish，已 Publish 的仍 Terminal 后 Drained（B3 模型验证）。
- **Low 状态机**：`WorkerThread::LaneState`（active+staged，worker_manager.h:1046-1088）；`LocalMailboxEndpoint::EntryRecord/RequestFrameRecord`（:788-826）；跨进程 `MailboxRunEntry.state` 字（MailboxState 枚举 worker_manager.h:64-87，双方各自单写者：parent 仅 FRAME_STAGED→ACTIVATE CAS :1252-1268）。
- **精化承担的开放假设**：child 是同构建（MailboxRunEntry 无版本字段，worker_manager.h:189-194 自认约束）；mailbox 字原子序（aarch64 ldar/stlr / x86 fence，worker_manager.cpp:379-414）；`kChildLivenessPollPeriod=10ms`（:116）死亡检测上界；单调度线程为唯一 dispatch/progress 驱动。
- **所有权转移链**：task_slot: orch→(ready queue)→sched→(on_consumed 回流)→orch/ring release；args_blob: sched→(mailbox_mu_ 发布+代际)→child（echo 回收帧）；terminal_receipt: child→(状态字+身份)→sched（entry 释放偶代）；stop_flag: facade→sched（原子 release/acquire，drain-before-join）。

### 4.3 建议的 manifest 骨架（供后续填写）

`{ "property": "exactly-once settlement per group task and per dispatch", "high_events": [§4.1/§4.2 观察事件表], "invariants": [I1..I3, P_dispatch 各条], "transfers": [两协议链], "open_assumptions": [futex 语义, dispatcher 协议遵守, 同构建对, 单驱动线程], "source_anchors": {按上文 file:line} }`；L4 证明路线需先在仓库根放置 `fm-witness-refinement.json`（见 §2.1 preflight 的 BLOCKED_INPUT）。

## 5. 已跑 vs 被阻断（如实区分）

**已真跑**：preflight×2、proof_audit×2、design×2（含失败迭代各 2 次 CONTRACT_GAPS）、check×8（6 模型 + 2 变异；另 2 次中间反例因建模缺陷修正）。全部 model_digest 见 §2.5。
**被阻断**：(1) proof_audit 对 C++ 范围 `NO_RUST_SOURCES`，census 全零（预期，未虚报）；(2) L4 Rocq 证明（refactor_prove）未运行——工作区无 refinement manifest（preflight BLOCKED_INPUT）；(3) `reservation_compare/refactor_*` 未运行（无证据包/无目标替换需求）；(4) `review_fifo/review_wait_budget/review_ts_async/review_go_subtests` 不适用（Python/TS/Go 专用）；本仓库 C++ 由 design/check + 人工链复核覆盖。
**模型结论适用边界**：MODEL_ONLY/DECLARED_CONTRACT_ONLY，implementation_mapping=NOT_VALIDATED——模型验证的是协议形状（锁纪律、恰一次结算、teardown 排空、无丢失唤醒），非代码逐行等价；代码级缺陷判定均以人工调用链复核（§3）为准。
