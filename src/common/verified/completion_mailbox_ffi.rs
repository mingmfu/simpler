//! C ABI shims for the Verus-verified MPSC-ring decision core
//! (`completion_mailbox_core.rs`).
//!
//! Trust boundary (same shape as the C++ original): the CAS loop on the
//! shared head cursor, the per-slot payload/seq atomics and the single-
//! writer tail store stay in the C++ header, trusted exactly as the
//! original trusted std::atomic; every decision those steps make is the
//! verified function below. No heap handle is involved: the decisions are
//! pure functions over snapshot values.
#![no_std]

use completion_mailbox_core::{advance_new_tail, pop_decide, publication_seq, try_claim_decide};
use completion_mailbox_core::PopDecision;

/// Result of a producer claim decision on a (head, tail) snapshot.
#[repr(C)]
pub struct ClaimResult {
    /// 1 when the claim is admitted; 0 means full on this snapshot (retry).
    pub admitted: u32,
    pub ticket: u64,
    pub new_head: u64,
}

#[no_mangle]
pub extern "C" fn simpler_mbx_try_claim(
    head: u64,
    tail: u64,
    capacity: u64,
) -> ClaimResult {
    // The protocol discipline (monotone cursors, wrap-free round) is
    // guaranteed by the caller; the guards below keep the verified core's
    // precondition honest if a caller ever violates it.
    if head < tail || head >= 0xffffffffffffffff {
        return ClaimResult { admitted: 0, ticket: 0, new_head: head };
    }
    match try_claim_decide(head, tail, capacity) {
        Option::Some((ticket, new_head)) =>
            ClaimResult { admitted: 1, ticket, new_head },
        Option::None => ClaimResult { admitted: 0, ticket: 0, new_head: head },
    }
}

#[no_mangle]
pub extern "C" fn simpler_mbx_publication_seq(ticket: u64) -> u64 {
    if ticket >= 0xffffffffffffffff {
        return 0;
    }
    publication_seq(ticket)
}

#[no_mangle]
pub extern "C" fn simpler_mbx_pop_decide(tail: u64, head: u64, seq_loaded: u64) -> PopDecision {
    if tail >= 0xffffffffffffffff {
        return PopDecision { code: 0, new_tail: tail };
    }
    pop_decide(tail, head, seq_loaded)
}

#[no_mangle]
pub extern "C" fn simpler_mbx_advance_new_tail(ready_tail: u64) -> u64 {
    if ready_tail >= 0xffffffffffffffff {
        return ready_tail;
    }
    advance_new_tail(ready_tail)
}
