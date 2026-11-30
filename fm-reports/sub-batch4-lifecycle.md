# fm-witness L4 并发分析报告 — 批次四：hierarchical/worker 未覆盖控制协议（生命周期控制面）

- 仓库：/Users/ming/Downloads/simpler，分支 `common-verus-l4`，HEAD `ca9ae232ffa52c5bf80eaca0c1f9a63eda5f3fd4`（ca9ae232f；前两份报告基线为 fab72f300，本文锚点均为本 HEAD 亲读行号）。
- 范围：B2 scheduler 控制路径（LocalMailboxEndpoint 控制命令状态机：run_control_command/wait_control_done/require_control_admission/poison_progress/mailbox_control_timed_out_ 毒化决策链）、MpiGroupMailboxChannel 批 rendezvous（arrived/departed/leader 选举/超时撤回/run_exchange 决策）、Ring（HeapRing alloc 背压 + Ring::slots_mu_ 的 alloc Phase2/release/reset_to_empty 决策）。已完成 Verus 化的五组件（ThreadCompletionGate、CreditCallGate、AICoreCompletionMailbox、fatal latch、RetainedSchedulerStorage，见 src/common/verified/ 与 issue.md §5）不在本轮重验。
- 方法：代码精读（每判定点 file:line）+ **真跑 fm-witness 工具**（preflight×2、proof_audit×2、design×3 含 4 次 CONTRACT_GAPS 迭代、check 有效执行 13 次：4 控制模型 + 1 STATE_LIMIT + 4 变异体/性质反例 + 4 建模迭代反例）。已跑/被阻断如实分档见 §6。

## 1. 核心协议拓扑与风险排序清单（本批判定点全部 file:line）

风险排序沿用 fm-reports 两份子任务报告：**B2 控制路径（队头阻塞已确认）→ mpi_group_mailbox（超时撤回/孤儿执行）→ ring（背压/reset fail-closed）**。

### 1.1 B2 完整状态机：控制命令生命周期 IDLE→CONTROL_REQUEST→CONTROL_DONE→IDLE

| 步 | 判定点 | 锚点 | 语义 |
|---|---|---|---|
| S0 | `control_*` 取 `mailbox_mu_`（lock_guard） | worker_manager.cpp:1917/:2203 等 | 控制面与 `submit_progress`（:1132）争同一 mutex——B2 根源 |
| S1 | `require_control_admission(retiring)` 毒化门 | :1856-1861 | `timed_out && (!retiring \|\| state!=IDLE \|\| pending_payload_)` → throw "only reconciled cleanup is admitted" |
| S2 | 清 OFF_ERROR/ERROR_MSG | :1866-1867 | err 残留防跨命令污染 |
| S3 | `write_mailbox_state(CONTROL_REQUEST)` | :1868 | 父侧唯一 REQUEST 写者 |
| S4 | `wait_control_done` 自旋循环 `read_mailbox_state()!=CONTROL_DONE` | :1880 | **持 mailbox_mu 自旋**（无 cv；steady_clock 轮询） |
| S5a | deadline 判定 `now>=deadline` | :1873-1877/:1882 | timeout_s<0 → deadline=max（默认无限期，B2）；到点 → **S5a'** |
| S5a' | 超时毒化：`mailbox_control_timed_out_.store(true,release)` → 取 `progress_mu_` → `poison_progress` → throw | :1883-1888 | 状态字滞留非 IDLE；锁序 mailbox_mu→progress_mu |
| S5b | 10ms liveness `check_child_death`（waitpid WNOHANG，child_mu_ 下）| :1879/:1890-1892, :350-362 | 死亡 → **S5b'** |
| S5b' | 同置 timed_out + poison + throw（注释自认 :1894-1896"admitting one would restore the hang"）| :1897-1903 | 同上 |
| S6 | CONTROL_DONE 后读 err | :1906-1908 | err 先于 DONE 由 child 写好（协议契约 worker_manager.h:89-105）|
| S7a | err≠0 → `write_mailbox_state(IDLE)` → throw（可重试，不毒化）| :1910-1911 | |
| S7b | err==0 → `write_mailbox_state(IDLE)` → 返回 | :1913 | **父侧唯一 IDLE 写回点** |
| S8 | 毒化传播：`poll_progress_locked` 读 timed_out（acquire，progress_mu 下）→ `poison_progress("unresolved timed-out control command")` | :1423-1425 | 升级为端点毒化 → `poisoned_completion` 合成 ENDPOINT_FAILURE（:1437-1459，exit 后保留真实终态 :1446-1455）|
| S9 | 毒化后排空闸：`poisoned_progress_quiesced`（重复 SHUTDOWN 理由 :1278-1281；child 死或全 entry 终态）| :1277-1290 | |
| S10 | retiring cleanup 入口：control_free(-1.0,true) :2157-2162、control_unregister(-1.0,true) :2017-2022、control_payload retiring retry :2101-2106 | :2159/:2019/:2103 | 经 S1 门，要求 IDLE |
| S11 | 唯一 reconcile 通道：`check_control_payload_retired`（close :2528-2530）——child 死 → drop record；state==CONTROL_DONE → `wait_control_done(0)` 消费 DONE 并写回 IDLE；否则 throw "retry close" | :2137-2155 | **仅 pending_payload_ 存在时可把滞留 DONE reconcile 回 IDLE** |
| S12 | `mailbox_control_timed_out_` 清除点：**无**（全仓库仅 :748 定义、:1883/:1897 置 true、:1423/:1857 读）| :748 | 单向毒化格 |

