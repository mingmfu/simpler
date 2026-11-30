//! Verified decision core of `CreditCallGate` (src/common/worker/credit_call_gate.h).
//!
//! The gate guards the runtime's diagnostic credit entries across a
//! `dlclose`: callers take a lease (`CreditCall`), and teardown proves every
//! lease has returned before detaching the function-pointer targets.
//!
//! This module holds the *decision core*: every state transition and count
//! update that the original performed inside `gate.mu` — admission
//! (`CreditCall` construction), lease release (destruction), the close
//! claim/election, the owner's cancel-lease accounting and the final detach.
//! The physical mutex and the two condition variables (idle / settled) stay
//! on the C++ side, guarding access to this core exactly as before; the
//! original trusted the platform mutex and so does the wrapper, but every
//! decision that crosses the lock is now the verified function called here.
//!
//! Encoding (#[repr(C)] value embedded in the C++ gate struct, updated
//! under the C++ mutex through the FFI shims in credit_call_gate_ffi.rs):
//!   state : 0 = Open, 1 = Closing, 2 = Detached (monotone, one-way)
//!   calls : in-flight admitted calls plus one while the owner's cancel
//!           callback executes (the owner-lease of the original).
//!
//! Properties proven here (with the caller-side discipline each FFI call
//! happens under the C++ mutex):
//!  - the state encoding is monotone: no function moves it backwards, and
//!    only `close_start` moves 0 -> 1, only `close_finish` moves 1 -> 2;
//!  - therefore at most one caller ever wins the close (the second sees
//!    Closing and becomes a follower), and detach happens at most once;
//!  - admission is refused after Detached, and Ordinary admission is refused
//!    during Closing while Cancel admission stays available (the original's
//!    cancellation exemption);
//!  - calls never underflow: every decrement is paired with a live
//!    admission or lease;
//!  - Detached implies zero in-flight calls, which is exactly what makes
//!    the `dlclose` safe: no admitted frame survives past detach.
#![no_std]
#![allow(dead_code)]

#[cfg(verus_keep_ghost)]
use vstd::prelude::*;

verus! {

/// State values of the gate.
pub const STATE_OPEN: u32 = 0;
pub const STATE_CLOSING: u32 = 1;
pub const STATE_DETACHED: u32 = 2;

/// Admission kinds: which callers may be admitted during Closing.
pub const ADMIT_ORDINARY: u32 = 0;
pub const ADMIT_CANCEL: u32 = 1;

/// Close outcomes of `close_start`.
pub const CLOSE_BECAME_OWNER: u32 = 0;
pub const CLOSE_FOLLOWER_WAIT: u32 = 1;
pub const CLOSE_ALREADY_DETACHED: u32 = 2;

/// The decision core state, embedded by value in the C++ gate. `calls` is
/// the original's unsigned count; its arithmetic is wrapping and its
/// admitted/decremented pairing is a caller discipline (the RAII shape of
/// CreditCall: only an admitted call returns), exactly as in the C++
/// original.
#[repr(C)]
pub struct CreditGateCore {
    pub state: u32,
    pub calls: u32,
}

impl CreditGateCore {
    pub open spec fn wf(&self) -> bool {
        &&& self.state <= STATE_DETACHED
        &&& (self.state == STATE_DETACHED ==> self.calls == 0)
    }
}

/// Admission decision (`CreditCall` construction under the mutex).
///
/// Detached refuses everything; Closing refuses Ordinary but admits Cancel
/// (the original's cancellation exemption); Open admits both. An admitted
/// call consumes one lease from the count.
pub fn try_admit(core: &mut CreditGateCore, kind: u32) -> (allowed: bool)
    requires
        old(core).wf(),
        old(core).calls <= 0x7ffffffd,
        kind <= ADMIT_CANCEL,
    ensures
        final(core).wf(),
        allowed <==> (old(core).state != STATE_DETACHED
            && (old(core).state == STATE_OPEN || kind == ADMIT_CANCEL)),
        allowed ==> final(core).state == old(core).state
            && final(core).calls == old(core).calls + 1,
        !allowed ==> final(core).state == old(core).state
            && final(core).calls == old(core).calls,
{
    if core.state == STATE_DETACHED {
        return false;
    }
    if core.state == STATE_CLOSING && kind == ADMIT_ORDINARY {
        return false;
    }
    core.calls = core.calls + 1;
    true
}

/// Lease release (`CreditCall` destruction under the mutex).
///
/// Returns whether the waiter predicate `calls == 0` became true, which is
/// the original's signal to notify the draining owner. Requires a live
/// lease: the destructor only runs for admitted calls.
pub fn call_return(core: &mut CreditGateCore) -> (notify_idle: bool)
    requires
        old(core).wf(),
        old(core).calls >= 1,
    ensures
        final(core).wf(),
        final(core).state == old(core).state,
        final(core).calls == old(core).calls - 1,
        notify_idle <==> final(core).calls == 0,
{
    core.calls = core.calls.wrapping_sub(1);
    core.calls == 0
}

/// The close election (`close_credit_gate` entry under the mutex).
///
/// At most one caller ever becomes the owner: this is the only function
/// that moves state to Closing, and only from Open; a second closer sees
/// Closing and waits on settled like every later follower. Detached is a
/// no-op success (CloseOutcome::Already in the original).
pub fn close_start(core: &mut CreditGateCore) -> (outcome: u32)
    requires
        old(core).wf(),
        old(core).calls <= 0x7ffffffd,
    ensures
        final(core).wf(),
        old(core).state <= final(core).state <= STATE_DETACHED,
        outcome == CLOSE_BECAME_OWNER
            ==> old(core).state == STATE_OPEN && final(core).state == STATE_CLOSING
                && final(core).calls == old(core).calls + 1,
        outcome == CLOSE_FOLLOWER_WAIT
            ==> final(core).state == old(core).state
                && final(core).calls == old(core).calls,
        outcome == CLOSE_ALREADY_DETACHED
            ==> final(core).state == old(core).state
                && final(core).calls == old(core).calls,
{
    if core.state == STATE_DETACHED {
        return CLOSE_ALREADY_DETACHED;
    }
    if core.state == STATE_CLOSING {
        return CLOSE_FOLLOWER_WAIT;
    }
    // Take the owner lease: the cancel callback is counted like any other
    // call so a concurrent drain can never observe zero mid-cancel.
    core.state = STATE_CLOSING;
    core.calls = core.calls + 1;
    CLOSE_BECAME_OWNER
}

/// The owner releases its cancel lease after the callback returned.
///
/// Requires the owner's lease (state Closing, one outstanding count).
pub fn cancel_release(core: &mut CreditGateCore)
    requires
        old(core).wf(),
        old(core).state == STATE_CLOSING,
        old(core).calls >= 1,
    ensures
        final(core).wf(),
        final(core).state == old(core).state,
        final(core).calls == old(core).calls - 1,
{
    core.calls = core.calls - 1;
}

/// The final detach (`close_credit_gate` tail under the mutex).
///
/// Only the owner reaches here, and only after the idle wait observed
/// `calls == 0` (the C++ condition predicate; the requirement below is the
/// decision-core face of that wait). Detached implies zero in-flight
/// calls, which is the property that makes the following `dlclose` safe.
pub fn close_finish(core: &mut CreditGateCore)
    requires
        old(core).wf(),
        old(core).state == STATE_CLOSING,
        old(core).calls == 0,
    ensures
        final(core).wf(),
        final(core).state == STATE_DETACHED,
        final(core).calls == 0,
{
    core.state = STATE_DETACHED;
}

} // verus!
