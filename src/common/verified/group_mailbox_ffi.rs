//! C ABI shims for the Verus-verified MPI-group batch-rendezvous decision
//! core (`group_mailbox_core.rs`).
//!
//! Trust boundary (identical in shape to the original): the cv/lane/futex
//! protocol, the nested lock order and the frame storage stay in the C++;
//! every join/election/timeout/reset/reply decision is the verified
//! function here.
#![no_std]

use group_mailbox_core::{
    batch_join_decide, departed_reset_decide, leader_elect, reply_pick_decide,
    timeout_branch_decide, withdraw_teardown_decide,
};

#[no_mangle]
pub extern "C" fn simpler_group_batch_join(
    batch_active: bool,
    batch_slot: u64,
    task_slot: u64,
    frames_len: u64,
    world_size: u64,
    rank_frame_empty: bool,
) -> u32 {
    batch_join_decide(batch_active, batch_slot, task_slot, frames_len, world_size, rank_frame_empty)
}

#[no_mangle]
pub extern "C" fn simpler_group_leader_elect(arrived_next: u64, world_size: u64) -> bool {
    leader_elect(arrived_next, world_size)
}

#[no_mangle]
pub extern "C" fn simpler_group_timeout_branch(done: bool, leader_running: bool) -> u32 {
    timeout_branch_decide(done, leader_running)
}

#[no_mangle]
pub extern "C" fn simpler_group_withdraw_teardown(arrived_after: u64) -> bool {
    withdraw_teardown_decide(arrived_after)
}

#[no_mangle]
pub extern "C" fn simpler_group_departed_reset(departed_next: u64, world_size: u64) -> bool {
    departed_reset_decide(departed_next, world_size)
}

#[no_mangle]
pub extern "C" fn simpler_group_reply_pick(replies_len: u64, world_size: u64, target_rank: u64) -> bool {
    reply_pick_decide(replies_len, world_size, target_rank)
}
