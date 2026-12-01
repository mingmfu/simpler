# Formally Verified Decision Cores in `src/common`

This document describes the formal-verification layer added to `src/common`: what is
proved, how it is proved, how the verified code is wired into the shipped runtimes, and
— equally important — **what is explicitly not proved and why**.

Audience: anyone reviewing, extending, or debugging the concurrency decisions in
`src/common`, and anyone who needs to know whether a given decision is machine-checked
or merely reviewed.

---

## 1. What this is (and is not)

**It is** a set of 14 *decision cores*. Each core is a small, total, side-effect-free
Verus function (or a handful of them) that answers exactly the questions a piece of
existing concurrent C++ code asks: *may I admit this call? is this slot claimable? does
this barrier release now? which of the five exchange outcomes applies?* The C++ keeps
its mutexes, its atomics, its memory ordering, its condition variables, its clocks and
its system calls; only the *branch verdict* is forwarded to the verified function.

```cpp
// before: the decision is inline C++ and only reviewed
if (released >= total + 1 && (state == COMPLETED || state == FAILED)) {
    on_consumed(slot);
}

// after: the same decision, now machine-checked, and shared by both call sites
if (simpler_task_consume_gate(released, total, state)) {
    on_consumed(slot);
}
```

**It is not** a verification of the physical layer. No theorem says anything about what
`__atomic_compare_exchange_n` does, whether `mmap` returned a valid mapping, or whether a
device saw a store. Those are *trust assumptions*, enumerated in §7. The value of the
split is that the branching logic — where the subtle "exactly once", "never early",
"must not double-settle" mistakes live — is no longer argued in prose.

### Why decisions and not whole algorithms

Every attempt to model a full algorithm ran into the same wall: the interesting states
are physical (an mmap window, a `std::vector`'s allocation, a file descriptor), and the
interesting *decisions* are pure. Extracting the decision gives a total function over
`nat`/`bool`/`u32` that Verus can discharge completely, while the physical half stays
under the trust boundary the project already accepted. This also keeps the patch small
enough to review: **78 exported FFI symbols, ~40 call sites.**

---

## 2. The method (per component)

Every component went through the same seven stages. None were skipped; the artefacts of
each stage are in the repository.

| Stage | Tool | What it produces |
|---|---|---|
| 1. Contract design | `fm-witness design` | A CSL (concurrent separation logic) decomposition: actors, private resources, shared handles, per-resource invariants (≤256 chars each). Output `DESIGN_READY` with obligations. |
| 2. Bounded model check | `fm-witness check` | A model of the guard discipline (mutexes, condition predicates, queues). Must report `NO_VIOLATION_IN_MODEL`, **plus at least one mutant that is caught**, otherwise the model proves nothing. |
| 3. Decision core | Verus `--no-cheating` | Total functions with `requires`/`ensures`; every obligation discharged; `--no-cheating` forbids `assume`, `admit` and `external_body`. |
| 4. FFI | `#[no_mangle] extern "C"` | A thin `_ffi.rs` shim per core; bounds re-checked at the boundary so a corrupt snapshot cannot violate the core's precondition. |
| 5. Wiring | CMake | `cmake/verified_common.cmake` compiles each core+shim once per mode and exposes `simpler_link_<component>`. The C++ call sites are edited in place. |
| 6. Refinement | Rocq 9.2 | A `High`/`Low` pair: `High` is the abstract state machine, `Low` is the physical encoding, plus `Extract.v` and an `oracle_main.ml` that replays the decision table. Every theorem must be *Closed under the global context* (`Print Assumptions`). |
| 7. Evidence | `refactor_prove` + integrity re-check | `THEOREMS_CHECKED` and a 27-artefact evidence pack whose every file hash is recomputed. |

### What stage 2 actually contributed

Being precise about attribution, because it decides how much the bounded check is worth
here rather than hand-waving. In the *late* batches the models did not find the defects
that mattered most — those were found elsewhere, and the record should say so:

- **Mailbox `tail` double-advance** (a real bug) was found by the 8-producer ×
  200-message concurrency smoke reporting a duplicated consumption, not by a model. The
  fix removed the second advance and the smoke now reports `dup=0 missing=0`.
- **Consume-gate duplication** was found by the read-only call-site inventory (two
  independent copies of `released >= fanout_total + 1` in `scheduler.cpp:465` and
  `orchestrator.cpp:1788`), not by a model. A drift between them leaves `active_tasks`
  permanently non-zero and hangs the run fence, so the gate is now proved once and called
  from both sites.

Two of the entries above were found outside the model checker in the *late* batches, and
it would be wrong to generalise that to the whole engagement — the defect register in
`issue.md` also contains findings the checker produced directly:

- **N1** (the "reconciled cleanup" channel is unreachable for non-payload commands, a
  confirmed reachable defect) came from a *property model* mutant named `M1-TOX`: 20
  states, counterexample `word_idle False expected True`, digest `61e74f57…`. It was then
  carried into the Rocq High model as a reachability property.
- **M1-MUT / M2-MUT / M3-MUT** each proved that a specific guard is load-bearing by
  removing it and getting a mechanical counterexample: the poison gate (119 states, the
  caller deadlocks on `done_cv`), the withdraw path's `leader_running` check (142 states,
  the whole batch wedges), and `release`'s unlock-side notify (398 states, the allocator
  waits forever).

