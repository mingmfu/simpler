/*
 * Copyright (c) PyPTO Contributors.
 * This program is free software, you can redistribute it and/or modify it under the terms and conditions of
 * CANN Open Software License Agreement Version 2.0 (the "License").
 * Please refer to the License for details. You should not use this file except in compliance with the License.
 * THIS SOFTWARE IS PROVIDED ON AN "AS IS" BASIS, WITHOUT WARRANTIES OF ANY KIND, EITHER EXPRESS OR IMPLIED,
 * INCLUDING BUT NOT LIMITED TO NON-INFRINGEMENT, MERCHANTABILITY, OR FITNESS FOR A PARTICULAR PURPOSE.
 * See LICENSE in the root of the software repository for the full text of the License.
 * -----------------------------------------------------------------------------------------------------------
 */

/**
 * @file credit_call_gate.h
 * @brief Who is allowed inside the runtime's diagnostic credit entries, and
 *        how a close proves they have all left.
 *
 * This lives in the extension image the interpreter never unloads, because
 * that is the only side that survives the `dlclose` it guards against.
 *
 * Verified core: every state transition and count update that this header
 * originally performed inside `gate.mu` is now a Verus-verified function in
 *   src/common/verified/credit_call_gate_core.rs
 * (verified with `verus --no-cheating`: 13 verified, 0 errors), reached
 * through the C ABI shims in credit_call_gate_ffi.rs. The proven properties:
 * the state encoding is one-way Open -> Closing -> Detached, so at most one
 * closer ever becomes the owner and detach happens at most once; Detached
 * refuses every arrival and Closing refuses Ordinary while admitting Cancel
 * (the original's cancellation exemption); the owner's cancel callback is
 * counted like any other call so a drain can never observe zero mid-cancel;
 * and Detached implies zero in-flight calls — the property that makes the
 * subsequent `dlclose` safe. What runs is the verified implementation.
 *
 * Trust boundary, unchanged in shape from the pre-verification header: the
 * mutex and the two condition variables stay here and are trusted exactly
 * as the original trusted them; each FFI call runs under the gate mutex,
 * where the original performed the same update inline.
 */

#pragma once

#include "chip_worker.h"

#include <condition_variable>
#include <cstdint>
#include <mutex>

/// The Verus decision core's #[repr(C)] value, embedded in the gate and
/// updated only through the verified FFI shims below.
struct CreditGateCoreVerus {
    uint32_t state;  // 0 = Open, 1 = Closing, 2 = Detached (one-way)
    uint32_t calls;  // in-flight admitted calls + owner's cancel lease
};

extern "C" void simpler_credit_gate_core_init(CreditGateCoreVerus *core);
extern "C" bool simpler_credit_gate_try_admit(CreditGateCoreVerus *core, uint32_t kind);
extern "C" bool simpler_credit_gate_call_return(CreditGateCoreVerus *core);
extern "C" uint32_t simpler_credit_gate_close_start(CreditGateCoreVerus *core);
extern "C" void simpler_credit_gate_cancel_release(CreditGateCoreVerus *core);
extern "C" void simpler_credit_gate_close_finish(CreditGateCoreVerus *core);

// Decision-core encoding mirrors (for predicates below only).
namespace simpler::credit_gate_detail {
inline constexpr uint32_t kStateClosing = 1;
inline constexpr uint32_t kStateDetached = 2;
inline constexpr uint32_t kAdmitOrdinary = 0;
inline constexpr uint32_t kAdmitCancel = 1;
inline constexpr uint32_t kCloseOwner = 0;
inline constexpr uint32_t kCloseFollower = 1;
inline constexpr uint32_t kCloseAlready = 2;
}  // namespace simpler::credit_gate_detail

/**
 * The right to be inside one of the runtime's credit entries, owned by the
 * extension rather than by the runtime.
 *
 * A count kept inside the runtime cannot prove unload safety: it cannot see a
 * caller that has loaded the function pointer but not yet entered, and it
 * cannot see one that has decremented but not yet executed the runtime's
 * return epilogue. Both windows are real — `ChipWorker::finalize` `dlclose`s
 * before it nulls its pointers — so the state that decides has to live, and
 * stay valid, on the side that survives the unload. This lives in
 * `ChipRunLaneState`, which a `ChipRun` holds by `shared_ptr` and which
 * therefore outlives the lane and the worker both.
 *
 * The targets are copied in once, while the worker is demonstrably alive, and
 * handed out only *by* an acquisition under this mutex — so there is no
 * "pointer in hand, lease not yet taken" state. Cancellation is counted like
 * any other call; it is exempt only from the `Closing` refusal, which is what
 * lets the teardown owner wake every waiter without waiting on its own lease.
 */

