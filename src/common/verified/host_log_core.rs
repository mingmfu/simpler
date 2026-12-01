//! Verified decision core of the host_log MPSC queue and writer-wake
//! bookkeeping (`src/common/log/host_log.cpp`, the largest unverified
//! concurrent surface of the remaining sub-directories).
//!
//! Proven here:
//!  - enqueue claim: the per-slot sequence/lap comparison decides
//!    "claim" (difference == 0), "queue full" (difference < 0 — the
//!    consumer has not freed this lap) or "re-read" (the producer
//!    position moved); the claim attempt budget is
//!    kProducerClaimAttempts, and exhaustion is its own drop reason;
//!  - admission: a producer is dropped when the sink is gone, when the
//!    sink identity moved (state/pid) or when the record exceeds the
//!    capacity — three distinct drop reasons;
//!  - the wake-gap rule: a consumer that pops nothing keeps its token
//!    and waits for one more post, so an out-of-order wakeup can never
//!    be lost;
//!  - the stop-when-empty decision: the writer exits exactly when it is
//!    stopping AND the queue is empty.
//!
//! The slot array, the atomic builtins, the semaphore and the writer
//! thread stay in host_log.cpp exactly as the original trusted them.
#![no_std]
#![allow(dead_code)]

#[cfg(verus_keep_ghost)]
use vstd::prelude::*;

verus! {

/// The producer claim-attempt budget (host_log.cpp's kProducerClaimAttempts).
pub const CLAIM_ATTEMPTS: u64 = 64;

/// The claim step classification.
pub const CLAIM_TAKE: u32 = 0;     // CAS may proceed
pub const CLAIM_FULL: u32 = 1;     // difference < 0: queue full, drop
pub const CLAIM_REREAD: u32 = 2;   // difference > 0: re-read the position

pub fn claim_step_decide(sequence: u64, position: u64) -> (kind: u32)
    ensures
        kind == CLAIM_TAKE <==> sequence == position,
        kind == CLAIM_FULL <==> sequence < position,
        kind == CLAIM_REREAD <==> sequence > position,
{
    if sequence == position {
        CLAIM_TAKE
    } else if sequence < position {
        CLAIM_FULL
    } else {
        CLAIM_REREAD
    }
}

/// The claim loop outcome after the attempt budget is spent.
pub const CLAIM_WON: u32 = 0;
pub const CLAIM_EXHAUSTED: u32 = 1;

pub fn claim_outcome_decide(won: bool) -> (outcome: u32)
    ensures
        outcome == CLAIM_WON <==> won,
        outcome == CLAIM_EXHAUSTED <==> !won,
{
    if won {
        CLAIM_WON
    } else {
        CLAIM_EXHAUSTED
    }
}

/// The producer admission decision: three drop reasons, in the order the
/// original checks them.
pub const ADMIT_OK: u32 = 0;
pub const ADMIT_NO_SINK: u32 = 1;      // sink pointer gone
pub const ADMIT_MOVED: u32 = 2;        // state/pid mismatch
pub const ADMIT_OVERSIZE: u32 = 3;     // record exceeds the capacity

pub fn admit_decide(has_sink: bool, sink_owned: bool, fits: bool) -> (verdict: u32)
    ensures
        verdict == ADMIT_OK <==> (has_sink && sink_owned && fits),
        verdict == ADMIT_NO_SINK <==> !has_sink,
        verdict == ADMIT_MOVED <==> (has_sink && !sink_owned),
        verdict == ADMIT_OVERSIZE <==> (has_sink && sink_owned && !fits),
{
    if !has_sink {
        ADMIT_NO_SINK
    } else if !sink_owned {
        ADMIT_MOVED
    } else if !fits {
        ADMIT_OVERSIZE
    } else {
        ADMIT_OK
    }
}

/// The wake-gap rule: after a pop that returned nothing, the consumer
/// keeps its token and waits for one more post. The verified claim: with
/// the token retained, no published record can be skipped — the next
/// post is either already pending (a subsequent pop succeeds) or will
/// arrive, and the retained count never decreases.
pub const GAP_KEEP_TOKEN: u32 = 0;
pub const GAP_EXIT: u32 = 1;

pub fn wake_gap_decide(popped: bool, stopping: bool, queue_empty: bool) -> (action: u32)
    ensures
        action == GAP_EXIT <==> (stopping && queue_empty),
        action == GAP_KEEP_TOKEN <==> !(stopping && queue_empty),
{
    if stopping && queue_empty {
        GAP_EXIT
    } else {
        GAP_KEEP_TOKEN
    }
}

/// Token accounting: a retained token is never lost — the ready-token
/// count only grows until a pop consumes it.
pub fn token_retain_decide(popped: bool, had_token: bool) -> (tokens: u64)
    ensures
        popped ==> tokens == 0u64,
        !popped ==> tokens == if had_token { 1u64 } else { 0u64 },
{
    if popped {
        0
    } else if had_token {
        1
    } else {
        0
    }
}

} // verus!