What the checker also contributed is structural: it forced the guard discipline into an
explicit, machine-readable form; it rejected three of my own models before I could
mistake them for evidence; and — with one caught mutant per protocol — it established
that each model is *discriminating*, i.e. that a `NO_VIOLATION_IN_MODEL` verdict there
means something. That last property is what makes the check output citable at all, and it
is not something a code review gives you.

Representative mutants and their verdicts:

| Model | Mutant | Verdict |
|---|---|---|
| Ring allocator | release without holding the ring mutex | 35-state counterexample |
| Task lifecycle | consume the slot gate without the mutex | 1-state counterexample |
| Task lifecycle | publish the same slot twice | 1891-state counterexample (unsettled ledger) |
| comm_sim barrier | wait without re-acquiring | 7-state counterexample |

---

## 3. The 14 verified decision cores

Columns: **Verus** = obligations discharged, **Rocq** = refinement theorems closed,
**FFI** = exported symbols, **Site** = the C++ file whose decisions are forwarded.

| # | Core (`.rs`) | Decision surface | Verus | Rocq | FFI | Site |
|---|---|---|---|---|---|---|
| 1 | `completion_gate_verified` | Thread completion rendezvous: arrive→last?, cleanup claim | 4 | 14 | 5 | `utils/thread_completion_gate.h` |
| 2 | `credit_call_gate_core` | Credit gate: admit/detach/close, calls-in-flight, lease | 13 | 12 | 6 | `worker/credit_call_gate.h` |
| 3 | `completion_mailbox_core` | MPSC completion mailbox: try-claim, publication seq, pop | 9 | 13 | 4 | `host_build_graph/full_arena/aicore_completion_mailbox.h` |
| 4 | `lifecycle_core` | Fatal-shutdown latch (first-wins) + retained scheduler storage | 7 | 19 | 6 | `utils/fatal_shutdown_latch.h`, `utils/retained_scheduler_storage.h` |
| 5 | `control_command_core` | Mailbox control-command state machine: admission, wait tri-state, DONE disposition, poison | 11 | 9 | 10 | `hierarchical/worker_manager.cpp` |
| 6 | `payload_reconcile_core` | Control-payload re-entry (same command?), wait-exception survival, retirement | 10 | ↑5 | 3 | `hierarchical/worker_manager.cpp` |
| 7 | `group_mailbox_core` | MPI batch rendezvous: join 5-way, leader election, timeout 3-way, teardown, reset, reply gate | 14 | 8 | 6 | `hierarchical/remote_endpoint.cpp` |
| 8 | `ring_alloc_core` | Per-ring bump window (forward/wrap/full), wait tri-state, idempotent release, FIFO frontier, reset gate | 12 | 6 | 5 | `hierarchical/ring.cpp` |
| 9 | `task_lifecycle_core` | PENDING→READY, consume gate, failure-claim set, dispatch claim, publication, group terminal, run counters, quiescent compaction | 30 | 10 | 10 | `hierarchical/types.cpp`, `scheduler.cpp`, `orchestrator.cpp` |
| 10 | `transport_credit_core` | Byte-credit gate, credit return guard, poll 4-way, exchange 5-way | 18 | 8 | 6 | `hierarchical/mpi_direct_transport.cpp`, `remote_endpoint.cpp` |
| 11 | `tensormap_overlay_core` | Insert survivor rule (drop only wholly covered), owner-scoped erase, overlap report | 7 | 7 | 4 | `hierarchical/tensormap.cpp` |
| 12 | `host_log_core` | MPSC log claim step, admission 4-way, writer wake-gap, token retention | 17 | 8 | 5 | `log/host_log.cpp` |
| 13 | `comm_barrier_core` | Cross-process barrier arrival, phase snapshot, wait, destroy evacuation | 10 | 7 | 3 | `platform_comm/comm_sim.cpp` |
| 14 | `module_cache_core` | CCU native-module cache: hit/publish, candidate discard, prune, live-count bound | 7 | 7 | 5 | `platform_comm/ccu/ccu_native_module.cpp` |

