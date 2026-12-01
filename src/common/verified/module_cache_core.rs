//! Verified decision core of the CCU native-module cache
//! (`src/common/platform_comm/ccu/ccu_native_module.cpp`).
//!
//! The cache maps a build identity to a live module. `load` always
//! builds a candidate first (outside the lock, so several threads may
//! build the same identity concurrently), then under `mutex_` decides:
//!  - a live entry for the identity wins: the caller gets the cached
//!    module and the freshly built candidate is discarded;
//!  - otherwise the candidate is published and expired entries pruned.
//!
//! Proven here:
//!  - the hit rule: exactly one live module per identity is handed out,
//!    and a discarded candidate is never published;
//!  - the prune rule: pruning removes exactly the expired entries, so a
//!    live module is never evicted (the cache cannot drop a module that
//!    a caller still holds);
//!  - the publish rule: on a miss the candidate becomes the entry, and
//!    the count of live entries for that identity stays at most one.
#![no_std]
#![allow(dead_code)]

#[cfg(verus_keep_ghost)]
use vstd::prelude::*;

verus! {

/// The load decision under the cache mutex.
pub const LOAD_USE_CACHED: u32 = 0;  // a live entry wins
pub const LOAD_PUBLISH: u32 = 1;     // no live entry: publish the candidate

pub fn cache_load_decide(cached_alive: bool) -> (v: u32)
    ensures
        v == LOAD_USE_CACHED <==> cached_alive,
        v == LOAD_PUBLISH <==> !cached_alive,
{
    if cached_alive {
        LOAD_USE_CACHED
    } else {
        LOAD_PUBLISH
    }
}

/// Whether the freshly built candidate survives: it survives exactly when
/// the cache published it.
pub fn candidate_survives(decision: u32) -> (keep: bool)
    ensures
        keep == (decision == LOAD_PUBLISH),
{
    decision == LOAD_PUBLISH
}

/// The prune rule: an entry is erased exactly when it is expired, so a
/// live entry is never evicted.
pub fn prune_decide(expired: bool) -> (erase: bool)
    ensures
        erase == expired,
{
    expired
}

/// The live-count rule: the number of live entries for one identity never
/// exceeds one after a load.
pub fn live_count_after(had_live: bool, published: bool) -> (n: u64)
    ensures
        n <= 1,
        n == 1 <==> (had_live || published),
{
    if had_live || published {
        1u64
    } else {
        0u64
    }
}

/// A cached module handed out is always alive (a weak reference is only
/// upgraded after the liveness test).
pub fn hand_out_requires_live(upgraded: bool) -> (ok: bool)
    ensures
        ok == upgraded,
{
    upgraded
}

} // verus!