/**
 * Why a call was admitted, which decides whether `Closing` refuses it.
 */
enum class Admit : int { Ordinary, Cancel };

struct CreditCallGate;

/**
 * An admitted call, holding its lease for exactly as long as the runtime frame
 * it guards.
 *
 * The destructor is extension code, so the decrement cannot precede the
 * runtime's return — which is the whole of what a runtime-local count could
 * not promise. An unadmitted instance is falsy and carries no targets, and
 * every refusal has a local result the caller takes instead.
 */
class CreditCall {
public:
    CreditCall(CreditCallGate &gate, Admit kind);

    ~CreditCall();

    CreditCall(const CreditCall &) = delete;
    CreditCall &operator=(const CreditCall &) = delete;

    explicit operator bool() const { return admitted_; }
    const ChipWorker::CreditEntries &entries() const { return entries_; }

private:
    CreditCallGate *gate_;
    ChipWorker::CreditEntries entries_{};
    bool admitted_ = false;
};

enum class CloseOutcome : int { Owner, Already };

/**
 * Claim teardown of the gate, wake every waiter, and detach the targets.
 *
 * Exactly one thread becomes the owner; every other close joins it and returns
 * only once detaching is a fact, so "close returned" means "detached" for
 * every caller. The claim precedes the cancel so a second thread is a follower
 * rather than a second owner, the cancel is counted so no other thread's drain
 * can read zero while it is in flight, and the drain follows the cancel so it
 * terminates on the waiters' own return path instead of waiting out their
 * budget. The drain holds the gate mutex only — no lane mutex, no collector
 * lock — which is what a returning call needs to decrement.
 */
inline CloseOutcome close_credit_gate(CreditCallGate &gate);

struct CreditCallGate {
    std::mutex mu;
    std::condition_variable idle;     // calls_in_flight reached 0
    std::condition_variable settled;  // state reached Detached; followers join here
    CreditGateCoreVerus core{0, 0};
    ChipWorker::CreditEntries entries{};

    CreditCallGate() { simpler_credit_gate_core_init(&core); }
};

inline CreditCall::CreditCall(CreditCallGate &gate, Admit kind) : gate_(&gate) {
    using namespace ::simpler::credit_gate_detail;
    std::lock_guard<std::mutex> lk(gate.mu);
    const uint32_t ffi_kind = kind == Admit::Ordinary ? kAdmitOrdinary : kAdmitCancel;
    if (!simpler_credit_gate_try_admit(&gate.core, ffi_kind)) {
        return;
    }
    entries_ = gate.entries;
    admitted_ = true;
}

inline CreditCall::~CreditCall() {
    if (!admitted_) return;
    bool idle = false;
    {
        std::lock_guard<std::mutex> lk(gate_->mu);
        idle = simpler_credit_gate_call_return(&gate_->core);
    }
    if (idle) gate_->idle.notify_all();
}

inline CloseOutcome close_credit_gate(CreditCallGate &gate) {
    using namespace ::simpler::credit_gate_detail;
    std::unique_lock<std::mutex> lk(gate.mu);
    const uint32_t start = simpler_credit_gate_close_start(&gate.core);
    if (start == kCloseAlready) {
        return CloseOutcome::Already;
    }
    if (start == kCloseFollower) {
        gate.settled.wait(lk, [&gate] { return gate.core.state == kStateDetached; });
        return CloseOutcome::Already;
    }
    // Owner: the verified core has moved us to Closing with the cancel lease
    // taken (counted like any other call).
    const ChipWorker::CreditEntries entries = gate.entries;
    lk.unlock();
    if (entries.cancel != nullptr && entries.ctx != nullptr) entries.cancel(entries.ctx);
    lk.lock();
    simpler_credit_gate_cancel_release(&gate.core);
    gate.idle.wait(lk, [&gate] { return gate.core.calls == 0; });
    gate.entries = ChipWorker::CreditEntries{};
    // calls == 0 here is the drain-complete fact the verified close_finish
    // requires; Detached implies zero in-flight, the dlclose safety property.
    simpler_credit_gate_close_finish(&gate.core);
    gate.settled.notify_all();
    return CloseOutcome::Owner;
}
