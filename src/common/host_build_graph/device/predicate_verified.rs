//! Address resolution for a relocated dispatch predicate in an AICPU graph.
#![no_std]
#[cfg(verus_keep_ghost)]
use vstd::prelude::*;

#[cfg_attr(verus_keep_ghost, verus_spec(r =>
    ensures
        r.0 == (1 <= op <= 6 && (width == 1 || width == 2 || width == 4 || width == 8)
            && declared as int == width as int && offset < extent
            && base as int + (start as int + offset as int) * width as int + (width as int - 1) <= u64::MAX),
        r.0 ==> r.1 as int == base as int + (start as int + offset as int) * width as int,
        !r.0 ==> r.1 == 0,
))]
fn resolve(
    op: u8, declared: u8, width: u64, base: u64, start: u64, offset: u64, extent: u64,
) -> (bool, u64) {
    if op < 1 || op > 6 || !(width == 1 || width == 2 || width == 4 || width == 8)
        || declared as u64 != width || offset >= extent {
        return (false, 0);
    }
    let Some(index) = start.checked_add(offset) else { return (false, 0) };
    let Some(bytes) = index.checked_mul(width) else { return (false, 0) };
    let Some(address) = base.checked_add(bytes) else { return (false, 0) };
    if width - 1 > u64::MAX - address { return (false, 0); }
    (true, address)
}

#[repr(C)]
pub struct PredicateAddress {
    addr: u64,
    valid: u64,
}

#[no_mangle]
pub extern "C" fn simpler_graph_predicate_address(
    op: u8, declared: u8, width: u64, base: u64, start: u64, offset: u64, extent: u64,
) -> PredicateAddress {
    let (valid, addr) = resolve(op, declared, width, base, start, offset, extent);
    PredicateAddress { addr, valid: valid as u64 }
}