锁序复核（本批新增确认）：control_*（mailbox_mu 单锁）→ wait_control_done 毒化路径 mailbox_mu→progress_mu（:1885/:1898）与 submit_progress :1132-1133 同向；无反序。

### 1.2 MpiGroupMailboxChannel 批 rendezvous 判定点

| 判定 | 锚点 | 语义 |
|---|---|---|
| 非满员退化 | remote_endpoint.cpp:960-964 | group_size!=world_size_ → 逐 rank exchange |
| 等前批 slot | :979-984 | `active_ && slot!=task_slot` → wait_until deadline → 超时 throw |
| 批开启重置 6 字段 | :985-995 | active/done/leader_running/task_slot/arrived/departed/frames/replies/error |
| already-dispatched 防御 | :996-998 | frames.size()!=world_size（已被 leader move）→ throw |
| duplicate rank 防御 | :1000-1002 | rank 帧非空 → throw |
| leader 选举 | :1004-1010 | ++arrived==world_size_ → 恰一末者 move 帧表 |
| leader 发布（**嵌套锁序 lane_mu→group_mu**）| :1013-1027 | run_exchange（:1015 lane_mu，内部 futex 字协议 mpi_group_mailbox.h:39-105）→ group_mu 下 replies/error+done_=true；异常扇出 group_error_ |
| 锁外 notify | :1028 | cv 语义合法（waiter 锁内重查，:1033-1034 注释）|
| 超时撤回三分支 | :1034-1059 | 锁内重查 done_：!leader_running_ → 撤帧 --arrived，归零则重置批；leader 运行中 → ++departed，==world_size 则重置；notify 后 throw |
| reply 取槽/计数校验 | :1062-1071 | size!=world_size → mismatch error |
| 正常 ++departed/最后重置 | :1073-1081 | 恰一最后离开者清 5 字段并 notify |
| 调用方 | :1131-1217 | 每 transport 单 progress 线程单在途请求；超时即置失败无同 slot 重试（N2 前提）|

### 1.3 Ring（HeapRing×4 背压 + slots_mu_ 注册表）

| 判定 | 锚点 | 语义 |
|---|---|---|
| ring 选取/容量上限 | ring.cpp:141-149 | ring_idx_for_scope；aligned>size throw |
| Phase1 背压循环 | :161-187 | ring.mu 下：shutdown→INVALID(:165)；aligned==0 直通(:168)；try_bump(:173)；满 → cv.wait_until(:178) 超时再查 shutdown→throw(:179-185) |
| wrap 歧义防御 | :348-381 | `tail > aligned`(:365)/`tail-top > aligned`(:375) 严格不等保 top==tail 无歧义 |
| **锁内捕获 FIFO 序** | :189-193 | released.push_back(0)+slot_heap_end 在释放 ring.mu 前——同 ring alloc 严格有序 |
| Phase2（slots_mu_，不嵌套）| :196-208 | next_task_id_++ + emplace；注释自认与 reset 的锁序互避 |
| release 幂等 | :216-237 | slots_mu 读索引 → ring.mu 下 released[idx]!=0 静默跳过 → set 1 → advance → **锁外 notify_all**(:236) |
| FIFO 前缀推进 | :384-394 | last_alive 只越过 released==1 前缀，tail=slot_heap_end |
| reset 检查-rewind 两遍锁 | :253-283 | slots_mu→逐 ring.mu（嵌套）；:261 last_alive!=released.size() → **fail-closed logic_error**；前置 active_count()==0（orchestrator.cpp:699，quiescent+压实路径）|
| active_count 两段读偏差 | :289-307 | 监控口径自认偏差（N4 第一层防线之弱环，reset 检查为第二层）|
| shutdown 无锁 notify | :337-342 | 原子 release + 逐 ring notify（Worker::close worker.cpp:312 调用）|

## 2. 已真跑工具的证据记录

### 2.1 preflight（2 次，均真实执行）

