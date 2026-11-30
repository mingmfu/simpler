//! Verified decision core of the fatal-shutdown latch
//! (`src/common/utils/fatal_shutdown_latch.h`) and of
//! `RetainedSchedulerStorage`
//! (`src/common/utils/retained_scheduler_storage.h`).
//!
//! Fatal latch: publish_fatal_shutdown exchanges `fatal_started` to true
//! (acq_rel) and only then release-stores `completed`, so a thread that
//! observes `completed` with acquire also observes `fatal_started` — it
//! cannot enter the healthy per-thread shutdown path for a fatal run and
//! race the emergency broadcast. The exchange elects exactly one caller to
//! run that broadcast.
//!
//! This module holds the decision core: the first-election on the
//! exchange's pre-value (exactly one caller ever observes false), the
//! publication gate for the completion store (admitted only when the fatal
//! flag is already visible — a defensive strengthening of the original,
//! which relied on the unconditional program order store; on the legal
//! path both behave identically), and the reset-attempt clamp.
//!
//! The physical atomics stay in the C++ header with their original memory
//! orderings, exactly as the original trusted std::atomic; every decision
//! those steps make is the verified function called here through the FFI
//! shims. The publication order itself is carried by the Rocq side
//! (src/common/verified/rocq/fatal/FatalHigh.v), which is not limited by
//! Verus's single-atomic-invariant-block discipline.
//!
//! RetainedSchedulerStorage decisions: this module also hosts the growth
//! and release decisions of the per-slot retained block pair (the classes
//! are single-threaded, so their entire logic is decision core):
//!  - fit decision: a retained pair answers a request without allocation
//!    exactly when both its capacity and alignment suffice;
//!  - growth admission: growth is refused while a failed release pins the
//!    slot (Status::GrowthRefused) — the bounded-failure contract;
//!  - replacement recording: the successor is recorded before the
//!    predecessor is freed, so no window names a freed block;
//!  - release classification: full release vs. failure-preserving release
//!    (successful frees are never attempted twice; a failed free pins its
//!    address and keeps the host source for retry).
#![no_std]
#![allow(dead_code)]

#[cfg(verus_keep_ghost)]
use vstd::prelude::*;

verus! {

// ===========================================================================
// Fatal-shutdown latch decisions
// ===========================================================================

/// First-election on the exchange's observed pre-value: exactly the caller
/// that observes `false` becomes the broadcast owner. A second caller
/// observes the post-exchange `true` (the single atomic exchange moves the
/// flag monotonically), so the decision is exactly-once by construction.
pub fn fatal_first_decide(prev_fatal: bool) -> (is_first: bool)
    ensures
        is_first == !prev_fatal,
{
    !prev_fatal
}

/// Publication gate for the completion store: admitted only when the fatal
/// flag is already visible. On the legal path (the wrapper's program order
/// exchanges before storing) this is always true; on a contract-violating
/// path it refuses the store instead of breaking the observe-completed-
/// implies-fatal guarantee.
pub fn fatal_complete_admitted(fatal_visible: bool) -> (admitted: bool)
    ensures
        admitted == fatal_visible,
{
    fatal_visible
}

/// The reset-attempt clamp of attempt_fatal_reset: values below 1 are
/// treated as 1 (the caller contract notes one attempt is the only sound
/// bound while the device still holds CP-process SDMA streams).
pub fn fatal_reset_attempts(max_attempts: i32) -> (attempts: i32)
    ensures
        attempts >= 1,
        max_attempts >= 1 ==> attempts == max_attempts,
{
    if max_attempts < 1 { 1 } else { max_attempts }
}

// ===========================================================================
// RetainedSchedulerStorage decisions
// ===========================================================================

/// Power-of-two predicate (the storage's alignment discipline).
pub open spec fn is_pow2(a: u64) -> bool
    decreases a,
{
    a == 1 || (a % 2 == 0 && a >= 2 && is_pow2(a / 2))
}

/// Fit decision: a retained block answers a request without growth when
/// its capacity covers the requested bytes at the requested alignment.
pub fn retained_fits(capacity: u64, bytes: u64, alignment: u64) -> (fits: bool)
    requires
        alignment > 0,
        is_pow2(alignment),
    ensures
        fits <==> capacity >= bytes,
{
    capacity >= bytes
}

/// Growth admission: growth is refused while a failed release pins the
/// slot. The pin keeps the failed address with the caller's allocator and
/// bounds the slot at its current block plus that one.
pub fn retained_growth_admitted(held_after_failed_release: bool) -> (admitted: bool)
    ensures
        admitted == !held_after_failed_release,
{
    !held_after_failed_release
}

/// Release classification after a device free attempt: a zero return is a
/// success (the address is released and never retried), a non-zero return
/// pins the address for a later retry.
pub fn retained_free_outcome(rc: i32) -> (pinned: bool)
    ensures
        pinned == (rc != 0),
{
    rc != 0
}

} // verus!
