# Copyright (c) PyPTO Contributors.
# This program is free software, you can redistribute it and/or modify it under the terms and conditions of
# CANN Open Software License Agreement Version 2.0 (the "License").
# Please refer to the License for details. You should not use this file except in compliance with the License.
# THIS SOFTWARE IS PROVIDED ON AN "AS IS" BASIS, WITHOUT WARRANTIES OF ANY KIND, EITHER EXPRESS OR IMPLIED,
# INCLUDING BUT NOT LIMITED TO NON-INFRINGEMENT, MERCHANTABILITY, OR FITNESS FOR A PARTICULAR PURPOSE.
# See LICENSE in the root of the software repository for the full text of the License.
# -----------------------------------------------------------------------------------------------------------
#
# Verus-verified shared components under src/common/verified/.
#
# Per component: (1) `verus --no-cheating` runs as a build-time verification
# gate on the verified core, (2) the core compiles to an rlib, (3) the FFI
# shim (pointer transport only; no assumed specification) compiles into one
# self-contained static-library archive against that rlib, which links into
# the target. rustc requires --extern rlib file names to start with "lib".

include_guard(GLOBAL)

set_property(GLOBAL PROPERTY SIMPLER_VERIFIED_COMMON_DIR
    "${CMAKE_CURRENT_LIST_DIR}/../src/common/verified")

function(_simpler_link_verus_component target mode name core_file ffi_file)
    set(lib "simpler_${name}_${mode}")
    if(NOT TARGET ${lib})
        find_program(SIMPLER_VERUS NAMES verus HINTS ENV VERUS_ROOT)
        if(NOT SIMPLER_VERUS)
            message(FATAL_ERROR "Set SIMPLER_VERUS to the Verus executable (or export VERUS_ROOT pointing at its directory)")
        endif()
        get_property(vdir GLOBAL PROPERTY SIMPLER_VERIFIED_COMMON_DIR)
        get_filename_component(crate "${core_file}" NAME_WE)
        set(core_src "${vdir}/${core_file}")
        set(ffi_src "${vdir}/${ffi_file}")
        set(rlib "${CMAKE_BINARY_DIR}/lib${name}_${mode}.rlib")
        set(archive "${CMAKE_BINARY_DIR}/lib${lib}.a")

        # sim/host: the host archive. The onboard target would need the same
        # body cross-compiled for the AICPU's Linux ABI, which additionally
        # requires a vstd build for that target; not wired up yet.
        if(NOT mode STREQUAL "sim")
            message(FATAL_ERROR "verified common components: only mode=sim is wired up (onboard needs a cross-compiled vstd)")
        endif()

        add_custom_command(OUTPUT "${rlib}"
            COMMAND "${SIMPLER_VERUS}" --no-cheating --crate-type lib --edition 2021 "${core_src}"
            COMMAND "${SIMPLER_VERUS}" --compile --crate-type lib --edition 2021 "${core_src}" -o "${rlib}"
            DEPENDS "${core_src}" VERBATIM)
        add_custom_command(OUTPUT "${archive}"
            COMMAND "${SIMPLER_VERUS}" --compile --crate-type staticlib --edition 2021
                -C panic=abort -C opt-level=3
                "${ffi_src}" --extern ${crate}=${rlib} -o "${archive}"
            DEPENDS "${ffi_src}" "${rlib}" VERBATIM)
        add_custom_target(${lib} DEPENDS "${archive}")
    endif()
    add_dependencies(${target} ${lib})
    target_link_libraries(${target} PRIVATE "${CMAKE_BINARY_DIR}/lib${lib}.a")
endfunction()

# The Verus-verified completion gate (replaces the C++ implementation in
# src/common/utils/thread_completion_gate.h, which forwards to this ABI).
# Consumed by the AICPU executors (both current runtimes).
function(simpler_link_completion_gate target mode)
    _simpler_link_verus_component(${target} ${mode} completion_gate
        completion_gate_verified.rs completion_gate_ffi.rs)
endfunction()

# The Verus-verified CreditCallGate decision core (replaces the inline
# decisions in src/common/worker/credit_call_gate.h, which keeps the mutex
# and condition variables and forwards every decision to this ABI).
# Consumed by the host runtimes (chip_run_lane.cpp).
function(simpler_link_credit_call_gate target mode)
    _simpler_link_verus_component(${target} ${mode} credit_call_gate
        credit_call_gate_core.rs credit_call_gate_ffi.rs)
endfunction()

# The Verus-verified MPSC-ring decision core (replaces the inline decisions
# in src/common/host_build_graph/full_arena/aicore_completion_mailbox.h).
# Consumed by the AICPU executors.
function(simpler_link_completion_mailbox target mode)
    _simpler_link_verus_component(${target} ${mode} completion_mailbox
        completion_mailbox_core.rs completion_mailbox_ffi.rs)
