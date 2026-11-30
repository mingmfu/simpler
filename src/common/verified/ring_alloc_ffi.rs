//! C ABI shims for the Verus-verified ring-allocator decision core
//! (`ring_alloc_core.rs`).
//!
//! Trust boundary (identical in shape to the original): the mmap region,
//! the per-ring mu/cv, the two-phase alloc lock order and the shutdown
//! atomic stay in the C++; every bump / wait / release / advance / reset
//! decision is the verified function here.
#![no_std]

use ring_alloc_core::{
    advance_step, bump_decide, release_decide, reset_gate_decide, space_wait_decide,
};

#[repr(C)]
pub struct SimplerBumpResult {
    pub outcome: u32,  // 0 forward, 1 wrap, 2 full
    pub new_top: u64,
    pub ptr_offset: u64,
}

#[no_mangle]
pub extern "C" fn simpler_ring_bump_decide(
    top: u64,
    tail: u64,
    size: u64,
    aligned: u64,
) -> SimplerBumpResult {
    // Caller contract: the window invariant holds under ring.mu and sizes
    // are physical mmap sizes; the guards keep the verified core's
    // precondition honest on any violation.
    if size > 0x7fffffffffffffff || tail > size || (top > size && top >= tail) {
        return SimplerBumpResult { outcome: 2, new_top: top, ptr_offset: 0 };
    }
    let (outcome, new_top, ptr_offset) = bump_decide(top, tail, size, aligned);
    SimplerBumpResult { outcome, new_top, ptr_offset }
}

#[no_mangle]
pub extern "C" fn simpler_ring_space_wait_decide(bump_ok: bool, shutdown: bool, deadline_reached: bool) -> u32 {
    space_wait_decide(bump_ok, shutdown, deadline_reached)
}

#[no_mangle]
pub extern "C" fn simpler_ring_release_decide(in_range: bool, already_released: bool) -> bool {
    release_decide(in_range, already_released)
}

#[repr(C)]
pub struct SimplerAdvanceResult {
    pub may_step: u32,
    pub new_last_alive: u64,
}

#[no_mangle]
pub extern "C" fn simpler_ring_advance_step(
    last_alive: u64,
    released_len: u64,
    next_released: bool,
) -> SimplerAdvanceResult {
    if released_len > 0x7fffffffffffffff {
        return SimplerAdvanceResult { may_step: 0, new_last_alive: last_alive };
    }
    let (may_step, new_last_alive) = advance_step(last_alive, released_len, next_released);
    SimplerAdvanceResult {
        may_step: if may_step { 1 } else { 0 },
        new_last_alive,
    }
}

#[no_mangle]
pub extern "C" fn simpler_ring_reset_gate(last_alive: u64, released_len: u64) -> bool {
    reset_gate_decide(last_alive, released_len)
}
