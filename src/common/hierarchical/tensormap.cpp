/*
 * Copyright (c) PyPTO Contributors.
 * This program is free software, you can redistribute it and/or modify it under the terms and conditions of
 * CANN Open Software License Agreement Version 2.0 (the "License").
 * Please refer to the License for details. You may not use this file except in compliance with the License.
 * THIS SOFTWARE IS PROVIDED ON AN "AS IS" BASIS, WITHOUT WARRANTIES OF ANY KIND, EITHER EXPRESS OR IMPLIED,
 * INCLUDING BUT NOT LIMITED TO NON-INFRINGEMENT, MERCHANTABILITY, OR FITNESS FOR A PARTICULAR PURPOSE.
 * See LICENSE in the root of the software repository for the full text of the License.
 * -----------------------------------------------------------------------------------------------------------
 */

#include "tensormap.h"

// Verified decision core (src/common/verified/tensormap_overlay_core.rs,
// verus --no-cheating: 7 verified, 0 errors): the insert survivor rule, the
// owner-scoped erase and the overlap report. The mutex and the map stay
// here, trusted exactly as before.
extern "C" bool simpler_tm_insert_survives(uint32_t overlap);
extern "C" bool simpler_tm_erase_matches(uint64_t entry_producer, uint64_t owner);
extern "C" bool simpler_tm_report_overlap(uint32_t overlap);
extern "C" bool simpler_tm_bucket_dropped(uint64_t remaining);

void TensorMap::lookup_overlapping(
    RunId run_id, TensorKey key, const TensorFootprint &view, std::vector<TaskSlot> &out
) const {
    std::lock_guard<std::mutex> lk(mu_);
    auto it = map_.find(RunTensorKey{run_id, key});
    if (it == map_.end()) return;
    for (const Entry &entry : it->second) {
        // Verified overlap report: every non-NONE overlap is a dependency.
        if (simpler_tm_report_overlap(static_cast<uint32_t>(tensor_overlap(view, entry.view)))) {
            out.push_back(entry.producer);
        }
    }
}

void TensorMap::insert(RunId run_id, TensorKey key, const TensorFootprint &view, TaskSlot producer) {
    std::lock_guard<std::mutex> lk(mu_);
    std::vector<Entry> &entries = map_[RunTensorKey{run_id, key}];
    // A write leaves an earlier producer standing only for the bytes it does not reach, so an
    // entry it covers whole is dead and one it only reaches into is not. Dropping the latter too
    // would lose the dependency a consumer of those outside bytes must still take.
    size_t kept = 0;
    for (size_t i = 0; i < entries.size(); ++i) {
        // Verified survivor rule: drop only a WHOLE-covered entry; a
        // partially-reached one still owes its outside bytes.
        if (!simpler_tm_insert_survives(static_cast<uint32_t>(tensor_overlap(view, entries[i].view)))) continue;
        entries[kept++] = entries[i];
    }
    entries.resize(kept);
    entries.push_back(Entry{view, producer});
}

void TensorMap::erase_task_outputs(RunId run_id, TaskSlot owner, const std::vector<TensorKey> &keys) {
    std::lock_guard<std::mutex> lk(mu_);
    for (const auto &key : keys) {
        auto it = map_.find(RunTensorKey{run_id, key});
        if (it == map_.end()) continue;
        std::vector<Entry> &entries = it->second;
        size_t kept = 0;
        for (size_t i = 0; i < entries.size(); ++i) {
            // Verified erase rule: remove exactly the owner's entries.
            if (simpler_tm_erase_matches(static_cast<uint64_t>(entries[i].producer), static_cast<uint64_t>(owner))) continue;
            entries[kept++] = entries[i];
        }
        entries.resize(kept);
        // Verified bucket rule: drop the key only when nothing remains.
        if (simpler_tm_bucket_dropped(static_cast<uint64_t>(entries.size()))) map_.erase(it);
    }
}

int32_t TensorMap::size() const {
    std::lock_guard<std::mutex> lk(mu_);
    size_t total = 0;
    for (const auto &bucket : map_) {
        total += bucket.second.size();
    }
    return static_cast<int32_t>(total);
}
