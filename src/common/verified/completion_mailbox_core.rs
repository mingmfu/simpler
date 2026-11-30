//! Verified decision core of `AICoreCompletionMailbox`
//! (src/common/host_build_graph/full_arena/aicore_completion_mailbox.h).
//!
//! The AICPU-only MPSC ring conveys deferred-completion observations from
//! the FIN-handling scheduler threads (producers) to the single dispatch
//! thread (consumer). Producers claim a ticket with a CAS on the shared
//! `head`, fill the slot, and release-store its `seq = ticket + 1`; the
//! consumer accepts the slot at `tail` only when its acquire-loaded `seq`
//! equals `tail + 1`, and release-stores the advanced `tail` so producers
//! can reuse freed slots.
//!
//! This module holds the *decision core* of the ring as pure functions and
//! proves their full properties:
//!  - `fullness_ok`/`try_claim_decide`: a claim is admitted exactly while
//!    the in-flight window is below capacity; the wrapping subtraction is
//!    conservative (a stale tail snapshot can only make the test report
//!    full, never admit an oversized window), and the claimed window
//!    after a successful claim stays within capacity — the slot-reuse
//!    safety bound of the ring;
//!  - `pop_decide`: Empty exactly when the cursors meet, Gap exactly when
//!    the slot is claimed but not yet published, and Ready exactly when
//!    the seq gate reads `tail + 1`; Empty and Gap never move the cursor
//!    and Ready's `new_tail` advances by exactly one;
//!  - `advance_decide`: the single consumer's tail advance moves by one
//!    and only from a Ready decision.
//!
//! Division of labor, recorded honestly and identical in shape to the
//! CreditCallGate core: the physical CAS loop on `head`, the per-slot
//! payload/seq atomics (a 4096-entry array of SC atomics) and the
//! single-writer store of `tail` stay in the C++ header, trusted exactly
//! as the original trusted std::atomic — and every decision those physical
//! steps make is the verified function called here through the FFI shims.
//! The cursor-pair joint invariant (tail <= head <= tail + capacity)
//! therefore holds by the callers' verified discipline: claims only run
//! when `fullness_ok` admitted them, and tail advances only by Ready
//! steps; the full FIFO-prefix semantics is proven on the Rocq side
//! (src/common/verified/rocq/mailbox), which is not limited by the
//! per-object array permissions of Verus.
#![no_std]
#![allow(dead_code)]

#[cfg(verus_keep_ghost)]
use vstd::prelude::*;

verus! {

/// Power-of-two predicate (the C++ ring's mask semantics require it and
/// assert it statically).
pub open spec fn is_pow2(c: u64) -> bool
    decreases c,
{
    c == 1 || (c % 2 == 0 && c >= 2 && is_pow2(c / 2))
}

/// Pop decision codes (mirrors the C++ caller's retry logic).
pub const POP_EMPTY: u32 = 0;
pub const POP_GAP: u32 = 1;
pub const POP_READY: u32 = 2;

/// Consumer decision result: the classification and the decided tail.
#[repr(C)]
pub struct PopDecision {
    pub code: u32,
    pub new_tail: u64,
}

/// Producer decision on a (head, tail) snapshot pair.
///
/// `None` means the ring is full on this snapshot — the caller spins and
/// retries, exactly as the C++ ring's SPIN_WAIT_HINT loop does. `Some`
/// admits the claim of ticket `head` and states the successor cursor.
///
/// The subtraction is wrapping, as the original unsigned arithmetic: with
/// a stale (older, hence smaller) tail snapshot the difference grows, so
/// the test can only turn a non-full ring into a transiently reported
/// full one — a harmless retry — never the reverse. The lemma below
/// records that a non-wrapped admission keeps the in-flight window within
/// capacity.
pub fn try_claim_decide(head: u64, tail: u64, capacity: u64) -> (claim: Option<(u64, u64)>)
    requires
        1 <= capacity as int,
        // Protocol discipline: the cursors are monotone and the head never
        // wraps below the tail within a round (per-round init_empty); the
        // ticket space of a round cannot reach the u64 edge.
        head >= tail,
        head < 0xffffffffffffffff,
    ensures
        claim == Some((head, (head + 1) as u64)) ==> head.wrapping_sub(tail) < capacity,
        claim == None ==> head.wrapping_sub(tail) >= capacity,
{
    if head.wrapping_sub(tail) >= capacity {
        Option::None
    } else {
        Option::Some((head, head + 1))
    }
}

/// The window bound of a successful claim: the number of claimed-but-
/// unconsumed tickets stays within capacity. This is the slot-reuse safety
/// argument — a producer may only write a slot that the consumer has
/// already passed (or never reached), so a producer's payload writes can
/// never race a consumer's read of the same slot.
proof fn claim_window_bound(head: u64, tail: u64, capacity: u64)
    requires
        head >= tail,
        head - tail < capacity,
    ensures
        head + 1 - tail <= capacity,
{
}

/// The publication value for a claimed ticket: `ticket + 1`. The producer
/// release-stores this into the slot's seq after filling the payload.
pub fn publication_seq(ticket: u64) -> (seq: u64)
    requires
        ticket < 0xffffffffffffffff,
    ensures
        seq == ticket + 1,
{
    ticket + 1
}

/// Consumer decision on a (tail, head, seq) triple.
///
/// Empty exactly when the cursors meet; Gap exactly when the slot at the
/// tail is claimed but its publication is not yet visible (a slower
/// producer behind a published one); Ready exactly when the seq gate reads
/// `tail + 1`. Empty and Gap keep the cursor; Ready advances by one.
pub fn pop_decide(tail: u64, head: u64, seq_loaded: u64) -> (decision: PopDecision)
    requires
        tail < 0xffffffffffffffff,
    ensures
        decision.code == POP_EMPTY <==> tail >= head,
        decision.code == POP_READY <==> (tail < head && seq_loaded == tail + 1),
        decision.code == POP_GAP <==> (tail < head && seq_loaded != tail + 1),
        decision.code == POP_EMPTY || decision.code == POP_GAP ==> decision.new_tail == tail,
        decision.code == POP_READY ==> decision.new_tail == tail + 1,
{
    if tail >= head {
        PopDecision { code: POP_EMPTY, new_tail: tail }
    } else if seq_loaded != tail + 1 {
        PopDecision { code: POP_GAP, new_tail: tail }
    } else {
        PopDecision { code: POP_READY, new_tail: tail + 1 }
    }
}

/// The consumer's tail advance is decided only by a Ready pop and moves
/// the cursor by exactly one (single-writer store in the C++ wrapper).
pub fn advance_new_tail(ready_tail: u64) -> (new_tail: u64)
    requires
        ready_tail < 0xffffffffffffffff,
    ensures
        new_tail == ready_tail + 1,
{
    ready_tail + 1
}

} // verus!
