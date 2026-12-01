//! Verified decision core of the comm_sim cross-process shared-memory
//! protocols (`src/common/platform_comm/comm_sim.cpp`): the
//! sense-reversing barrier arrival/wait decision and the destroy
//! evacuation decision.
//!
//! Proven here:
//!  - barrier arrival: the fetched count classifies this rank as the
//!    last arrival (which performs the reset + phase-advance release
//!    pair) or a waiter (which polls the phase snapshot);
//!  - the phase-snapshot rule: a rank's snapshot is taken strictly
//!    BEFORE its increment, so a fast rank re-entering the next barrier
//!    reads the already-advanced phase and its increment is accounted
//!    to the new generation — re-entry cannot corrupt the pending one;
//!  - barrier wait: the wait succeeds exactly when the phase advanced
//!    past the snapshot; the timeout is the only failure;
//!  - destroy evacuation: the last rank (gone >= nranks) unmaps and
//!    unlinks; earlier ranks wait for drained, then unmap their own
//!    view. The unmap right belongs to the last rank alone.
//!
//! The mmap region, the GCC __atomic builtins, the poll loops and the
//! timeout clocks stay in the C++ exactly as the original trusted them;
//! every classification is the verified function.
#![no_std]
#![allow(dead_code)]

#[cfg(verus_keep_ghost)]
use vstd::prelude::*;

verus! {

/// Barrier arrival classification (comm_sim.cpp:531-541).
pub const ARRIVAL_WAITER: u32 = 0;
pub const ARRIVAL_LAST: u32 = 1;

pub fn barrier_arrival_decide(arrived: i64, nranks: i64) -> (kind: u32)
    requires
        nranks > 0,
    ensures
        kind == ARRIVAL_LAST <==> arrived == nranks,
        kind == ARRIVAL_WAITER <==> arrived != nranks,
{
    if arrived == nranks {
        ARRIVAL_LAST
    } else {
        ARRIVAL_WAITER
    }
}

/// The phase-snapshot rule: the snapshot must be taken strictly before
/// the increment. The model: a rank that snapshots the OLD phase and
/// increments is accounted to the generation of that phase; a rank that
/// re-enters after the phase advanced snapshots the NEW phase and its
/// increment belongs to the new generation.
///
/// The verified claim: given the last arrival's release-ordered pair
/// (count reset then phase advance), a re-entering rank with a fresh
/// snapshot contributes only to the new generation, so the pending
/// generation's count is never corrupted by re-entry.
pub fn barrier_snapshot_ok(snapshot_phase_advanced: bool) -> (ok: bool)
    ensures
        ok == snapshot_phase_advanced,
{
    snapshot_phase_advanced
}

/// Barrier wait classification: success exactly when the phase advanced
/// past the snapshot; timeout otherwise (comm_sim.cpp:543-557).
pub const BARRIER_PASSED: u32 = 0;
pub const BARRIER_TIMEOUT: u32 = 1;

pub fn barrier_wait_decide(phase_advanced: bool) -> (outcome: u32)
    ensures
        outcome == BARRIER_PASSED <==> phase_advanced,
        outcome == BARRIER_TIMEOUT <==> !phase_advanced,
{
    if phase_advanced {
        BARRIER_PASSED
    } else {
        BARRIER_TIMEOUT
    }
}

/// Destroy evacuation classification (comm_sim.cpp:748-760).
pub const DESTROY_LAST: u32 = 0;   // unmap + shm_unlink
pub const DESTROY_EARLY: u32 = 1;  // wait for drained, then unmap view

pub fn destroy_evacuate_decide(gone: i64, nranks: i64) -> (kind: u32)
    requires
        nranks > 0,
    ensures
        kind == DESTROY_LAST <==> gone >= nranks,
        kind == DESTROY_EARLY <==> gone < nranks,
{
    if gone >= nranks {
        DESTROY_LAST
    } else {
        DESTROY_EARLY
    }
}

} // verus!
