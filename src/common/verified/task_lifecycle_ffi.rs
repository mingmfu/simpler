//! C ABI shims for the Verus-verified task-lifecycle decision core
//! (`task_lifecycle_core.rs`).
#![no_std]

use task_lifecycle_core::{
    claim_dispatch_decide, claim_failure_decide, claim_sets_debt, compact_decide,
    consume_gate_decide, decrement_decide, group_terminal_decide, mark_ready_decide,
    publish_decide, record_first_failure_decide,
};

#[no_mangle]
pub extern "C" fn simpler_task_mark_ready(state: u32, fanin_released: i32, fanin_count: i32) -> bool {
    mark_ready_decide(state, fanin_released, fanin_count)
}

#[no_mangle]
pub extern "C" fn simpler_task_consume_gate(released: i32, total: i32, state: u32) -> bool {
    if total < -1 || total == 0x7fffffff {
        return false; // out-of-band snapshot: never fire the gate
    }
    consume_gate_decide(released, total, state)
}

#[no_mangle]
pub extern "C" fn simpler_task_claim_failure(current: u32) -> u32 {
    claim_failure_decide(current)
}

#[no_mangle]
pub extern "C" fn simpler_task_claim_sets_debt(claim: u32) -> bool {
    claim_sets_debt(claim)
}

#[no_mangle]
pub extern "C" fn simpler_task_claim_dispatch(current: u32) -> bool {
    claim_dispatch_decide(current)
}

#[no_mangle]
pub extern "C" fn simpler_task_publish(current: u32, fanin_released: i32, fanin_count: i32) -> u32 {
    publish_decide(current, fanin_released, fanin_count)
}

#[no_mangle]
pub extern "C" fn simpler_task_group_terminal(terminal_count: i32, group_size: i32) -> bool {
    group_terminal_decide(terminal_count, group_size)
}

#[no_mangle]
pub extern "C" fn simpler_task_record_first_failure(has_failure: bool) -> bool {
    record_first_failure_decide(has_failure)
}

#[no_mangle]
pub extern "C" fn simpler_task_decrement(active: i32) -> u32 {
    decrement_decide(active)
}

#[no_mangle]
pub extern "C" fn simpler_task_compact(quiescent: bool, allocator_active: i32) -> bool {
    compact_decide(quiescent, allocator_active)
}