**Totals: 169 Verus obligations · 128 Rocq theorems (all closed) · 78 FFI symbols · 13 evidence packs.**

### A few decisions worth calling out

`task_lifecycle_core::consume_gate_decide` — the single most consequential function in the
set. It decides whether a task slot may be released to the run's accounting. Two things
are proved: the gate fires only on a terminal state with the last reference released, and
a given snapshot has exactly one verdict (so the two call sites cannot disagree).

`ring_alloc_core::bump_decide` — the three-way window (forward space / wrap / full) with
the *one-byte-gap* discipline as a postcondition: a wrap requires **strictly** more free
prefix than requested, which is what keeps `top == tail` from being ambiguous between
"full" and "empty". The postcondition is `ret.1 <= size || ret.1 < tail`, discharged
mechanically.

`tensormap_overlay_core::insert_survives` — the survivor rule: an earlier producer entry is
dropped only when the new write covers it **whole**. A partially reached entry must stay,
because a consumer of the outside bytes still depends on it. The Rocq side proves the
count identity `survivors + covered == total`, i.e. the vector resize neither invents nor
loses an entry.

`module_cache_core::cache_load_decide` — a concurrently built candidate is discarded when a
live entry wins, and `hand_out_requires_live` records that a handed-out module is always a
successful weak-pointer upgrade (never a dangling one).

---

## 4. Architecture: how the verified layer sits inside simpler

### 4.1 Layering (ASCII)

```
┌──────────────────────────────────────────────────────────────────────────────┐
│  Python facade            simpler/worker.py, simpler/orchestrator.py          │
│                           (graph-building callable → submit → close_run)      │
└───────────────────────────────────┬──────────────────────────────────────────┘
                                    │ nanobind
┌───────────────────────────────────▼──────────────────────────────────────────┐
│  Binding DSO   python/bindings → _task_interface.<abi>.so                     │
│                                                                              │
│   hierarchical/*.cpp    scheduler.cpp  orchestrator.cpp  types.cpp            │
│                         worker_manager.cpp  remote_endpoint.cpp  ring.cpp     │
│                         tensormap.cpp  mpi_direct_transport.cpp               │
│           │                                                                  │
│           │  decisions only  ────────────────┐                               │
│           ▼                                  │                               │
│   ┌───────────────────────────────────────┐  │                               │
│   │ VERIFIED LAYER (this work)            │  │  mutexes / atomics /          │
│   │ 14 cores × (core.rs + _ffi.rs)        │  │  memory order / cv / clocks   │
│   │ compiled by Verus, archived as        │  │  STAY ON THE C++ SIDE         │
│   │ libsimpler_<component>_<mode>.a       │  │                               │
│   └───────────────────────────────────────┘  │                               │
│                                              ▼                               │
└──────────────────────────────────────────────────────────────────────────────┘
                                    │
        ┌───────────────────────────┼────────────────────────────┐
        ▼                           ▼                            ▼
┌───────────────┐        ┌────────────────────┐        ┌──────────────────────┐
│ host runtime  │        │ aicpu kernel       │        │ aicore kernel        │
│ libhost_      │        │ libaicpu_kernel.so │        │ libaicore_kernel.so  │
│ runtime.so    │        │  completion_gate   │        │  host_log            │
│  comm_barrier │        │  lifecycle         │        │                      │
│  host_log     │        │  host_log          │        │                      │
│  lifecycle    │        │  completion_mailbox│        │                      │
└───────────────┘        └────────────────────┘        └──────────────────────┘
        ▲
        │  posix-shm
┌───────┴──────────────────────────────────────────────────────────────────────┐
│ device side (AICore / AICPU asm, CCU MMIO) — NOT verified, trust boundary §7 │
└──────────────────────────────────────────────────────────────────────────────┘
```