| scope | 输出要点 |
|---|---|
| `simpler/src/common/hierarchical` | `detected.complete=true, entries_examined=23, toolchains=[], markers=[]`；L1-L3 NOT_ATTEMPTED；L4 `BLOCKED_INPUT, REFINEMENT_MANIFEST_REQUIRED, manifest=fm-witness-refinement.json` |
| `simpler/src/common/worker` | 同上，`entries_examined=24` |

→ 根 manifest（repo 根 fm-witness-refinement.json）当前仅覆盖 SimplerCompletionGate（issue.md §5 的 14 定理），不含本批协议 → L4 Rocq 路线仍被阻断；本报告 §5 交付三协议 manifest 素材。

### 2.2 proof_audit（2 次，均真实执行；C++ 范围如实 INCOMPLETE）

`hierarchical`：`status=INCOMPLETE, gaps=[NO_RUST_SOURCES], files_scanned=0`；`worker`：同上。释读：该审计器只扫 Verus/Rust 信任边界，本批范围为 C++（verified/*.rs 位于 src/common/verified/，不在上述 scope）→ census 全零属预期，C++ 侧信任边界由 §1 人工清单替代（跨进程 mailbox 字 worker_manager.h:89-105、futex 字 mpi_group_mailbox.h:63、跨 ISA mmap 语义 ring.h:24-30）。

### 2.3 design×3（全部 DESIGN_READY；CSL 迭代过程如实计入）

| 协议 | 迭代 | 输出 |
|---|---|---|
| D1 控制命令状态机 | 3 次 CONTRACT_GAPS（①guard 资源 mailbox_mu_guard/progress_mu_guard 缺不变式 → 补"锁纪律恢复"不变式；②转移资源 control_reply/retire_receipt 不在 sender private → 归 child_control_loop 独有；③双属主违反 CSL 分离 → 接收方改独立资源名）| **DESIGN_READY**，17 obligations（7 invariant/4 ownership exactly-once/5 interference resume）；csl_skeleton 7 mutex/4 queue/6 actor |
| D2 批 rendezvous | 首跑即过 | **DESIGN_READY**，15 obligations（5/5/5）；skeleton 3 mutex/5 queue/4 actor |
| D3 Ring | 1 次 CONTRACT_GAPS（reset_token 未在 sender private → 归 orchestrator_allocator）| **DESIGN_READY**，14 obligations（4 invariant/4 ownership/6 interference）；skeleton 3 mutex/4 queue/5 actor |

D1 关键 obligations（节选）：`mbox_state_word`（IDLE→REQUEST→DONE→IDLE；父写 REQUEST/IDLE、child 写 DONE、毒化后无门不放 REQUEST）、`timed_out_flag`（单调 false→true 无清除点；置位后仅 retiring∧IDLE∧¬pending 放行）、`pending_payload_record`（唯一 reconcile=同 sub_cmd 同 bytes 的 retiring 重试；仅 IDLE 或证明 child 退出后 drop）、`control_reply` transfer（恰一 IDLE 写回/完成命令）。
D2 关键：`batch_state`（每 rank 至多一帧/批；末到达者恰一 leader；仅在 arrived 归零或 departed==world_size 重置）、`mailbox_lane_word`（lane_mu 全程单在途）、超时撤回 boundary（唤醒后锁内重查 done_ 与 leader_running_ 再择撤回/计离）。
D3 关键：`ring_capacity`（背压离环仅经 bump 成功/shutdown/deadline；wrap 一字节保 top==tail 无歧义）、`released_fifo`（释放前捕获 FIFO 序、release 幂等、last_alive 只越前缀）、`drain_reset` boundary（unlock-relock：压实前置+逐 ring 重查 fail-closed）。

### 2.4 check（有效 13 次；每协议控制模型 NO_VIOLATION + 变异体反例验证判别力）

| # | 模型 | 场景 | 结果 | states | model_digest |
|---|---|---|---|---|---|
| M1a | 控制命令生命周期正常流（world_init/caller/child/scheduler_poll；IDLE 门、REQUEST→DONE→IDLE 恰一回写、双锁读交错）| B2 状态机主路径 | **NO_VIOLATION_IN_MODEL** | 427 | `022a4a93119ecf61cc2fe103f391b56b925ea1fde97e1a7debc0d9582cfe02c2` |
| M1-TOX | 毒化决策链性质模型：tox_commander 置 timed_out+毒化后 throw、child_late 迟到写 DONE 滞留、retire_nonpayload 期望性质断言"进门须 IDLE" | **反例=新候选 bug N1 可达性** | **MODEL_COUNTEREXAMPLE (OPERATION)**："word_idle False expected True"（20 states 即爆：毒化后 IDLE 永不恢复）| 20 | `61e74f57981729f7a0d7e468c15ed57c525c35035b8a6ac87a023d30f034e85f` |
| M1-MUT | 变异体：毒化门移除（caller 无 assert timed_out；child 已死不响应）| 门必要性 | **MODEL_COUNTEREXAMPLE (QUIESCENCE)**：mut_caller 死等 done_cv——"admitting one would restore the hang" 的机械复现 | 119 | `e6ac8f4e65ddc565665878b894eb7f28d67ae937f9f3fb320a60eed6addcbd0d` |
| M2a | 批 rendezvous 正常流（r0/r1=leader/dispatcher；arrived 选举=await 末到点、嵌套锁序 lane_mu→group_mu、帧→envelope→replies 交接、最后离开者重置）| 主路径 | **NO_VIOLATION_IN_MODEL** | 206 | `5d5daf22560661f3dca8945ae39c02507f579f979ff6ba5a083a64cad682336d` |
| M2b | leader 运行中 r0 超时（++departed 分支，不撤帧）+ leader 迟到发布窗口（r0 已 throw，其 reply 槽滞留）→ 最后离开者 reset 回收残留槽 | 任务点名"超时撤回后的 leader 发布窗口" | **NO_VIOLATION_IN_MODEL** | 367 | `b416d10a8c74b5d9ac58076d0df1344577756e5c0ad2f949e4804f9ff58333d5` |
| M2-MUT | 变异体：超时撤回跳过 :1035 leader_running 检查（直接 deq 撤帧）| 撤回判定必要性 | **MODEL_COUNTEREXAMPLE (QUIESCENCE)**：撤回与 leader 的帧 move 竞争同一帧 → leader deq 空卡死、整批楔死 | 142 | `c8ebe07679797d31a90d76a26e5dcdb7748c112d3e71e7d1fe1bff8689275b6e` |
| M3a | Ring 背压/通知/reset 控制模型（容量 1 抽象；alloc_first 占槽→releaser 释放+锁外 notify→alloc_blocked 醒后断言 space_free；drain_reset 两遍锁+fail-closed 断言）| 主路径 | **NO_VIOLATION_IN_MODEL** | 438 | `65ca58282cfd8ebc7516ea2e872074be7192f0c79a76c0b7be9c9354cd5ba79e` |
| M3-MUT | 变异体：release 丢失锁外 notify（:236 移除）| 通知协议必要性 | **MODEL_COUNTEREXAMPLE (QUIESCENCE)**：alloc_blocked 永卡 wait_until（真实由 ALLOC_TIMEOUT_MS=10s 兜底）| 398 | `53a6e46e83f6d0dc3e5e47ff9d75e4c909f57ff6c30a4aa9125479031909e7da` |

如实记录的过程项（不计入成果、不隐藏）：①M1 双 caller 版 STATE_LIMIT_REACHED（4096=工具上限、deferred_edges=57，精简为单 caller 后闭合——控制模型 427 states）；②4 次建模迭代反例（M1 v3"第二 caller 在命令在途进入"→补 IDLE 门谓词 word_idle；M2a v1"leader 持锁 await depart_r0 死锁"→await 移至无锁区；M3a v1/v2"releaser 释放未分配槽/容量谓词抢先"→slot_allocated/first_done 时序点）——均定位为**建模缺陷**而非代码缺陷，修正后如上表；③6 次调用因模型语言规则被解析器拒（set 须为谓词、write 单参数、resolve 须有 await 方），属工具学习成本。

代表性 model_json（M1a，B2 控制路径核心；其余 7 个结构同族，随工具调用存档于本对话）：
```json
{"schema_version":"1.0","require_settled":true,"check_quiescence":true,
 "mutexes":{"mailbox_mu":["word_idle","req_out","done_out","timed_out","pending_payload","control_err"],
            "progress_mu":["endpoint_poisoned"]},
 "conditions":{"idle_cv":{"mutex":"mailbox_mu","predicate":"word_idle","spurious":true,"notify_requires_lock":false},
  "done_cv":{"mutex":"mailbox_mu","predicate":"done_out","spurious":true,"notify_requires_lock":false},
  "req_cv":{"mutex":"mailbox_mu","predicate":"req_out","spurious":true,"notify_requires_lock":false},
  "tox_gate_cv":{"mutex":"mailbox_mu","predicate":"timed_out","spurious":true,"notify_requires_lock":false}},
 "queues":[],"actors":{
  "world_init":[["lock","mailbox_mu"],["set","word_idle",true],["notify_all","idle_cv"],["unlock","mailbox_mu"]],
  "caller_nonretiring":[["lock","mailbox_mu"],["wait_until","idle_cv"],["assert","timed_out",false],
   ["write","control_err"],["set","word_idle",false],["set","req_out",true],["resolve","cmd_go_a"],
   ["unlock","mailbox_mu"],["lock","mailbox_mu"],["wait_until","done_cv"],["assert","done_out",true],
   ["read","control_err"],["set","done_out",false],["set","word_idle",true],["notify_all","idle_cv"],
   ["unlock","mailbox_mu"]],
  "child_a":[["await","cmd_go_a"],["lock","mailbox_mu"],["assert","req_out",true],
   ["set","req_out",false],["set","done_out",true],["notify_all","done_cv"],["unlock","mailbox_mu"]],
  "scheduler_poll":[["lock","mailbox_mu"],["read","timed_out"],["read","req_out"],["unlock","mailbox_mu"],
   ["lock","progress_mu"],["read","endpoint_poisoned"],["unlock","progress_mu"]]}}
```
建模抽象声明（结论适用边界）：(1) 跨进程 mailbox/group 状态字的 acquire/release 原子协议抽象为模型单一互斥（真实无 mailbox_mu 参与 child 侧写；开放假设见 §5）；(2) **B2 的"持 mailbox_mu 自旋等待"（wait_control_done 无 cv）不可用 CSL wait 族表达**（wait_until/wait/wait_if_false 均在等待时释放锁）——控制模型将等待抽象为条件等待，**丢失的恰是 B2 的队头阻塞语义**（锁占用时长），该项由代码注释自认（worker_manager.cpp:1119-1131）+ issue.md B2 确认承载，模型只负责状态机决策正确性；(3) 数值计数（arrived/departed==world_size、last_alive==released.size()、top-tail 容量窗）以谓词+点信号+固定对称代表表达（leader=末到达者固定 r1；最后离开者固定其一），序的对称部分声明为同构；(4) steady_clock deadline（runtime_timeout_s/ALLOC_TIMEOUT_MS）以 timer actor resolve 表达，超时上界为开放假设；(5) `notify_requires_lock:false`+`spurious:true` 表达锁外 notify 与伪唤醒重查纪律（group :1028/:1057-1058、ring :236/:340）。

## 3. 每协议 Verus 决策核心分解建议（与 src/common/verified/ 四组件同构分档）

分档模式（照 issue.md §5 既有先例）：**决策核心 `*_core.rs`**（verus --no-cheating 纯函数 + ensures，C++ 判定点逐一转发）+ **FFI 薄壳 `*_ffi.rs`**（无假设 spec）+ **C++ 物理层原样**（锁/cv/原子的内存序与调用点零改动）+ **Rocq High/Low 精化 + 提取 oracle**（承载 Verus 单原子不变式块表达不了的性质）+ **smoke 并发测试**（判别力对照本报告反例 digest）。

### P1 control_command_core.rs（LocalMailboxEndpoint 控制命令状态机）
- **可 Verus 化判定**（纯函数）：`admission_gate_decide(timed_out, retiring, state, pending)→Admit|Refuse`（:1857-1860 三值门）；`wait_loop_decide(state, deadline_fired, child_dead)→Continue|TimeoutPoison|DeathPoison|Consume`（:1880-1904 决策表）；`done_dispose(err)→Ok|Throw`（:1908-1913）；`payload_reconcile_decide(pending, retiring, same_cmd, same_bytes, state, child_dead)→ReuseStaging|Refuse|Consume|RetryClose`（:2101-2154 五路）；`poison_idempotent(first)→writes_poison`（:1272-1274）。判定纯度均满足（输入=快照+布尔，输出=枚举）。
- **物理层保留 C++**：mailbox_mu/progress_mu 双锁与锁序、跨进程 `__atomic` 状态字内存序（store_entry/write_mailbox_state）、steady_clock 自旋（无 cv——B2 的物理层）、waitpid/PosixShmHolder。
- **Rocq High 承载**：控制字生命周期恰一回环（DONE 消费恰随一次 IDLE 写回）、timed_out 单调格、**"reconcile 通道可达性"决策性质**（N1：timed_out ⟹ 非 payload 通道的 IDLE 前置永不恢复，除非 pending_payload_ reconcile——正是 M1-TOX 反例的性质化）。

### P2 group_mailbox_core.rs（MpiGroupMailboxChannel）
- **可 Verus 化判定**：`batch_join_decide(active, slot_eq, frames_size, rank_empty)→WaitPrior|OpenBatch|Register|RefuseDup|RefuseDispatched`（:979-1002）；`leader_elect(arrived_next, world_size)→is_leader`（:1004-1005，**nat 恰等比较，与已验证 ThreadCompletionGate 的末者选举同型**）；`timeout_branch_decide(done, leader_running)→ExitLoop|WithdrawFrame|CountDeparted`（:1034-1049 三分）；`batch_reset_decide(arrived_zero, departed_eq_world)→Reset`（:1041/:1049/:1074——spec 建议用"每物理 rank 每槽至多一次到达/离开"不变式而非裸 == 恰等，见 N2）；`reply_pick(replies_size, world_size, target_rank)→Slot|Mismatch`（:1065-1070）。
- **物理层保留**：group_mu_/lane_mu_/group_cv_（wait_until+锁外 notify_all）、run_exchange 的跨进程 futex 请求字协议（mpi_group_mailbox.h:63-105）、嵌套锁序 lane_mu→group_mu（:1015-1018 程序序）。
- **Rocq High 承载**：每 rank 恰一 {Reply∨Error} 结算、Envelope 恰一且蕴含 Leader、BatchReset 恰一（前报告 §4.1 已列，本批补三分超时决策与计数恰一不变式）。

### P3 ring_alloc_core.rs（Ring/HeapRing）
- **可 Verus 化判定**：`bump_decide(top, tail, size, aligned)→BumpForward|BumpWrap|Full`（:348-381 三路窗判定，wrap 严格不等——**nat 域天然可证**）；`space_wait_decide(bump_ok, shutdown, deadline_fired)→Break|Wait|ShutdownSentinel|TimeoutThrow`（:164-186）；`release_decide(released_flag, in_range)→Mark|IdempotentSkip`（:231-233）；`advance_step(released_vec, last_alive)→(new_last_alive, new_tail)`（:384-394 前缀推进——**循环不变式可证单调性**）；`reset_check(last_alive, released_len)→Rewind|FailClosed`（:261）。
- **物理层保留**：HeapRing mu/cv（wait_until+锁外 notify）、slots_mu_、shutdown_ 原子 release/acquire+无锁 notify、mmap(MAP_SHARED) 跨 fork 继承、两阶段 alloc 的**锁不嵌套程序序**（Phase1 ring.mu→Phase2 slots_mu_——锁纪律本身保留 C++）。
- **Rocq High 承载**：FIFO 背压（release 乱序时 tail 只越连续前缀；空间复用安全=复用槽必在 last_alive 之前）、reset fail-closed（live 槽 ⟹ 不 rewind）、release 恰一有效（幂等）。

## 4. 新候选 bug 沿完整调用链复核（不可达如实标注）

> 复核方法同前两报告：沿调用链追到入口线程与生命周期窗口。本批新候选 2 条（N1 决策缺陷、N2 条件性），reviewed-safe 3 条。

| # | 描述（调用链 file:line） | 严重 | 可达性复核 | 修复建议 | 机械证据 |
|---|---|---|---|---|---|
| **N1** | **毒化后"仅放行 reconciled cleanup"的 reconcile 通道对非 payload 命令不可达**：`mailbox_control_timed_out_` 置位（wait_control_done 超时 :1883 或 child 死亡 :1897）⟹ 命令在途 ⟹ 状态字滞留 CONTROL_REQUEST（或 child 迟到写的 CONTROL_DONE）；`require_control_admission(true)` 的 `read_mailbox_state()!=IDLE`（:1858）使 retiring cleanup（control_free :2157-2162 ← Worker::free worker.h:222-226 ← Python facade free；control_unregister :2017-2022 ← broadcast_unregister_all :2739-2764）**永久被拒**；父侧唯一 IDLE 写回点是 wait_control_done 正常尾部（:1913），毒化者已 throw；全仓库无 timed_out 清除点（:748 只有置 true）。调用链：timed_out 置位需（a）显式 timeout 命令超时（control_payload :2126/control_dfx_flush :1982/control_generic :2093）或（b）child 死亡（任意在途命令 10ms 内 :1890-1903）——两者皆可达；置位后 close 流程的 check_control_payload_retired（:2528-2530 → :2137-2155）仅当 pending_payload_ 存在才能把滞留 DONE reconcile 回 IDLE（:2145-2149），非 payload 命令无此通道 | **低**（teardown 完整性/错误消息误导；无内存安全：child 死则子侧注册表随进程终结，child 存活的超时场景为子侧 callable 注册表残留至退出）| **可达**（M1-TOX 反例：20 状态即达最短迹 word_idle=False ⟹ retire_nonpayload 进门断言爆）。影响面核对：broadcast_unregister_all 短命线程 try/catch 把异常转成错误字符串收集（:2750-2754），close 不中断；Worker::free 异常上抛给 facade | 毒化后对 retiring 命令先执行"DONE→IDLE reconcile"（复用 :2145-2149 的零超时消费模式）再放行；或文档注明该门仅服务于 payload reconcile，非 payload cleanup 按预期 fail-fast | M1-TOX digest `61e74f57…`；M1-MUT 证明门本身必要（防挂死）——两者合成"门必要但通道闭合性有缺口"的完整证据 |
| **N2** | group 批计数 **== 恰等**在"同 slot 重入"下不闭合：:1004 `++arrived==world_size_` 与 :1049/:1074 `++departed==world_size_` 均为恰等判定；若某 rank 对同一 task_slot 二次调用（超时后重试），arrived 越过 world_size 永不成 leader、departed 越过永不触发 reset → 下一批在 :979-984 永久等待至 deadline | info（条件性/脆弱依赖）| **当前不可达**：唯一调用方 progress_worker（remote_endpoint.cpp:1148-1177）单线程单在途请求，超时/失败经 poll_progress_reply :1211 rethrow 后该任务直接置失败，**不存在同 slot 重试**；:1000-1002 duplicate 检测亦拦截同 rank 重注册 | 若未来加重试：把 == 改 >= 并以"每 rank 每槽至多一次到达/离开"为 Verus 不变式（§3 P2），或在 :1000-1002 将重试按"撤回后重入"显式建模 | 调用链人工复核 + D2 batch_state obligation |
| N3 | B2"持 mailbox_mu 无限期自旋"（:1873 deadline=max + :1880 持锁自旋）的**模型不可表达性**：CSL wait 族在等待时释放锁，队头阻塞语义（调度循环停摆）超出指令集 | —（B2 已确认，非新 bug）| 已确认可达（代码注释自认 :1119-1131 + issue.md B2）| 见 issue.md B2 修复建议（默认有界 timeout/独立控制道）；修复后本模型 M1a 直接可作回归 oracle | M1a NO_VIOLATION + 抽象声明 §2.4(2) |
| N4 | Ring reset 与在途 alloc 交错的双层防线：active_count 两段读偏差（:289-307 注释自认）可能漏计 Phase1 完成/Phase2 未行进的 alloc；第二层 reset 逐 ring `last_alive!=released.size()` → fail-closed throw（:261）挡住 rewind | —（reviewed-safe）| **不可达**（双防线：orchestrator.cpp:699 的 quiescent+active_count==0 前置为第一层，:261 检查为第二层；压实路径持 loop_mu_）| 维持；可在 :261 注释引用本复核 | D3 drain_reset boundary + M3a 控制模型（await slot_drained 时序 + assert fail-closed）|
| N5 | 锁外 notify 族（release :236、shutdown :340-341、group :1028/:1058）——C++ 合法（谓词在锁内重查：ring :164-186 循环、group :1032-1035 重查）| —（reviewed-safe）| 复核通过 | 维持 | M3-MUT 反例（丢 notify → 背压永卡，真实由 10s deadline 兜底）证明 notify 的必要性 |

## 5. 供主线程 Rocq 精化的协议 manifest 素材

> 用途：扩写 fm-witness-refinement.json（当前仅 SimplerCompletionGate；preflight 依此判 BLOCKED_INPUT）。对照 oracle 用 §2.4 digest。

### 5.1 协议 P1：LocalMailboxEndpoint 控制命令状态机
- **High 观测事件**：`GateCheck(timed_out, retiring, state, pending)→verdict`（:1856）；`Request(op)`（:1868）；`TimeoutPoison(op)`/`DeathPoison(op)`（:1883/:1897）；`Consume(op, err)`→`IDLE`（:1906-1913）；`PayloadReconcile(...)`（:2101-2154）；`Poison(reason)`（:1271）；`PropagatePoison`（:1423-1424）。
- **High 谓词 P_control**：①DONE 消费恰随一次 IDLE 写回（:1913）；②timed_out 单调；③`timed_out ⟹ ¬∃future: Request(non-retiring)`；④err≠0 路径写 IDLE 后 throw（可重试性）；⑤**N1 性质：timed_out ∧ ¬pending_payload ⟹ state 永滞留 ≠IDLE（reconcile 通道不可达）**——修复后该谓词应翻转为"retiring cleanup 在 reconcile 后必可达"。
- **Low 状态机**：mailbox 字（MailboxState 枚举 worker_manager.h:64-87）+ mailbox_control_timed_out_（:748）+ pending_payload_ + endpoint_poisoned_；跨进程 acquire/release（worker_manager.cpp:379-405）。
- **开放假设**：child 同构建（协议版本 :124）、child 侧状态字协议（python/simpler/worker.py，:2727 注释指引）、waitpid 语义、steady_clock 单调。

### 5.2 协议 P2：MpiGroupMailboxChannel 批 rendezvous
- **High 观测事件**（沿前报告 §4.1 增补三分支）：`Submit(slot,r)`、`Leader(slot,r_last)`、`EnvelopePublished`、`ReplyDelivered`/`ErrorDelivered`、`BatchReset`、**`TimeoutWithdraw(slot,r)`（分支 A：无 leader 撤帧归零）/`TimeoutDepart(slot,r)`（分支 B：leader 运行中计离）`**——分支选择经锁内 leader_running 重查（:1035）。
- **High 谓词 P_group'**（对前报告的修订）：每到达 rank 恰一 {Reply∨Error}；Envelope 恰一蕴含 Leader；**BatchReset 恰一**，且其前置为（arrived 归零 ∨ departed==world_size）在"每物理 rank 每槽至多一次到达/离开"不变式下成立（N2 的恰等脆弱性由该不变式消除）。
- **Low 状态机**：group_{active,done,leader_running,task_slot,arrived,departed}+frames[N]/replies[N]/error_（remote_endpoint.h:123-134）+ mailbox 请求字（mpi_group_mailbox.h:42-46）。
- **开放假设**：futex wake/wait 无 PRIVATE_FLAG 语义（:63-105）、mpirun dispatcher（Python）遵守请求字协议、runtime_timeout_s 有限、单 progress 线程/transport。

### 5.3 协议 P3：Ring 分配器
- **High 观测事件**：`Alloc(slot, ring_idx)`（ring.cpp:209）、`WaitSpace(slot)`（:178）、`NotifySpace`（:236）、`Release(slot)`（:233，幂等判定）、`Advance(last_alive)`（:391-392）、`ResetCheck`→`Rewind`/`FailClosed`（:261-282）、`ShutdownSentinel`（:165）。
- **High 谓词 P_ring**：①同 ring 分配的 ring_slot_idx 严格全序（:189-193 锁内捕获）；②tail 只沿 released 连续前缀推进（:384-394）；③空间复用安全：被 bump 复用的区间必在 last_alive 之前（FIFO 背压核心）；④reset fail-closed：`last_alive != released.size() ⟹ 无任何 rewind`；⑤每槽恰一有效 release（幂等去重 :232）；⑥shutdown 后 alloc 恒返回 INVALID_SLOT（:165-166/:337-342）。
- **Low 状态机**：每 HeapRing 的 top/tail/released/slot_heap_end/last_alive（ring.h:156-177）+ 全局 next_task_id_/slot_states_（:182-186）+ shutdown_ 原子。
- **开放假设**：mmap MAP_SHARED 跨 fork 同地址（ring.h:29-30）、steady_clock deadline（ALLOC_TIMEOUT_MS=10s）有界、deque push_back 指针稳定。

### 5.4 manifest 骨架建议
现有根 manifest 为单协议命名空间（SimplerCompletionGate/{High,Low}）；建议主线程以并列 namespace（SimplerControlCommand、SimplerGroupMailbox、SimplerRing）追加，或采用目录化 manifest（仿 rocq/{credit,mailbox,fatal} 的多套 High/Low+oracle）。每协议应携带：§5.1-5.3 的事件/谓词/不变式/开放假设、本报告 §2.4 的控制模型 digest 作重放 oracle（M1a/M2a/M2b/M3a 为期望 NO_VIOLATION 基线，M1-TOX/M1-MUT/M2-MUT/M3-MUT 为判别力反例基线）。

## 6. 已跑 vs 被阻断（如实）与工具运行总账

**已真跑**：preflight×2（均 complete，L4 BLOCKED_INPUT）；proof_audit×2（INCOMPLETE/NO_RUST_SOURCES，预期）；design×3 达 DESIGN_READY（含 D1 三轮、D3 一轮 CONTRACT_GAPS 修正）；check 有效执行 13 次——4 控制模型 NO_VIOLATION（M1a 427/M2a 206/M2b 367/M3a 438 states）+ 1 STATE_LIMIT_REACHED（M1 双 caller 版，4096 上限，已以单 caller 版闭合）+ 4 变异体/性质反例（M1-TOX OPERATION、M1-MUT/M2-MUT/M3-MUT QUIESCENCE）+ 4 建模迭代反例（均定位建模缺陷并修正）；另 6 次模型语言参数被解析器拒（学习成本，不计成果）。全部 model_digest 见 §2.4。
**被阻断**：①L4 Rocq 证明（refactor_prove）——现有 manifest 不含本批协议（§2.1），主线程依 §5 素材扩写后执行；②proof_audit 对 C++ census 全零（工具边界，人工清单替代）；③reservation_compare/refactor_* 系列未运行（无证据包/无替换需求——本轮无 C++ 代码改动）；④review_fifo/review_wait_budget/review_ts_async/review_go_subtests 不适用（Python/TS/Go 专用）。
**模型结论适用边界**：MODEL_ONLY/DECLARED_CONTRACT_ONLY，implementation_mapping=NOT_VALIDATED——模型验证的是协议形状（门判定、恰一结算、超时三分支、通知与 fail-closed 纪律），非代码逐行等价；B2 的持锁自旋时长语义（队头阻塞）明确超出 CSL 指令集（§2.4(2)），由代码注释自认+issue.md B2 承载；代码级缺陷判定（N1/N2/N4/N5）均以人工调用链复核为准。
