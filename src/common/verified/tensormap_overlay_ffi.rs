//! C ABI shims for the Verus-verified tensor-map overlay core.
#![no_std]

use tensormap_overlay_core::{bucket_dropped, erase_matches, insert_survives, report_overlap};

#[no_mangle]
pub extern "C" fn simpler_tm_insert_survives(overlap: u32) -> bool {
    insert_survives(overlap)
}

#[no_mangle]
pub extern "C" fn simpler_tm_erase_matches(entry_producer: u64, owner: u64) -> bool {
    erase_matches(entry_producer, owner)
}

#[no_mangle]
pub extern "C" fn simpler_tm_report_overlap(overlap: u32) -> bool {
    report_overlap(overlap)
}

#[no_mangle]
pub extern "C" fn simpler_tm_bucket_dropped(remaining: u64) -> bool {
    bucket_dropped(remaining)
}