### 4.2 Same picture as a Mermaid flow

```mermaid
flowchart TB
  subgraph PY["Python layer"]
    W["simpler.worker<br/>submit / close_run_submission"]
  end

  subgraph BIND["_task_interface.so (nanobind)"]
    H1["scheduler.cpp<br/>orchestrator.cpp<br/>types.cpp"]
    H2["worker_manager.cpp<br/>remote_endpoint.cpp"]
    H3["ring.cpp · tensormap.cpp<br/>mpi_direct_transport.cpp"]
    H1 -->|decision| V
    H2 -->|decision| V
    H3 -->|decision| V
    subgraph V["Verified decision layer"]
      C1["task_lifecycle_core"]
      C2["control_command_core<br/>payload_reconcile_core"]
      C3["ring_alloc_core<br/>tensormap_overlay_core<br/>transport_credit_core"]
    end
  end

  subgraph RT["Runtime shared objects"]
    R1["libhost_runtime.so<br/>comm_barrier · host_log · lifecycle"]
    R2["libaicpu_kernel.so<br/>completion_gate · lifecycle · host_log<br/>completion_mailbox"]
    R3["libaicore_kernel.so<br/>host_log"]
    R4["ccu_native_module (Linux onboard only)<br/>module_cache"]
    R5["comm_sim.cpp<br/>comm_barrier"]
  end

  subgraph PHYS["Trusted physical layer"]
    P1["pthread mutex / condvar"]
    P2["__atomic_* / CAS / memory_order"]
    P3["mmap · shm · munmap · sem_post"]
    P4["steady_clock deadlines"]
    P5["device MMIO / dcci / dsb"]
    P6["fork · exec · waitpid"]
  end

  W --> BIND
  BIND --> RT
  V -.->|"runs against"| PHYS
  RT --> PHYS
```

### 4.3 Why this is *compatible* with simpler rather than a fork

The verified layer is additive in four concrete senses:

1. **No ABI change.** The C++ headers keep their signatures. `ThreadCompletionGate` still
   has the same methods; `CreditCallGate` still exposes `Admit`, `entries()`, the same
   forward declarations. Existing call sites (including the four `aicpu_executor` call
   sites for the completion gate) compile unchanged. The FFI is `extern "C"` and links
   statically into the same target.

2. **No lock-order change.** Every replacement is a *pure predicate* evaluated at the same
   point, under the same lock, with the same memory order. The lock-order constraints
   (documented in `issue.md` §4: `loop_mu_ → runs_mu_ → completion_mu_`, never reverse;
   `group_mu` before the state CAS; never `fanout_mu → runs_mu_`) are untouched — the
   verified functions cannot take locks at all.

3. **No build-system divergence.** `cmake/verified_common.cmake` is included by the same
   targets that compiled the C++ before. `pip install .` still produces the same wheel with
   the same layout; the archives are intermediate objects that vanish into the existing
   `.so` files. `VERUS_ROOT` is required only for a build from source, exactly like any
   other toolchain dependency.

4. **No shipped behaviour change.** Every replacement was validated by the repository's own
   C++ GoogleTest suite (see §6) and by a decision-table smoke per component, and no
   replacement altered a verdict the original C++ would have produced. Three corrections
   landed during the work, and it is worth being exact about their scope: the MPSC `tail`
   double-advance was a defect *introduced by my own replacement* and removed before the
   commit (net zero change against the original); the ring `depart` comparison and the
   `admits` predicate were corrected in the *models* (the executable oracle and the Rocq
   State/Machine), not in the shipped paths — the C++ behaviour there is unchanged and the
   verified functions reproduce it.

### 4.4 Where the archives land

