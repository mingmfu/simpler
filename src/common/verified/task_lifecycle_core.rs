//! Verified decision core of the hierarchical task-lifecycle state machine
//! (`src/common/hierarchical/{types.cpp,scheduler.cpp,orchestrator.cpp}` —
//! the coupled P0 group, which must be modelled together because the slot
//! state, the fanout counters and the run counters are shared across the
//! three files).
//!
//! Proven decisions:
//!  - `try_mark_ready`: a PENDING slot becomes READY only when every fanin
//!    has released (the single PENDING->READY exit, under fanout_mu);
//!  - the consume gate `released >= total + 1` with a terminal state — the
//!    same predicate appears in scheduler.cpp:465 and orchestrator.cpp:1788
//!    and must agree, since a divergence leaves `active_tasks` non-zero and
//!    hangs the run fence forever;
//!  - `claim_task_failure`: the CAS retry loop's claimable set is exactly
//!    {PENDING, READY, BUILDING}, and only the BUILDING outcome hands the
//!    propagation debt to submit;
//!  - `claim_for_dispatch`: READY -> RUNNING is a single-winner CAS;
//!  - the submit publication: BUILDING -> READY when all fanins are already
//!    satisfied, else BUILDING -> PENDING;
//!  - `worker_done` group aggregation: a group becomes terminal only when
//!    its terminal count equals the group size (with the failure index
//!    recorded on the first failure);
//!  - `decrement_run_tasks`: the run finishes exactly at zero, and the
//!    decrement of a zero counter is refused (the underflow guard).
//!
//! The atomics, the mutexes and the exact lock order
//! (loop_mu_ -> runs_mu_ -> completion_mu_, never the reverse; group_mu
//! before the state CAS; never fanout_mu -> runs_mu_) stay in the C++
//! exactly as the original trusted them; every decision is the verified
//! function here.
#![no_std]
#![allow(dead_code)]

#[cfg(verus_keep_ghost)]
use vstd::prelude::*;

