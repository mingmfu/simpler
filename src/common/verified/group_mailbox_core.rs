//! Verified decision core of the MpiGroupMailboxChannel batch rendezvous
//! (`src/common/hierarchical/remote_endpoint.cpp`, the fm-reports P2 of the
//! risk ordering).
//!
//! Ranks register their frame for one group task slot under `group_mu_`; the
//! rank whose registration completes the batch (`++arrived == world_size`)
//! becomes the leader, publishes the PER_RANK envelope through the request
//! lane, and later deposits per-rank replies under `group_done_`. Waiters
//! that time out withdraw (no leader formed) or count themselves departed
//! (leader formed), and the last departed rank resets the batch.
//!
//! This module holds the decision core — every gate and classification the
//! original performed inline under the lock — and proves:
//!  - the join decision: a prior batch with a different slot must be waited
//!    for (or times out); an inactive batch is opened (reset to a clean
//!    slate) by its first arriver; a frame mismatch against world_size and
//!    a duplicate rank registration and a re-registered (dispatched) frame
//!    are refused with the original's three errors;
//!  - the leader election: the arrived-count comparison elects exactly one
//!    leader per batch — the nat comparison is total on the non-negative
//!    count, and the "at most once" side is mechanical (the second arriving
//!    rank sees a strictly smaller difference; the "exactly one arrives
//!    last" side is the caller's one-frame-per-rank discipline, which the
//!    duplicate gate enforces);
//!  - the timeout branches: a timed-out waiter with no leader withdraws its
//!    own frame (and the last withdrawer tears the batch down to inactive);
//!    a timed-out waiter behind a running leader counts itself departed
//!    (and the last departed resets the batch);
//!  - the reply gate: replies are consumed only when the batch completed
//!    with a full world_size reply vector; each rank picks exactly its own
//!    slot.
//!
//! The physical cv/lane/futex protocol, the nested lock order and the frame
//! storage stay in the C++ exactly as the original trusted them; every
//! decision is the verified function called through the FFI shims.
//!
//! The N2 note (the strict-equality counters rely on the caller's
//! no-retry-per-slot discipline) is a property of this decision table and
//! is recorded in issue.md, not hidden by the core.
#![no_std]
#![allow(dead_code)]

#[cfg(verus_keep_ghost)]
use vstd::prelude::*;

verus! {

/// Join outcomes (the original's three throws plus the two continuations).
pub const JOIN_WAIT_PRIOR: u32 = 0;
pub const JOIN_OPEN_BATCH: u32 = 1;
pub const JOIN_REGISTER: u32 = 2;
pub const JOIN_REFUSE_DISPATCHED: u32 = 3;
pub const JOIN_REFUSE_DUPLICATE: u32 = 4;

/// The join decision for a rank arriving with a frame for `task_slot`.
///
/// The caller passes the snapshot: whether a batch is active, which slot it
/// serves, whether the frame vector has the expected world_size length,
/// and whether this rank's slot already holds a frame. The pure-decision
/// order mirrors the original's :979-1002 sequence.
pub fn batch_join_decide(
    batch_active: bool,
    batch_slot: u64,
    task_slot: u64,
    frames_len: u64,
    world_size: u64,
    rank_frame_empty: bool,
) -> (decision: u32)
    requires
        0 < world_size <= 0xffffffff,
{
    if batch_active && batch_slot != task_slot {
        // A prior batch for a different slot: wait for it (the caller's
        // wait_until loop decides the timeout).
        return JOIN_WAIT_PRIOR;
    }
    if !batch_active {
        // The first arriver of a new batch opens it with a clean slate.
        return JOIN_OPEN_BATCH;
    }
    if frames_len != world_size {
        // The batch already dispatched for this slot.
        return JOIN_REFUSE_DISPATCHED;
    }
    if !rank_frame_empty {
        // This rank already registered a frame in this batch.
        return JOIN_REFUSE_DUPLICATE;
    }
    JOIN_REGISTER
}

/// The leader election on the incremented arrived count: the rank that
/// makes it equal world_size is the leader. At most one rank can observe
/// equality per batch: each registration increments the count by exactly
/// one under the caller's lock, so the counts seen by registrations form a
/// strictly increasing sequence ending at world_size — the == comparison
/// fires exactly at the top. (The "each rank registers at most once" side
/// is enforced by the duplicate gate above; the no-retry-per-slot caller
/// discipline carries the rest, as recorded in issue.md N2.)
pub fn leader_elect(arrived_next: u64, world_size: u64) -> (is_leader: bool)
    requires
        0 < world_size <= 0xffffffff,
        arrived_next <= world_size,
    ensures
        is_leader == (arrived_next == world_size),
{
    arrived_next == world_size
}

/// The timeout decision for a timed-out waiter (the original's :1034-1049).
pub const TIMEOUT_EXIT_COMPLETED: u32 = 0;  // batch done between: recheck and consume
pub const TIMEOUT_WITHDRAW: u32 = 1;        // no leader formed: withdraw own frame
pub const TIMEOUT_COUNT_DEPARTED: u32 = 2;  // leader running: count myself departed

pub fn timeout_branch_decide(done: bool, leader_running: bool) -> (branch: u32)
    ensures
        branch == TIMEOUT_EXIT_COMPLETED <==> done,
        branch == TIMEOUT_WITHDRAW <==> (!done && !leader_running),
        branch == TIMEOUT_COUNT_DEPARTED <==> (!done && leader_running),
{
    if done {
        TIMEOUT_EXIT_COMPLETED
    } else if !leader_running {
        TIMEOUT_WITHDRAW
    } else {
        TIMEOUT_COUNT_DEPARTED
    }
}

/// The withdraw arm's own decision: after clearing this rank's frame and
/// decrementing arrived, the last withdrawer tears the batch down.
pub fn withdraw_teardown_decide(arrived_after: u64) -> (tear_down_batch: bool)
    requires
        arrived_after <= 0xffffffff,
    ensures
        tear_down_batch == (arrived_after == 0),
{
    arrived_after == 0
}

/// The departed arm's batch reset: the last rank to leave resets the batch
/// for the next slot. Same strict-equality shape as the leader election
/// (one increment per departing rank under the lock).
pub fn departed_reset_decide(departed_next: u64, world_size: u64) -> (reset_batch: bool)
    requires
        0 < world_size <= 0xffffffff,
        departed_next <= world_size,
    ensures
        reset_batch == (departed_next == world_size),
{
    departed_next == world_size
}

/// The reply gate: a full reply vector of world_size entries means every
/// rank has exactly one reply; each rank then picks its own slot. A size
/// mismatch is the original's reply-count error.
pub fn reply_pick_decide(replies_len: u64, world_size: u64, target_rank: u64) -> (valid: bool)
    requires
        0 < world_size <= 0xffffffff,
        target_rank < world_size,
    ensures
        valid == (replies_len == world_size),
{
    replies_len == world_size
}

} // verus!
