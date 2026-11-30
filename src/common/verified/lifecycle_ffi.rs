//! C ABI shims for the Verus-verified lifecycle decision core
//! (`lifecycle_core.rs`): the fatal-shutdown latch decisions and the
//! retained-scheduler-storage decisions.
//!
//! Trust boundary (same shape as the original): the physical atomics of the
//! latch and the retained storage's block bookkeeping stay in the C++
//! headers; every decision those steps make is the verified function here.
#![no_std]

use lifecycle_core::{
    fatal_complete_admitted, fatal_first_decide, fatal_reset_attempts,
    retained_fits, retained_free_outcome, retained_growth_admitted,
};

// ---------------------------------------------------------------------------
// Fatal-shutdown latch
// ---------------------------------------------------------------------------

#[no_mangle]
pub extern "C" fn simpler_fatal_first_decide(prev_fatal: bool) -> bool {
    fatal_first_decide(prev_fatal)
}

#[no_mangle]
pub extern "C" fn simpler_fatal_complete_admitted(fatal_visible: bool) -> bool {
    fatal_complete_admitted(fatal_visible)
}

#[no_mangle]
pub extern "C" fn simpler_fatal_reset_attempts(max_attempts: i32) -> i32 {
    fatal_reset_attempts(max_attempts)
}

// ---------------------------------------------------------------------------
// RetainedSchedulerStorage
// ---------------------------------------------------------------------------

#[no_mangle]
pub extern "C" fn simpler_retained_fits(capacity: u64, bytes: u64, alignment: u64) -> bool {
    // Guard the verified core's alignment precondition (the C++ class only
    // ever passes power-of-two alignments; the guard keeps the contract
    // honest on any violation).
    let a = alignment;
    if a == 0 {
        return false;
    }
    let mut p = a;
    while p % 2 == 0 {
        p /= 2;
    }
    if p != 1 {
        return false;
    }
    retained_fits(capacity, bytes, alignment)
}

#[no_mangle]
pub extern "C" fn simpler_retained_growth_admitted(held_after_failed_release: bool) -> bool {
    retained_growth_admitted(held_after_failed_release)
}

#[no_mangle]
pub extern "C" fn simpler_retained_free_outcome(rc: i32) -> bool {
    retained_free_outcome(rc)
}
