/*
 * Copyright (c) PyPTO Contributors.
 * This program is free software, you can redistribute it and/or modify it under the terms and conditions of
 * CANN Open Software License Agreement Version 2.0 (the "License").
 * Please refer to the License in details. You should not use this file except in compliance with the License.
 * THIS SOFTWARE IS PROVIDED ON AN "AS IS" BASIS, WITHOUT WARRANTIES OF ANY KIND, EITHER EXPRESS OR IMPLIED,
 * INCLUDING BUT NOT LIMITED TO NON-INFRINGEMENT, MERCHANTABILITY, OR FITNESS FOR A PARTICULAR PURPOSE.
 * See LICENSE in the root of the software repository for the full text of the License.
 * -----------------------------------------------------------------------------------------------------------
 */

#pragma once

#include <atomic>
#include <cstdint>

// ---------------------------------------------------------------------------
// Verus-backed ThreadCompletionGate.
//
// The protocol core (arrival counting, marker/publish/claim monotone state,
// memory ordering and the exactly-once arguments) is implemented and fully
// verified in Verus:
//   src/common/verified/completion_gate_verified.rs
// and exported through an opaque-handle C ABI
//   src/common/verified/completion_gate_ffi.rs
// This header keeps the original C++ interface and forwards to it, so what
// runs is the verified implementation.
//
// The physical atomics of the verified core are sequentially consistent,
// which is a strengthening of this header's original acq_rel/release/acquire
// orderings; every property proven there holds a fortiori.
//
// The original per-round protocol and its calling conventions are preserved:
//  - thread_count must be the same on every arrival of a given round;
//  - the last arrival runs finalize() and only then publishes eligibility
//    (kept by this wrapper's program order, inside arrive_and_finalize_if_last);
//  - reset() may only be called when no thread is between its arrive and the
//    end of its finalizer (the verified core has no reset; a reset here
//    destroys the handle and the next round lazily creates a fresh gate,
//    which discharges the original reset window by construction).
//
// Defensive differences from the pre-verification implementation, visible
// only on contract-violating paths:
//  - a second "finalizer election" in the same round is impossible: the
//    marker is a CAS on a monotone state byte, so a late over-counted
//    arrival simply loses the election instead of over-incrementing;
//  - publish/claim refuse after the round moved on instead of flipping a
//    plain boolean back.
// ---------------------------------------------------------------------------

extern "C" void *simpler_completion_gate_create(int32_t thread_count);
extern "C" void simpler_completion_gate_destroy(void *gate);
extern "C" bool simpler_completion_gate_arrive(const void *gate);
extern "C" bool simpler_completion_gate_publish_ready(const void *gate);
extern "C" bool simpler_completion_gate_claim_cleanup(const void *gate);

namespace simpler {

// Rendezvous for N threads that must run a one-shot finalizer after the last
// arrival, then hand exactly one thread the right to tear down what the
// finalizer released. See the block comment above for the verified core and
// the calling conventions.
class ThreadCompletionGate {
public:
    ThreadCompletionGate() = default;
    ThreadCompletionGate(const ThreadCompletionGate &) = delete;
    ThreadCompletionGate &operator=(const ThreadCompletionGate &) = delete;

    ~ThreadCompletionGate() { reset(); }

    template <typename Finalize>
    void arrive_and_finalize_if_last(int32_t thread_count, Finalize finalize) {
        void *gate = handle_for(thread_count);
        if (!simpler_completion_gate_arrive(gate)) {
            return;
        }

        // Last arrival: run the finalizer, then publish eligibility. The
        // verified core ties the publication to the monotone state byte, so
        // exactly one claimer can ever win cleanup.
        finalize();
        simpler_completion_gate_publish_ready(gate);
    }

    bool claim_cleanup() {
        void *gate = verus_gate_.load(std::memory_order_acquire);
        return gate != nullptr && simpler_completion_gate_claim_cleanup(gate);
    }

    // May only be called when no thread is between its arrive and the end of
    // its finalizer — i.e. from a single thread outside the round (a run's
    // setup or teardown). Destroys the verified gate; the next round creates
    // a fresh one, which is the verified core's round boundary.
    void reset() {
        void *gate = verus_gate_.exchange(nullptr, std::memory_order_acq_rel);
        if (gate != nullptr) {
            simpler_completion_gate_destroy(gate);
        }
    }

private:
    // Single-flight creation of the verified gate handle. Arrivals of one
    // round race here only at the round's start; the CAS keeps exactly one
    // handle live and losers destroy their private one (nobody has arrived
    // on it yet, so destroy is safe).
    void *handle_for(int32_t thread_count) {
        void *gate = verus_gate_.load(std::memory_order_acquire);
        if (gate != nullptr) {
            return gate;
        }
        void *created = simpler_completion_gate_create(thread_count);
        void *expected = nullptr;
        if (!verus_gate_.compare_exchange_strong(
                expected, created, std::memory_order_acq_rel, std::memory_order_acquire
            )) {
            simpler_completion_gate_destroy(created);
            return expected;
        }
        return created;
    }

    std::atomic<void *> verus_gate_{nullptr};
};

}  // namespace simpler
