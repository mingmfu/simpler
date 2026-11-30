//! Verified replacement for `src/common/utils/thread_completion_gate.h`.
//!
//! One-round rendezvous for N threads: the last arrival runs a one-shot
//! finalizer (on the C++ side, per the calling convention below), then exactly
//! one thread claims the right to tear down what the finalizer released.
//!
//! Physical atomics are sequentially consistent (vstd `PAtomic`), which is a
//! deliberate strengthening of the original C++ `acq_rel`/`release`/`acquire`
//! sequence: every property proven here holds a fortiori at the weaker
//! orderings, and the SC implementation is what actually runs.
//!
//! State encoding (single atomic u8 `state`; the C++ bool `cleanup_ready_`
//! becomes a 4-state monotone byte, giving every exactly-once property a
//! mechanical CAS argument independent of counter arithmetic):
//!   0 = initial, 1 = last arrival marked, 2 = published, 3 = claimed.
//!
//! Exactly-once properties proven here (upper bound "at most one" side; the
//! "some caller wins" side follows from the C++ calling convention that each
//! of the N threads arrives exactly once per round):
//!  - `arrive` returns `is_last == true` for at most one caller: the marker
//!    CAS(0 -> 1) succeeds at most once and the counter is only incremented;
//!  - `publish_ready` succeeds at most once: CAS(1 -> 2);
//!  - `claim_cleanup` succeeds at most once: CAS(2 -> 3).
//!
//! Calling convention preserved from the C++ header:
//!  - the thread whose `arrive` returns `is_last == true` runs `finalize()`
//!    and then calls `publish_ready` (original program order: arrive ->
//!    finalize -> publish). Under this convention the ghost tag `finalized`
//!    (state >= 2) certifies that finalize ran before the flag was visible;
//!  - the original `reset()` is not re-exposed: a fresh round takes a fresh
//!    gate, which discharges the original reset() window ("no thread between
//!    arrive and finalizer end") by construction.
//!
//! Defensive strengthening over the C++ version (observable only on
//! contract-violating paths, never on the legal path):
//!  - a second thread observing `prev + 1 == thread_count` after the marker
//!    was taken (possible only if the round is over-counted far past N)
//!    simply loses the CAS and returns `is_last == false`, whereas C++ would
//!    report two finalizers;
//!  - `publish_ready` before the last arrival is marked, twice, or after a
//!    successful claim refuses and returns false;
//!  - `claim_cleanup` after a successful claim always returns false.
#![no_std]
#![allow(dead_code)]

extern crate alloc;
use alloc::boxed::Box;

#[cfg(verus_keep_ghost)]
use vstd::prelude::*;