endfunction()

# The Verus-verified lifecycle decisions: the fatal-shutdown latch
# (src/common/utils/fatal_shutdown_latch.h) and RetainedSchedulerStorage
# (src/common/utils/retained_scheduler_storage.h).
function(simpler_link_lifecycle_core target mode)
    _simpler_link_verus_component(${target} ${mode} lifecycle
        lifecycle_core.rs lifecycle_ffi.rs)
endfunction()

# Wire the verified components into an AICPU kernel target.
function(simpler_link_verified_common target mode)
    simpler_link_completion_gate(${target} ${mode})
    simpler_link_completion_mailbox(${target} ${mode})
    simpler_link_lifecycle_core(${target} ${mode})
    # The aicpu kernel also compiles host_log.cpp, whose queue decisions
    # are the verified host_log core.
    simpler_link_host_log_core(${target} ${mode})
endfunction()

# The Verus-verified control-command decision core (LocalMailboxEndpoint,
# the B2-risk path in src/common/hierarchical/worker_manager.cpp).
function(simpler_link_control_command_core target mode)
    _simpler_link_verus_component(${target} ${mode} control_command
        control_command_core.rs control_command_ffi.rs)
endfunction()

# The Verus-verified MPI-group batch-rendezvous decisions
# (src/common/hierarchical/remote_endpoint.cpp, P2 of the risk ordering).
function(simpler_link_group_mailbox_core target mode)
    _simpler_link_verus_component(${target} ${mode} group_mailbox
        group_mailbox_core.rs group_mailbox_ffi.rs)
endfunction()

# The Verus-verified ring-allocator decisions (Ring/HeapRing in
# src/common/hierarchical/ring.cpp, P3 of the risk ordering).
function(simpler_link_ring_alloc_core target mode)
    _simpler_link_verus_component(${target} ${mode} ring_alloc
        ring_alloc_core.rs ring_alloc_ffi.rs)
endfunction()

# The Verus-verified control-payload reconcile decisions (the payload
# half of the B2 path in worker_manager.cpp).
function(simpler_link_payload_reconcile_core target mode)
    _simpler_link_verus_component(${target} ${mode} payload_reconcile
        payload_reconcile_core.rs payload_reconcile_ffi.rs)
endfunction()

# The Verus-verified comm_sim shared-memory decisions (the sense-
# reversing barrier and the destroy evacuation in platform_comm).
function(simpler_link_comm_barrier_core target mode)
    _simpler_link_verus_component(${target} ${mode} comm_barrier
        comm_barrier_core.rs comm_barrier_ffi.rs)
endfunction()

# The Verus-verified host_log queue decisions (the MPSC claim, admission
# and the writer wake-gap rule).
function(simpler_link_host_log_core target mode)
    _simpler_link_verus_component(${target} ${mode} host_log
        host_log_core.rs host_log_ffi.rs)
endfunction()

# The Verus-verified hierarchical task-lifecycle decisions (the coupled
# types/scheduler/orchestrator P0 group).
function(simpler_link_task_lifecycle_core target mode)
    _simpler_link_verus_component(${target} ${mode} task_lifecycle
        task_lifecycle_core.rs task_lifecycle_ffi.rs)
endfunction()

# The Verus-verified CCU native-module cache decisions.
function(simpler_link_module_cache_core target mode)
    _simpler_link_verus_component(${target} ${mode} module_cache
        module_cache_core.rs module_cache_ffi.rs)
endfunction()

# The Verus-verified tensor-map overlay bookkeeping.
function(simpler_link_tensormap_overlay_core target mode)
    _simpler_link_verus_component(${target} ${mode} tensormap_overlay
        tensormap_overlay_core.rs tensormap_overlay_ffi.rs)
endfunction()

# The Verus-verified MPI transport credit gate and the remote-endpoint
# exchange classification.
function(simpler_link_transport_credit_core target mode)
    _simpler_link_verus_component(${target} ${mode} transport_credit
        transport_credit_core.rs transport_credit_ffi.rs)
endfunction()

# Wire the verified components into a host runtime target.
function(simpler_link_verified_common_host target mode)
    simpler_link_credit_call_gate(${target} ${mode})
    simpler_link_lifecycle_core(${target} ${mode})
    simpler_link_control_command_core(${target} ${mode})
    simpler_link_group_mailbox_core(${target} ${mode})
    simpler_link_ring_alloc_core(${target} ${mode})
    simpler_link_payload_reconcile_core(${target} ${mode})
    simpler_link_comm_barrier_core(${target} ${mode})
    simpler_link_host_log_core(${target} ${mode})
    simpler_link_task_lifecycle_core(${target} ${mode})
    simpler_link_transport_credit_core(${target} ${mode})
    simpler_link_tensormap_overlay_core(${target} ${mode})
    simpler_link_module_cache_core(${target} ${mode})
endfunction()
