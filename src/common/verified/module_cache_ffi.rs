//! C ABI shims for the Verus-verified CCU module-cache core.
#![no_std]

use module_cache_core::{
    cache_load_decide, candidate_survives, hand_out_requires_live, live_count_after, prune_decide,
};

#[no_mangle]
pub extern "C" fn simpler_mc_load_decide(cached_alive: bool) -> u32 {
    cache_load_decide(cached_alive)
}

#[no_mangle]
pub extern "C" fn simpler_mc_candidate_survives(decision: u32) -> bool {
    candidate_survives(decision)
}

#[no_mangle]
pub extern "C" fn simpler_mc_prune(expired: bool) -> bool {
    prune_decide(expired)
}

#[no_mangle]
pub extern "C" fn simpler_mc_live_count(had_live: bool, published: bool) -> u64 {
    live_count_after(had_live, published)
}

#[no_mangle]
pub extern "C" fn simpler_mc_handout_ok(upgraded: bool) -> bool {
    hand_out_requires_live(upgraded)
}
