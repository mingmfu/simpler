//! C ABI shims for the Verus-verified comm_sim shared-memory decision
//! core (`comm_barrier_core.rs`).
#![no_std]

use comm_barrier_core::{
    barrier_arrival_decide, barrier_wait_decide, destroy_evacuate_decide,
};

#[no_mangle]
pub extern "C" fn simpler_comm_barrier_arrival(arrived: i64, nranks: i64) -> u32 {
    if nranks <= 0 {
        return 1; // waiter path: the caller's poll/timeout handles it
    }
    barrier_arrival_decide(arrived, nranks)
}

#[no_mangle]
pub extern "C" fn simpler_comm_barrier_wait(phase_advanced: bool) -> u32 {
    barrier_wait_decide(phase_advanced)
}

#[no_mangle]
pub extern "C" fn simpler_comm_destroy_evacuate(gone: i64, nranks: i64) -> u32 {
    if nranks <= 0 {
        return 0; // last path: unmap + unlink
    }
    destroy_evacuate_decide(gone, nranks)
}