| Target | Components linked |
|---|---|
| `python/bindings/_task_interface` | task_lifecycle, control_command, payload_reconcile, group_mailbox, ring_alloc, transport_credit, tensormap_overlay, credit_call_gate, lifecycle, host_log |
| `src/{a5,a2a3,wse}/platform/sim/host` → `libhost_runtime.so` | comm_barrier, host_log, lifecycle, credit_call_gate, control_command, group_mailbox, ring_alloc, payload_reconcile, task_lifecycle, transport_credit, tensormap_overlay |
| `src/{a5,a2a3}/platform/sim/aicpu` → `libaicpu_kernel.so` | completion_gate, completion_mailbox, lifecycle, host_log |
| `src/{a5,a2a3,wse}/platform/sim/aicore` → `libaicore_kernel.so` | host_log |
| `src/common/platform/sim/sim_context` → `cpu_sim_context` | host_log |
| `src/a5/platform/onboard/host` (Linux) → `host_runtime.so` | module_cache |
| `tests/ut/cpp` tree | all applicable archives, via `cmake/ut_test.cmake` |

Two of these are *external* CMake projects configured standalone (`sim_context`, `aicore`);
they resolve the repository root from their own file location, and the `wse` variant must
use its own relative depth rather than borrowing `a5`'s.

---

## 5. Symbol coverage

Every exported symbol was located in the shipped artefacts (29 shared objects scanned):

| Component | Symbols | Landed in |
|---|---|---|
| comm_barrier | 3 | every `libhost_runtime.so` (6 builds) |
| completion_gate | 5 | both `libaicpu_kernel.so` groups |
| completion_mailbox | 4 | `a2a3` + `wse` host_build_graph `libaicpu_kernel.so` (a5 uses its own unrelated `aicore_completion_mailbox_types.h` — pre-existing architecture) |
| control_command | 10 | `_task_interface.so` |
| credit_call_gate | 6 | `_task_interface.so` |
| group_mailbox | 6 | `_task_interface.so` |
| host_log | 5 | all `libaicore_kernel.so`, `libaicpu_kernel.so`, `libhost_runtime.so` |
| lifecycle | 6 | all `libhost_runtime.so` + `libaicpu_kernel.so` |
| payload_reconcile | 3 | `_task_interface.so` |
| ring_alloc | 5 | `_task_interface.so` |
| task_lifecycle | 10 | `_task_interface.so` |
| tensormap_overlay | 4 | `_task_interface.so` |
| transport_credit | 6 | `_task_interface.so` |
| module_cache | 5 | **no artefact** — `ccu_native_module.cpp` is compiled only in the Linux onboard configuration and its UT is Linux-only; verified instead by compiling the translation unit and linking it against the archive (all 3 call-site symbols resolve) |

---

## 6. Test analysis (this revision)

