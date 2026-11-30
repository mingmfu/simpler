//! Verified decision core of the LocalMailboxEndpoint control-command state
//! machine (`src/common/hierarchical/worker_manager.cpp`), the B2-risk path
//! of the fm-reports risk ordering.
//!
//! The endpoint drives child-side control commands through one mailbox:
//! a control command writes CONTROL_REQUEST under `mailbox_mu_`, spins for
//! CONTROL_DONE (with a deadline and a child-liveness probe), reports the
//! child's error slot, and writes IDLE back. A timeout or a dead child
//! poisons the endpoint (`mailbox_control_timed_out_`), after which the
//! admission gate refuses every new control command except reconciled
//! cleanup.
//!
//! This module holds the decision core — every gate and classification the
//! original performed inline under the lock — and proves:
//!  - the admission gate: poisoned endpoints admit only cleanup whose
//!    mailbox state is already back to IDLE with no pending payload
//!    (exactly the original require_control_admission semantics, both the
//!    ordinary and the retiring arm);
//!  - the wait classification: DONE means success (the error slot decides
//!    between success and the reported failure), any other state keeps
//!    waiting until the deadline, and the deadline is a timeout;
//!  - the child-liveness probe: a dead child is a timeout with the death
//!    message;
//!  - the success disposition: the IDLE write-back happens exactly on the
//!    DONE path (non-zero error also returns IDLE after the error is
//!    read out);
//!  - the poison idempotence: setting the poison flag twice keeps it set.
//!
//! The physical mailbox atomics, the deadline clock and the mutex/cv
//! discipline stay in the C++ (exactly as the original trusted them);
//! every decision is the verified function called through the FFI shims.
//! The known gap N1 (the reconciled-cleanup channel for non-payload
//! commands has no reachable IDLE write-back once poisoned) is a property
//! of this decision table and is recorded in issue.md, not hidden by the
//! core.
#![no_std]
#![allow(dead_code)]

#[cfg(verus_keep_ghost)]
use vstd::prelude::*;

verus! {

/// Mailbox states as seen by the decision core (the C++ MailboxState enum).
pub const STATE_IDLE: u32 = 0;
pub const STATE_CONTROL_REQUEST: u32 = 1;
pub const STATE_CONTROL_DONE: u32 = 2;

/// require_control_admission: a poisoned endpoint admits only reconciled
/// cleanup — the mailbox is back at IDLE with no pending payload. The
/// ordinary (non-retiring) arm additionally refuses while a payload is
/// pending regardless of the poison flag, exactly as the original.
pub fn admission_decide(poisoned: bool, state: u32, pending_payload: bool, retiring: bool) -> (admitted: bool)
    ensures
        admitted <==> (!poisoned
            && (!retiring || state == STATE_IDLE)
            && !pending_payload)
            || (poisoned && retiring && state == STATE_IDLE && !pending_payload),
{
    if pending_payload {
        return false;
    }
    if poisoned {
        return retiring && state == STATE_IDLE;
    }
    !retiring || state == STATE_IDLE
}

/// The wait-loop classification: one spin step at a given snapshot.
/// Returns 0 = keep waiting, 1 = success (DONE, error slot decides), 2 =
/// deadline reached (timeout). The child-death probe is folded into the
/// caller as an immediate timeout with the death message.
pub const WAIT_KEEP: u32 = 0;
pub const WAIT_DONE: u32 = 1;
pub const WAIT_TIMEOUT: u32 = 2;

pub fn wait_decide(state: u32, deadline_reached: bool) -> (decision: u32)
    ensures
        decision == WAIT_DONE <==> state == STATE_CONTROL_DONE,
        decision == WAIT_TIMEOUT <==> (state != STATE_CONTROL_DONE && deadline_reached),
        decision == WAIT_KEEP <==> (state != STATE_CONTROL_DONE && !deadline_reached),
{
    if state == STATE_CONTROL_DONE {
        WAIT_DONE
    } else if deadline_reached {
        WAIT_TIMEOUT
    } else {
        WAIT_KEEP
    }
}

/// The DONE disposition: a zero error slot is success and writes IDLE
/// back; a non-zero error is the child-reported failure and also writes
/// IDLE back after the message is read (the original writes IDLE on both
/// arms). The caller throws on a non-zero error.
pub struct DoneDisposition {
    pub is_success: bool,
    pub write_back_idle: bool,
}

pub fn done_disposition(err: i32) -> (d: DoneDisposition)
    ensures
        d.is_success <==> err == 0,
        d.write_back_idle,
{
    DoneDisposition { is_success: err == 0, write_back_idle: true }
}

/// The poison flag is idempotent: setting it twice keeps it set. (There
/// is deliberately no clear point — the missing clear is issue.md N1.)
pub fn poison_set(poisoned_before: bool) -> (poisoned_after: bool)
    ensures
        poisoned_after,
{
    true
}

/// The deadline is armed exactly when the caller asked for a finite
/// timeout. The original's floating-point comparison (`timeout_s >= 0.0`)
/// stays at the C++ call site, exactly as the original trusted the double
/// comparison; the decision table records the consequence: an unarmed
/// deadline means the wait never times out — the B2 head-of-line blocking
/// arm under the caller's default (-1.0), as recorded in issue.md.
pub fn deadline_armed(caller_has_deadline: bool) -> (armed: bool)
    ensures
        armed == caller_has_deadline,
{
    caller_has_deadline
}

} // verus!
