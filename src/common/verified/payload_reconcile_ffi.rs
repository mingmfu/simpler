//! C ABI shims for the Verus-verified control-payload reconcile core
//! (`payload_reconcile_core.rs`).
#![no_std]

use payload_reconcile_core::{
    payload_reconcile_decide, payload_retire_decide, payload_wait_exn_decide,
};

#[no_mangle]
pub extern "C" fn simpler_payload_reconcile(pending: bool, same_command: bool, retiring: bool) -> u32 {
    payload_reconcile_decide(pending, same_command, retiring)
}

#[no_mangle]
pub extern "C" fn simpler_payload_wait_exn(mailbox_idle: bool) -> u32 {
    payload_wait_exn_decide(mailbox_idle)
}

#[no_mangle]
pub extern "C" fn simpler_payload_retire(child_dead: bool, done: bool) -> u32 {
    payload_retire_decide(child_dead, done)
}