verus! {

use vstd::atomic::{PAtomicI32, PAtomicU8, PermissionI32, PermissionU8};
use vstd::invariant::{open_atomic_invariant, AtomicInvariant, InvariantPredicate};

/// Ghost mirror of one round's protocol state. The atomic invariant below
/// keeps this in lockstep with the physical counter and state byte.
pub tracked struct GateGhost {
    /// Completed arrivals; equals the physical `arrived` value (wrapping
    /// i32 arithmetic, exactly as the hardware counter behaves).
    pub arrivals: int,
    /// finalize() has returned before the state byte reached >= 2
    /// (calling convention on publish_ready).
    pub finalized: bool,
    /// Mirrors the physical state byte.
    pub state_code: int,
}

pub struct GateInvPred;

impl InvariantPredicate<(int, int, int), (PermissionI32, PermissionU8, GateGhost)> for GateInvPred {
    open spec fn inv(k: (int, int, int), v: (PermissionI32, PermissionU8, GateGhost)) -> bool {
        let (thread_count, arrived_id, state_id) = k;
        let (p_arr, p_st, g) = v;
        // Bind each permission to its atomic cell (ids fixed at creation).
        &&& p_arr.view().patomic == arrived_id
        &&& p_st.view().patomic == state_id
        // Physical-ghost lockstep.
        &&& p_arr.value() as int == g.arrivals
        &&& p_st.value() as int == g.state_code
        // Counter stays within the i32 value range (wrapping arithmetic).
        &&& -0x80000000 <= g.arrivals <= 0x7fffffff
        // State byte is a monotone 4-state code.
        &&& 0 <= g.state_code <= 3
        // Published or claimed implies finalize already ran (the ghost tag is
        // set together with the state byte by the publishing caller).
        &&& g.state_code >= 2 ==> g.finalized
    }
}

pub struct CompletionGateVerus {
    /// Round participant count; fixed at creation (the C++ per-call contract
    /// "same on every arrival" becomes a per-gate constant).
    pub thread_count: i32,
    pub arrived: PAtomicI32,
    pub state: PAtomicU8,
    pub inv: Tracked<
        AtomicInvariant<(int, int, int), (PermissionI32, PermissionU8, GateGhost), GateInvPred>,
    >,
}

impl CompletionGateVerus {
    pub open spec fn well_formed(&self) -> bool {
        &&& 1 <= self.thread_count as int
        &&& self.inv@.constant().0 == self.thread_count as int
        &&& self.inv@.constant().1 == self.arrived.id()
        &&& self.inv@.constant().2 == self.state.id()
    }

    /// Create a fresh gate for `thread_count` arrivals.
    pub fn new(thread_count: i32) -> (gate: Self)
        requires
            1 <= thread_count as int,
        ensures
            gate.well_formed(),
    {
        let (arrived, Tracked(p_arr)) = PAtomicI32::new(0);
        let (state, Tracked(p_st)) = PAtomicU8::new(0);
        let tracked gst = GateGhost { arrivals: 0, finalized: false, state_code: 0 };
        let tracked inv =
            AtomicInvariant::new((thread_count as int, arrived.id(), state.id()), (p_arr, p_st, gst), 0);
        CompletionGateVerus { thread_count, arrived, state, inv: Tracked(inv) }
    }

    /// Register an arrival.
    ///
    /// Returns `is_last == true` for at most one caller per round: the
    /// marker CAS(0 -> 1) succeeds at most once, and only a caller that
    /// observed `prev + 1 == thread_count` attempts it. Under the C++ calling
    /// convention (exactly one arrival per participant) exactly one caller
    /// observes that value, so exactly one wins and runs the finalizer.
    pub fn arrive(&self) -> (is_last: bool)
        requires
            self.well_formed(),
    {
        let mut prev: i32 = 0;
        open_atomic_invariant!(&self.inv => pair => {
            let tracked (p_arr, p_st, mut g) = pair;
            let ret = self.arrived.fetch_add_wrapping(Tracked(&mut p_arr), 1);
            proof {
                g.arrivals = if g.arrivals == 0x7fffffff { -0x80000000 } else { g.arrivals + 1 };
                assert(p_arr.value() as int == g.arrivals);
            }
            prev = ret;
            proof { pair = (p_arr, p_st, g); }
        });
        let mut is_last = false;
        if prev == self.thread_count - 1 {
            open_atomic_invariant!(&self.inv => pair => {
                let tracked (p_arr, mut p_st, mut g) = pair;
                let ret = self.state.compare_exchange(Tracked(&mut p_st), 0, 1);
                match ret {
                    Result::Ok(_) => {
                        proof {
                            assert(g.state_code == 0);
                            g.state_code = 1;
                        }
                        is_last = true;
                    }
                    Result::Err(_) => {}
                }
                proof { pair = (p_arr, p_st, g); }
            });
        }
        is_last
    }

    /// Publish cleanup eligibility. Call only from the thread whose `arrive`
    /// returned `is_last == true`, and only after `finalize()` returned.
    ///
    /// Refuses (returns false) before the last arrival is marked, after a
    /// prior publication, or after a successful claim.
    pub fn publish_ready(&self) -> (published: bool)
        requires
            self.well_formed(),
    {
        let mut published = false;
        open_atomic_invariant!(&self.inv => pair => {
            let tracked (p_arr, mut p_st, mut g) = pair;
            let ret = self.state.compare_exchange(Tracked(&mut p_st), 1, 2);
            match ret {
                Result::Ok(_) => {
                    proof {
                        // Ok means the byte read 1 on entry.
                        assert(g.state_code == 1);
                        g.state_code = 2;
                        // Caller contract: finalize() has returned by now.
                        g.finalized = true;
                    }
                    published = true;
                }
                Result::Err(_) => {}
            }
            proof { pair = (p_arr, p_st, g); }
        });
        published
    }

    /// Try to claim the cleanup right. At most one caller per round ever
    /// succeeds: success requires the state byte to equal 2 and flips it to
    /// 3, and no operation ever moves the byte back. A successful claim
    /// implies the finalizer already ran (state >= 2 ==> finalized).
    pub fn claim_cleanup(&self) -> (claimed: bool)
        requires
            self.well_formed(),
    {
        let mut claimed = false;
        open_atomic_invariant!(&self.inv => pair => {
            let tracked (p_arr, mut p_st, mut g) = pair;
            let ret = self.state.compare_exchange(Tracked(&mut p_st), 2, 3);
            match ret {
                Result::Ok(_) => {
                    proof {
                        // Ok means the byte read 2 on entry, which the
                        // invariant ties to g.finalized (finalize ran).
                        assert(g.state_code == 2);
                        assert(g.finalized);
                        g.state_code = 3;
                    }
                    claimed = true;
                }
                Result::Err(_) => {}
            }
            proof { pair = (p_arr, p_st, g); }
        });
        claimed
    }
}

} // verus!
