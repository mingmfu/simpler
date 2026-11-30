//! C ABI shims for the Verus-verified completion gate
//! (`completion_gate_verified.rs`).
//!
//! Trust boundary (honest and identical in shape to the C++ original's
//! pointer discipline): these shims only move a reference across the
//! language edge and perform the one heap allocation; they are not part of
//! the Verus verification unit. The protocol invariants are fully proven
//! inside `CompletionGateVerus` (verified with `verus --no-cheating`); the
//! shims rely on the create/destroy contract and the caller's lifetime
//! discipline, exactly as the C++ header did.
//!
//! Opaque-handle FFI: the caller owns the pointer returned by
//! `simpler_completion_gate_create` and passes the same pointer back to the
//! other entry points; `simpler_completion_gate_destroy` releases it.
//! `create` returns null when thread_count < 1 (out-of-contract input; the
//! Verus core's `new` requires thread_count >= 1).
use std::boxed::Box;

use completion_gate_verified::CompletionGateVerus;

#[no_mangle]
pub extern "C" fn simpler_completion_gate_create(thread_count: i32) -> *mut CompletionGateVerus {
    if thread_count < 1 {
        return std::ptr::null_mut();
    }
    Box::into_raw(Box::new(CompletionGateVerus::new(thread_count)))
}

#[no_mangle]
pub extern "C" fn simpler_completion_gate_arrive(p: *const CompletionGateVerus) -> bool {
    unsafe { (*p).arrive() }
}

#[no_mangle]
pub extern "C" fn simpler_completion_gate_publish_ready(p: *const CompletionGateVerus) -> bool {
    unsafe { (*p).publish_ready() }
}

#[no_mangle]
pub extern "C" fn simpler_completion_gate_claim_cleanup(p: *const CompletionGateVerus) -> bool {
    unsafe { (*p).claim_cleanup() }
}

#[no_mangle]
pub extern "C" fn simpler_completion_gate_destroy(p: *mut CompletionGateVerus) {
    if p.is_null() {
        return;
    }
    unsafe { drop(Box::from_raw(p)) }
}
