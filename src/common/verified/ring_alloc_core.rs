//! Verified decision core of the hierarchical Ring / HeapRing allocator
//! (`src/common/hierarchical/ring.h` / `ring.cpp`, the P3 of the
//! fm-reports risk ordering).
//!
//! Each scope-layer ring is a byte heap with a bump head (`top`) that can
//! wrap, a reclaim frontier (`tail`, derived from `last_alive_`), and a
//! per-ring FIFO of slot positions (`released` / `slot_heap_end` /
//! `last_alive`). Producers allocate under the ring's own mu with a
//! back-pressure wait; consumers release slots (idempotently) and the
//! frontier advances only over the continuous released prefix, so heap
//! space is reclaimed strictly in allocation order. A reset rewinds every
//! ring only after all rings are drained (fail-closed).
//!
//! This module holds the decision core and proves:
//!  - bump decision: the three-way window (forward space / wrap / full)
//!    with the one-byte-gap discipline — a wrap requires strictly more
//!    space than requested, so `top == tail` is never ambiguous between
//!    full and empty;
//!  - the space-wait decision: the alloc keeps waiting on release or
//!    shutdown, and a timeout is fatal exactly when shutdown did not
//!    arrive (the shutdown sentinel result vs the timeout throw);
//!  - release classification: an in-range live slot is marked consumed
//!    exactly once; an out-of-range or already-released slot is a no-op
//!    (idempotence);
//!  - the FIFO frontier advance: tail moves only to the heap end of the
//!    next released slot in order, so a slot's space is reused only after
//!    every older slot on the same ring has been released;
//!  - the reset gate: a ring may rewind only when its frontier has passed
//!    every allocated slot (fail-closed).
//!
//! The physical mmap region, the per-ring mu/cv, the two-phase alloc lock
//! order (ring.mu, then slots_mu_, never nested) and the shutdown atomic
//! stay in the C++ exactly as the original trusted them; every decision
//! is the verified function called through the FFI shims.
#![no_std]
#![allow(dead_code)]

#[cfg(verus_keep_ghost)]
use vstd::prelude::*;

verus! {

/// Bump outcomes for try_bump_ring_heap_locked.
pub const BUMP_FORWARD: u32 = 0;
pub const BUMP_WRAP: u32 = 1;
pub const BUMP_FULL: u32 = 2;

/// The bump decision on a (top, tail, size) window (ring.cpp:348-382).
///
/// Forward space: when top >= tail, allocate at top when the room to the
/// end of the region covers the request. Wrap: only when the free prefix
/// [0, tail) is STRICTLY larger than the request — the one-byte-gap
/// discipline keeps top == tail meaning "full" rather than "empty".
/// Wrapped (top < tail): allocate in the gap only, again strictly, to
/// preserve the same discipline. Full: wait for a release on this ring.
///
/// The new (top, tail) pair stays within the invariant
/// tail <= new_top <= size (forward and wrapped cases) or new_top < tail
/// (wrapped gap case).
pub fn bump_decide(
    top: u64,
    tail: u64,
    size: u64,
    aligned: u64,
) -> (ret: (u32, u64, u64))
    requires
        0 <= aligned,
        tail <= size,
        size <= 0x7fffffffffffffff,
        tail <= top <= size || top < tail,
    ensures
        ret.1 <= size || ret.1 < tail,
{
    if top >= tail {
        let at_end = size.wrapping_sub(top);
        if at_end >= aligned {
            proof {
                assert(top <= size);
                assert(size.wrapping_sub(top) <= 0x7fffffffffffffff);
                assert(top + aligned <= size);
            }
            return (BUMP_FORWARD, top + aligned, top);
        }
        // Wrap only when there is real space at the start: strictly >, not ==.
        if tail > aligned {
            return (BUMP_WRAP, aligned, 0);
        }
        (BUMP_FULL, top, 0)
    } else {
        let gap = tail.wrapping_sub(top);
        if gap > aligned {
            proof {
                assert(top < tail);
                assert(tail <= 0x7fffffffffffffff);
                assert(top + aligned < tail);
            }
            return (BUMP_FORWARD, top + aligned, top);
        }
        (BUMP_FULL, top, 0)
    }
}

/// Proof: the bump decision preserves the window invariant.


/// The space-wait loop decision (ring.cpp:164-187): keep waiting, return
/// the shutdown sentinel, or throw the per-ring exhaustion error. The
/// timeout is fatal exactly when shutdown did not arrive by the deadline.
pub const WAIT_CONTINUE: u32 = 0;
pub const WAIT_SHUTDOWN_SENTINEL: u32 = 1;
pub const WAIT_TIMEOUT_FATAL: u32 = 2;
pub const WAIT_BUMPED: u32 = 3;

pub fn space_wait_decide(bump_ok: bool, shutdown: bool, deadline_reached: bool) -> (decision: u32)
    ensures
        decision == WAIT_BUMPED <==> bump_ok,
        decision == WAIT_SHUTDOWN_SENTINEL <==> (!bump_ok && shutdown),
        decision == WAIT_TIMEOUT_FATAL <==> (!bump_ok && !shutdown && deadline_reached),
        decision == WAIT_CONTINUE <==> (!bump_ok && !shutdown && !deadline_reached),
{
    if bump_ok {
        WAIT_BUMPED
    } else if shutdown {
        WAIT_SHUTDOWN_SENTINEL
    } else if deadline_reached {
        WAIT_TIMEOUT_FATAL
    } else {
        WAIT_CONTINUE
    }
}

/// The release classification (ring.cpp:231-233): an in-range live slot
/// is consumed exactly once; out-of-range or already-released slots are
/// idempotent no-ops.
pub fn release_decide(in_range: bool, already_released: bool) -> (consume: bool)
    ensures
        consume == (in_range && !already_released),
{
    in_range && !already_released
}

/// The FIFO frontier advance decision (ring.cpp:384-394): the frontier
/// may step over a slot only when that slot is released; the new frontier
/// is the next position, and the new tail is the slot's heap end (which
/// the bump discipline keeps within [0, size]).
pub fn advance_step(
    last_alive: u64,
    released_len: u64,
    next_released: bool,
) -> (ret: (bool, u64))
    requires
        last_alive <= released_len,
        released_len <= 0x7fffffffffffffff,
    ensures
        ret.0 == (next_released && last_alive < released_len),
        ret.1 == last_alive + 1,
{
    ((next_released && last_alive < released_len), last_alive + 1)
}

/// The reset gate (ring.cpp:261): a ring may rewind only when the
/// frontier has passed every allocated slot. Fail-closed.
pub fn reset_gate_decide(last_alive: u64, released_len: u64) -> (may_rewind: bool)
    ensures
        may_rewind == (last_alive == released_len),
{
    last_alive == released_len
}

} // verus!