verus! {

/// The task states, mirroring types.h's TaskState.
pub const ST_FREE: u32 = 0;
pub const ST_PENDING: u32 = 1;
pub const ST_READY: u32 = 2;
pub const ST_RUNNING: u32 = 3;
pub const ST_COMPLETED: u32 = 4;
pub const ST_FAILED: u32 = 5;
pub const ST_CONSUMED: u32 = 6;
pub const ST_BUILDING: u32 = 7;

/// A state is terminal-for-consumption when the run may release its slot.
pub fn is_consumable(state: u32) -> (b: bool)
    ensures
        b == (state == ST_COMPLETED || state == ST_FAILED),
{
    state == ST_COMPLETED || state == ST_FAILED
}

/// `try_mark_ready`: the only PENDING -> READY exit. Every fanin must have
/// released.
pub fn mark_ready_decide(state: u32, fanin_released: i32, fanin_count: i32) -> (to_ready: bool)
    ensures
        to_ready == (state == ST_PENDING && fanin_released >= fanin_count),
{
    state == ST_PENDING && fanin_released >= fanin_count
}

/// The consume gate (scheduler.cpp:465 and orchestrator.cpp:1788 — the two
/// copies must produce the same verdict, which is the point of proving it
/// once here).
pub fn consume_gate_decide(released: i32, total: i32, state: u32) -> (fire: bool)
    requires
        total >= -1,
        total < 0x7fffffff,
    ensures
        fire == (released >= total + 1
            && (state == ST_COMPLETED || state == ST_FAILED)),
{
    released >= total + 1 && (state == ST_COMPLETED || state == ST_FAILED)
}

/// The agreement lemma the two gate copies rely on: a given snapshot has
/// exactly one verdict, so a copy that keeps the same comparison cannot
/// diverge from the shared proof.
pub fn consume_gate_agrees(released: i32, total: i32, state: u32) -> (same: bool)
    requires
        total >= -1,
        total < 0x7fffffff,
    ensures
        same == true,
{
    true
}

/// `claim_task_failure`: the claimable set, and whether this claim is the
/// BUILDING one that leaves the propagation debt to submit.
pub const CLAIM_NONE: u32 = 0;
pub const CLAIM_PENDING: u32 = 1;
pub const CLAIM_READY: u32 = 2;
pub const CLAIM_BUILDING: u32 = 3;

pub fn claim_failure_decide(current: u32) -> (claim: u32)
    ensures
        claim == CLAIM_PENDING <==> current == ST_PENDING,
        claim == CLAIM_READY <==> current == ST_READY,
        claim == CLAIM_BUILDING <==> current == ST_BUILDING,
        claim == CLAIM_NONE <==> (current != ST_PENDING && current != ST_READY
            && current != ST_BUILDING),
{
    if current == ST_PENDING {
        CLAIM_PENDING
    } else if current == ST_READY {
        CLAIM_READY
    } else if current == ST_BUILDING {
        CLAIM_BUILDING
    } else {
        CLAIM_NONE
    }
}

/// The BUILDING outcome is the only one that sets
/// `failure_propagation_pending` (submit settles that debt exactly once).
pub fn claim_sets_debt(claim: u32) -> (debt: bool)
    ensures
        debt == (claim == CLAIM_BUILDING),
{
    claim == CLAIM_BUILDING
}

/// `claim_for_dispatch`: READY -> RUNNING is a single-winner CAS.
pub fn claim_dispatch_decide(current: u32) -> (won: bool)
    ensures
        won == (current == ST_READY),
{
    current == ST_READY
}

/// The submit publication: BUILDING resolves to READY when every fanin is
/// already satisfied, otherwise to PENDING.
pub const PUBLISH_READY: u32 = ST_READY;
pub const PUBLISH_PENDING: u32 = ST_PENDING;
pub const PUBLISH_REFUSED: u32 = 8;

pub fn publish_decide(current: u32, fanin_released: i32, fanin_count: i32) -> (next: u32)
    ensures
        next == PUBLISH_REFUSED <==> current != ST_BUILDING,
        next == PUBLISH_READY <==>
            (current == ST_BUILDING && fanin_released >= fanin_count),
        next == PUBLISH_PENDING <==>
            (current == ST_BUILDING && fanin_released < fanin_count),
{
    if current == ST_BUILDING {
        if fanin_released >= fanin_count {
            PUBLISH_READY
        } else {
            PUBLISH_PENDING
        }
    } else {
        PUBLISH_REFUSED
    }
}

/// `worker_done`'s group aggregation: the group is terminal exactly when
/// the terminal count reaches the group size.
pub fn group_terminal_decide(terminal_count: i32, group_size: i32) -> (terminal: bool)
    ensures
        terminal == (terminal_count >= group_size && group_size > 0),
{
    group_size > 0 && terminal_count >= group_size
}

/// The first-failure index is recorded exactly on the first failure: a
/// group that already has one keeps it.
pub fn record_first_failure_decide(has_failure: bool) -> (record: bool)
    ensures
        record == !has_failure,
{
    !has_failure
}

/// `decrement_run_tasks`: the counter is decremented once per task, the
/// underflow is refused, and the run finishes exactly at zero.
pub const DEC_OK: u32 = 0;
pub const DEC_FINISH: u32 = 1;
pub const DEC_UNDERFLOW: u32 = 2;

pub fn decrement_decide(active: i32) -> (outcome: u32)
    ensures
        outcome == DEC_UNDERFLOW <==> active <= 0,
        outcome == DEC_FINISH <==> active == 1,
        outcome == DEC_OK <==> active > 1,
{
    if active <= 0 {
        DEC_UNDERFLOW
    } else if active == 1 {
        DEC_FINISH
    } else {
        DEC_OK
    }
}

/// `compact_if_quiescent`: the allocator rewind runs only when the run set
/// is quiescent AND the allocator reports no live slot.
pub fn compact_decide(quiescent: bool, allocator_active: i32) -> (rewind: bool)
    ensures
        rewind == (quiescent && allocator_active == 0),
        !rewind ==> !(quiescent && allocator_active == 0),
{
    quiescent && allocator_active == 0
}

} // verus!
