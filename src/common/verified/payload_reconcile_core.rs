//! Verified decision core of the control-payload reconcile path
//! (`LocalMailboxEndpoint::control_payload` /
//! `check_control_payload_retired`, worker_manager.cpp:2119-2163 — the
//! payload half of the B2 risk path).
//!
//! The reconcile decision: a new control-payload call arriving while a
//! payload is already pending must be the SAME command (sub_cmd, exact
//! byte-for-byte request) under the retiring flag — anything else is the
//! "reconcile the original timed-out command" refusal. With no pending
//! payload the ordinary admission gate applies and the payload is
//! staged. The wait-side exception handling keeps the payload pending
//! exactly when the mailbox did NOT settle back to IDLE (the timeout
//! keeps it; a settled mailbox drops it).
//!
//! The retirement path: a pending payload with a proven child death is
//! dropped unconditionally (the exit ends payload access); otherwise
//! the retirement refuses while the command is unresolved (not DONE) —
//! closing may discard a completed ALLOCATE reply whose storage belongs
//! to the child — and the DONE case waits (deadline 0) then drops.
#![no_std]
#![allow(dead_code)]

#[cfg(verus_keep_ghost)]
use vstd::prelude::*;

verus! {

/// The reconcile decision (control_payload's pending-payload arm).
///
/// `same_command` bundles the three equality checks the C++ performs:
/// sub_cmd equality, size equality and the byte-for-byte request
/// equality. `retiring` is the caller's reconciled-cleanup flag.
pub const RECONCILE_REFUSE: u32 = 0; // throw: reconcile the original
pub const RECONCILE_RETRY: u32 = 1;  // same command: fall through to wait

pub fn payload_reconcile_decide(
    pending: bool,
    same_command: bool,
    retiring: bool,
) -> (decision: u32)
    ensures
        decision == RECONCILE_RETRY
            <==> (pending && same_command && retiring),
        decision == RECONCILE_REFUSE
            <==> !(pending && same_command && retiring),
{
    if pending && same_command && retiring {
        RECONCILE_RETRY
    } else {
        RECONCILE_REFUSE
    }
}

/// The wait-side exception disposition: on the timeout path the payload
/// stays pending exactly when the mailbox did not settle to IDLE.
pub const EXN_KEEP: u32 = 0;   // mailbox not IDLE: keep the payload
pub const EXN_DROP: u32 = 1;   // mailbox settled IDLE: drop it

pub fn payload_wait_exn_decide(mailbox_idle: bool) -> (disposition: u32)
    ensures
        disposition == EXN_DROP <==> mailbox_idle,
        disposition == EXN_KEEP <==> !mailbox_idle,
{
    if mailbox_idle {
        EXN_DROP
    } else {
        EXN_KEEP
    }
}

/// The retirement path decision (check_control_payload_retired):
/// - a proven child death drops the pending payload unconditionally;
/// - no death and the command unresolved (not DONE): refuse (throw);
/// - DONE: wait with the zero deadline then drop (the wait's own
///   exception path decides the drop, same as EXN_KEEP/EXN_DROP above).
pub const RETIRE_DROP: u32 = 0;   // proven exit: drop
pub const RETIRE_REFUSE: u32 = 1; // unresolved: refuse
pub const RETIRE_WAIT: u32 = 2;   // DONE: wait (deadline 0) then drop

pub fn payload_retire_decide(child_dead: bool, done: bool) -> (decision: u32)
    ensures
        decision == RETIRE_DROP <==> child_dead,
        decision == RETIRE_WAIT <==> (!child_dead && done),
        decision == RETIRE_REFUSE <==> (!child_dead && !done),
{
    if child_dead {
        RETIRE_DROP
    } else if done {
        RETIRE_WAIT
    } else {
        RETIRE_REFUSE
    }
}

} // verus!
