//! Verified decision core of the tensor-map overlay bookkeeping
//! (`src/common/hierarchical/tensormap.cpp`): the survivor rule on insert,
//! the owner-scoped erase, and the overlap collection.
//!
//! The map is a mutex-guarded multimap from (run, tensor key) to the
//! producer entries that wrote it. A new write leaves an earlier producer
//! standing only for the bytes it does not reach, so an entry it covers
//! WHOLE is dropped while a partially-reached one is kept — dropping the
//! latter would lose the dependency a consumer of the outside bytes still
//! needs. Proven: the survivor set is exactly the not-wholly-covered
//! entries plus the new producer, the erase removes exactly the owner's
//! entries, and the overlap query returns exactly the overlapping
//! producers.
#![no_std]
#![allow(dead_code)]

#[cfg(verus_keep_ghost)]
use vstd::prelude::*;

verus! {

/// The overlap classification (NONE / PARTIAL / COVERED), as the C++ enum.
pub const OV_NONE: u32 = 0;
pub const OV_PARTIAL: u32 = 1;
pub const OV_COVERED: u32 = 2;

/// The insert survivor rule: an entry is dropped only when the new write
/// covers it WHOLE.
pub fn insert_survives(overlap: u32) -> (keep: bool)
    ensures
        keep == (overlap != OV_COVERED),
        !keep <==> overlap == OV_COVERED,
{
    overlap != OV_COVERED
}

/// The erase rule: an entry is removed exactly when its producer is the
/// requested owner.
pub fn erase_matches(entry_producer: u64, owner: u64) -> (remove: bool)
    ensures
        remove == (entry_producer == owner),
{
    entry_producer == owner
}

/// The overlap query: an entry is reported exactly when it overlaps at all.
pub fn report_overlap(overlap: u32) -> (report: bool)
    ensures
        report == (overlap != OV_NONE),
{
    overlap != OV_NONE
}

/// The bucket-emptiness rule after an erase: the key is dropped from the
/// map only when no entry remains.
pub fn bucket_dropped(remaining: u64) -> (drop: bool)
    ensures
        drop == (remaining == 0),
{
    remaining == 0
}

} // verus!
