//! C ABI shims for the Verus-verified transport credit / exchange core
//! (`transport_credit_core.rs`).
#![no_std]

use transport_credit_core::{
    byte_credit_decide, credit_after_return, credit_return_decide, exchange_decide,
    poll_outbound_decide, shape_violation_is_fatal,
};

#[no_mangle]
pub extern "C" fn simpler_tp_byte_credit(frame_bytes: u64, max_bytes: u64, pending: u64) -> u32 {
    if pending > max_bytes {
        return 2; // corrupt budget: refuse
    }
    byte_credit_decide(frame_bytes, max_bytes, pending)
}

#[no_mangle]
pub extern "C" fn simpler_tp_credit_return(known: bool) -> bool {
    credit_return_decide(known)
}

#[no_mangle]
pub extern "C" fn simpler_tp_credit_after(pending: u64, settled: u64) -> u64 {
    if settled > pending {
        return 0;
    }
    credit_after_return(pending, settled)
}

#[no_mangle]
pub extern "C" fn simpler_tp_poll(has_frame: bool, has_timeout: bool, terminal: bool, closed: bool) -> u32 {
    poll_outbound_decide(has_frame, has_timeout, terminal, closed)
}

#[no_mangle]
pub extern "C" fn simpler_tp_exchange(
    is_done: bool, is_shutdown: bool, is_failed: bool, is_terminal: bool,
    shape_ok: bool, deadline: bool,
) -> u32 {
    exchange_decide(is_done, is_shutdown, is_failed, is_terminal, shape_ok, deadline)
}

#[no_mangle]
pub extern "C" fn simpler_tp_shape_fatal(is_done: bool, shape_ok: bool) -> bool {
    shape_violation_is_fatal(is_done, shape_ok)
}
