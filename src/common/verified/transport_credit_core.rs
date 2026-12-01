//! Verified decision core of the MPI direct-transport credit gate and of
//! the remote-endpoint exchange spin (`src/common/hierarchical/
//! mpi_direct_transport.cpp` + `remote_endpoint.cpp`'s `run_exchange`).
//!
//! Proven decisions:
//!  - the outbound byte-credit gate: a frame may be enqueued only when its
//!    size fits the remaining budget (`size <= max - pending`); otherwise
//!    the sender waits for credit and a timeout is the only failure. This
//!    is the same shape as CreditCallGate, but over bytes;
//!  - the credit return: completing a ticket returns exactly that ticket's
//!    bytes, and an unknown/already-completed ticket is refused (the
//!    double-settle guard);
//!  - the outbound poll classification: an empty queue with a positive
//!    timeout waits, then reports nothing; a terminal error or a closed
//!    hub is surfaced before the nullopt;
//!  - the `run_exchange` response classification: TASK_DONE requires the
//!    response vector length to match the expected shape, SHUTDOWN_DONE
//!    returns IDLE, TASK_FAILED/terminal throws, and the deadline kills
//!    the group.
//!
//! The mutex, the condition variable, the clock and the MPI calls stay in
//! the C++ exactly as the original trusted them.
#![no_std]
#![allow(dead_code)]

#[cfg(verus_keep_ghost)]
use vstd::prelude::*;

verus! {

/// The byte-credit gate.
pub const CREDIT_ENQUEUE: u32 = 0;
pub const CREDIT_WAIT: u32 = 1;
pub const CREDIT_REFUSE: u32 = 2;

pub fn byte_credit_decide(frame_bytes: u64, max_bytes: u64, pending_bytes: u64) -> (v: u32)
    requires
        pending_bytes <= max_bytes,
    ensures
        v == CREDIT_ENQUEUE <==> frame_bytes <= max_bytes - pending_bytes,
        v == CREDIT_WAIT <==>
            (frame_bytes > max_bytes - pending_bytes && frame_bytes <= max_bytes),
        v == CREDIT_REFUSE <==> frame_bytes > max_bytes,
{
    if frame_bytes > max_bytes {
        CREDIT_REFUSE
    } else if frame_bytes <= max_bytes - pending_bytes {
        CREDIT_ENQUEUE
    } else {
        CREDIT_WAIT
    }
}

/// The credit return guard: a known ticket settles, an unknown or
/// already-completed one is refused (never double-subtract).
pub fn credit_return_decide(known_ticket: bool) -> (settle: bool)
    ensures
        settle == known_ticket,
{
    known_ticket
}

/// The post-return budget: subtracting exactly the settled bytes keeps the
/// pending total within the cap.
pub fn credit_after_return(pending: u64, settled: u64) -> (remaining: u64)
    requires
        settled <= pending,
    ensures
        remaining == pending - settled,
        remaining <= pending,
{
    pending - settled
}

/// The outbound poll classification.
pub const POLL_WAIT: u32 = 0;
pub const POLL_TAKE: u32 = 1;
pub const POLL_NONE: u32 = 2;
pub const POLL_TERMINAL: u32 = 3;

pub fn poll_outbound_decide(
    has_frame: bool,
    has_timeout: bool,
    terminal_error: bool,
    closed: bool,
) -> (v: u32)
    ensures
        v == POLL_TAKE <==> has_frame,
        v == POLL_TERMINAL <==> (!has_frame && (terminal_error || closed)),
        v == POLL_WAIT <==> (!has_frame && !terminal_error && !closed && has_timeout),
        v == POLL_NONE <==> (!has_frame && !terminal_error && !closed && !has_timeout),
{
    if has_frame {
        POLL_TAKE
    } else if terminal_error || closed {
        POLL_TERMINAL
    } else if has_timeout {
        POLL_WAIT
    } else {
        POLL_NONE
    }
}

/// `run_exchange`'s response classification (remote_endpoint.cpp:868-931).
pub const EXCH_DONE: u32 = 0;      // TASK_DONE, response vector validated
pub const EXCH_SHUTDOWN: u32 = 1;  // SHUTDOWN_DONE: back to IDLE
pub const EXCH_FAILED: u32 = 2;    // TASK_FAILED or terminal
pub const EXCH_SPIN: u32 = 3;      // not ready: keep spinning
pub const EXCH_TIMEOUT: u32 = 4;   // deadline reached: kill the group

/// `resp_shape_ok` bundles the three length checks the C++ performs on the
/// response vector (vector length, per-rank reply count, payload length).
pub fn exchange_decide(
    is_done: bool,
    is_shutdown: bool,
    is_failed: bool,
    is_terminal: bool,
    resp_shape_ok: bool,
    deadline_reached: bool,
) -> (v: u32)
    ensures
        v == EXCH_DONE <==> (is_done && !is_failed && !is_terminal && resp_shape_ok),
        v == EXCH_SHUTDOWN <==> (!is_done && is_shutdown && !is_terminal),
        v == EXCH_FAILED
            <==> (is_done && (is_failed || is_terminal || !resp_shape_ok))
              || (!is_done && !is_shutdown && (is_failed || is_terminal))
              || (!is_done && is_shutdown && is_terminal),
        v == EXCH_TIMEOUT <==>
            (!is_done && !is_shutdown && !is_failed && !is_terminal && deadline_reached),
        v == EXCH_SPIN <==>
            (!is_done && !is_shutdown && !is_failed && !is_terminal && !deadline_reached),
{
    if is_done {
        if !is_failed && !is_terminal && resp_shape_ok {
            EXCH_DONE
        } else {
            EXCH_FAILED
        }
    } else if is_shutdown {
        if !is_terminal {
            EXCH_SHUTDOWN
        } else {
            EXCH_FAILED
        }
    } else if is_failed || is_terminal {
        EXCH_FAILED
    } else if deadline_reached {
        EXCH_TIMEOUT
    } else {
        EXCH_SPIN
    }
}

/// An out-of-shape response is never accepted as DONE: the caller must
/// treat it as a protocol failure (mark terminal + kill the group).
pub fn shape_violation_is_fatal(is_done: bool, resp_shape_ok: bool) -> (fatal: bool)
    ensures
        fatal == (is_done && !resp_shape_ok),
{
    is_done && !resp_shape_ok
}

} // verus!
