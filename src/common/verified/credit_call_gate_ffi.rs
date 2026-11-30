//! C ABI shims for the Verus-verified CreditCallGate decision core
//! (`credit_call_gate_core.rs`).
//!
//! Trust boundary (same shape as the C++ original): the C++ gate still owns
//! its mutex and its two condition variables; these shims only move the
//! core value's pointer across the language edge, and every state/count
//! decision is the verified function from the core module. Callers invoke
//! each shim under the C++ gate mutex, exactly where the original performed
//! the same updates inline.
//!
//! The core is a #[repr(C)] value embedded in the C++ gate struct; no heap
//! handle is involved.
#![no_std]

use credit_call_gate_core::{CreditGateCore, ADMIT_CANCEL, ADMIT_ORDINARY};
use credit_call_gate_core::{CLOSE_ALREADY_DETACHED, CLOSE_BECAME_OWNER, CLOSE_FOLLOWER_WAIT};
use credit_call_gate_core::{cancel_release, call_return, close_finish, close_start, try_admit};

#[no_mangle]
pub extern "C" fn simpler_credit_gate_core_init(core: *mut CreditGateCore) {
    unsafe {
        (*core).state = 0;
        (*core).calls = 0;
    }
}

#[no_mangle]
pub extern "C" fn simpler_credit_gate_try_admit(core: *mut CreditGateCore, kind: u32) -> bool {
    unsafe {
        if kind > ADMIT_CANCEL {
            return false;
        }
        try_admit(&mut *core, kind)
    }
}

#[no_mangle]
pub extern "C" fn simpler_credit_gate_call_return(core: *mut CreditGateCore) -> bool {
    unsafe { call_return(&mut *core) }
}

#[no_mangle]
pub extern "C" fn simpler_credit_gate_close_start(core: *mut CreditGateCore) -> u32 {
    unsafe { close_start(&mut *core) }
}

#[no_mangle]
pub extern "C" fn simpler_credit_gate_cancel_release(core: *mut CreditGateCore) {
    unsafe { cancel_release(&mut *core) }
}

#[no_mangle]
pub extern "C" fn simpler_credit_gate_close_finish(core: *mut CreditGateCore) {
    unsafe { close_finish(&mut *core) }
}
