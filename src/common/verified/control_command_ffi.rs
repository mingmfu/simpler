//! C ABI shims for the Verus-verified control-command decision core
//! (`control_command_core.rs`) — the B2-risk path of LocalMailboxEndpoint.
//!
//! Trust boundary (identical in shape to the original): the mailbox
//! atomics, the deadline clock and the mutex discipline stay in the C++;
//! every admission/wait/disposition/poison decision is the verified
//! function here.
#![no_std]

use control_command_core::{DoneDisposition, admission_decide, done_disposition};
use control_command_core::{wait_decide, poison_set, deadline_armed, STATE_CONTROL_DONE};
use control_command_core::{WAIT_DONE, WAIT_KEEP, WAIT_TIMEOUT};

#[repr(C)]
pub struct SimplerControlDone {
    pub is_success: u32,
    pub write_back_idle: u32,
}

#[no_mangle]
pub extern "C" fn simpler_control_admission(
    poisoned: bool,
    state: u32,
    pending_payload: bool,
    retiring: bool,
) -> bool {
    admission_decide(poisoned, state, pending_payload, retiring)
}

#[no_mangle]
pub extern "C" fn simpler_control_wait_decide(state: u32, deadline_reached: bool) -> u32 {
    wait_decide(state, deadline_reached)
}

#[no_mangle]
pub extern "C" fn simpler_control_done_disposition(err: i32) -> SimplerControlDone {
    let DoneDisposition { is_success, write_back_idle } = done_disposition(err);
    SimplerControlDone {
        is_success: if is_success { 1 } else { 0 },
        write_back_idle: if write_back_idle { 1 } else { 0 },
    }
}

#[no_mangle]
pub extern "C" fn simpler_control_poison_set(_poisoned_before: bool) -> bool {
    poison_set(_poisoned_before)
}

/// Idempotence marker for the C++ poison store: the flag is set-only
/// (there is deliberately no clear point — the missing clear is the
/// recorded N1 gap, not hidden here).
#[no_mangle]
pub extern "C" fn simpler_control_poison_set_before_store() {}

#[no_mangle]
pub extern "C" fn simpler_control_deadline_armed(caller_has_deadline: bool) -> bool {
    deadline_armed(caller_has_deadline)
}

// State mirrors for the C++ caller (kept in one place to avoid drift).
#[no_mangle]
pub extern "C" fn simpler_control_state_done() -> u32 {
    STATE_CONTROL_DONE
}

#[no_mangle]
pub extern "C" fn simpler_control_wait_done() -> u32 {
    WAIT_DONE
}

#[no_mangle]
pub extern "C" fn simpler_control_wait_keep() -> u32 {
    WAIT_KEEP
}

#[no_mangle]
pub extern "C" fn simpler_control_wait_timeout() -> u32 {
    WAIT_TIMEOUT
}