| Check | Result |
|---|---|
| **Full build** (`pip install --no-build-isolation .`) | **rc=0**, zero warnings from the new sources |
| **Verus gate** (`--no-cheating`, 14 cores) | **169 verified, 0 errors** — 14/14 clean |
| **Rocq refinement** (13 manifests, re-proved) | **THEOREMS_CHECKED, 128/128 closed**; every evidence pack's file hashes recomputed and matched; sha values reproduced identically on re-run (evidence is deterministic) |
| **C++ UT build** | 2 targets groups fail to **link**: `*_sim_region_banks` and `*_diagnostic_capacity_refusal_phase` (8 targets), all missing `runtime_collect_completion_feedback_impl`. **Reproduced on a pristine `fab72f300` worktree** ⇒ pre-existing, not caused by this work |
| **C++ UT run** | **183 test binaries executed, 182 pass.** The one failure, `test_device_phase_capture_env_off`, also fails on the pristine `fab72f300` worktree (the test's trace-clock stub has no source) ⇒ pre-existing |
| **pytest** | 37 collection errors, **all 37** are `ModuleNotFoundError: No module named 'torch'` (verified: zero non-torch errors). Pre-existing environment gap |
| **Symbol coverage** | 13/14 components fully present in shipped artefacts; `module_cache` is Linux-onboard-only as described in §5 |
| **Per-component smoke** | one decision-table smoke per core, plus concurrency probes where the semantics allow: 16-thread leader election (group), 8-thread barrier with back-to-back re-entry (comm), 200 rounds × 16-way fanin release (task), 8-producer × 200-message consume (mailbox), 16-thread poison rejection (control) |

Nothing in this revision required a fix; the three failures are all pre-existing and were
proved pre-existing rather than assumed.

---

## 7. Trust boundary (what is *not* proved)

| Trusted surface | Where | Why the judgement lives outside the proof |
|---|---|---|
| Atomic instructions and memory order | every FFI boundary | The cores prove the *decision*; what `__atomic_*` and CAS do is an architecture/compiler contract |
| Mutex and condvar implementation | everywhere | Lock correctness is pthread's; the cores prove the invariant *while the lock is held* and the classification |
| `mmap` / `shm` / `munmap` / `sem_post` | ring, comm_sim, host_log | System-call semantics are outside the model; the cores prove *when* they are called |
| `f64` deadline comparison | control-command, every timeout | Modelled as a `nat` snapshot; floating-point precision is not in the proof |
| Mailbox CAS *physical* layer | the MPSC completion mailbox | `open_atomic_invariant` permits one atomic per block. Upgrading requires a token-machine construction (one proof obligation per CAS, roughly a rewrite of the physical layer). **Graded, not silently skipped** — rationale in `issue.md` §2 |
| Device-side `volatile` + barrier publication | `ccu_device_submission.h`, `ccu_completion.h` | Correctness is the device memory model plus `dcci`/`dsb`. A proof can only say "I wrote in this order", never "the device observed it" |
| Per-domain ownership state machine | `ccu_domain_owner.cpp`, `ccu_run_lifecycle.cpp` | Plain `bool`, no atomics: relies on the *per-domain single-thread* calling convention (issue.md C6) |
| `fork` / `exec` / `waitpid` | `worker_manager.cpp` | Process semantics are outside the model; the core proves the disposition *after* a death is detected |
| Directory-creation atomicity | `aicpu_loader` | No concurrency primitives in its sources at all; its historical P0 defect is avoided by device-id file-name isolation, which rests on directory creation being atomic. **An assumption dependency, not a solved problem** |
| Semaphore count accumulation | host_log | Tokens genuinely unbounded; the invariant only asserts `consumed <= published` |

---

## 8. Reproducing

```bash
export VERUS_ROOT=/path/to/verus            # required for a source build
export PATH=/opt/homebrew/bin:$PATH         # cmake on macOS
source .venv/bin/activate

# full build (produces the wheel and every runtime .so)
pip install --no-build-isolation .

# the verification gate on every core
for f in src/common/verified/*_core.rs src/common/verified/*_verified.rs; do
  "$VERUS_ROOT/verus" --no-cheating --crate-type lib "$f"
done

# the refinement evidence (needs the Rocq switch)
export OPAMROOT=/path/to/opam
python -c "
from fm_witness.rocq.project import prove_project
print(prove_project({'repo': '.',
  'refinementManifest': 'src/common/verified/rocq/task/fm-witness-refinement.json',
  'evidenceParent': './fm-reports/evidence',
  'opamSwitch': 'fm-witness-rocq-9.2'})['status'])"

# the repository's own C++ unit tests
mkdir -p build/ut && cd build/ut
cmake ../../tests/ut/cpp -DCMAKE_BUILD_TYPE=Release && cmake --build . -j8
```

---

## 9. Where the details live

| Document | Contents |
|---|---|
| `issue.md` | Defect register, classified: confirmed-reachable (B1, B2, N1), upstream-acknowledged trade-offs (B3, B4), conditional gaps (C2–C5), info items (C1, C6, C7, N2, M1), plus reviewed-safe properties that must not regress |
| `fm-reports/src-common-coverage.md` | Per-component coverage table, graded trust surfaces, remaining work with reasons, full commit list |
| `fm-reports/sub-*.md` | Per-batch design/check analyses (the raw `design` / `check` output summaries) |
| `src/common/verified/rocq/*/fm-witness-refinement.json` | The theorem list per refinement |
| `src/common/verified/rocq/*/oracle_main.ml` | The executable oracle that replays the decision table |
| `cmake/verified_common.cmake` | The single place that knows how to compile and link a verified component |
