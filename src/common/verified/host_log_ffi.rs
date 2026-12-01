//! C ABI shims for the Verus-verified host_log queue core
//! (`host_log_core.rs`).
#![no_std]

use host_log_core::{
    admit_decide, claim_outcome_decide, claim_step_decide, token_retain_decide, wake_gap_decide,
};

#[no_mangle]
pub extern "C" fn simpler_log_claim_step(sequence: u64, position: u64) -> u32 {
    claim_step_decide(sequence, position)
}

#[no_mangle]
pub extern "C" fn simpler_log_claim_outcome(won: bool) -> u32 {
    claim_outcome_decide(won)
}

#[no_mangle]
pub extern "C" fn simpler_log_admit(has_sink: bool, sink_owned: bool, fits: bool) -> u32 {
    admit_decide(has_sink, sink_owned, fits)
}

#[no_mangle]
pub extern "C" fn simpler_log_wake_gap(popped: bool, stopping: bool, queue_empty: bool) -> u32 {
    wake_gap_decide(popped, stopping, queue_empty)
}

#[no_mangle]
pub extern "C" fn simpler_log_token_retain(popped: bool, had_token: bool) -> u64 {
    token_retain_decide(popped, had_token)
}
