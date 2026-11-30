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
# Each function (1) runs `verus --no-cheating` as a build-time verification
# gate on the verified core, (2) compiles the core to an rlib, (3) compiles
# the unverified FFI shim (pointer transport only; no assumed specification)
# into a single self-contained static library against that rlib, and links
# that archive into the target.
#
# The shim link is a rustc staticlib archive (shim + verified core + the
# vstd/PAtomic support it depends on), so no object-level repacking is done.

include_guard(GLOBAL)

set_property(GLOBAL PROPERTY SIMPLER_VERIFIED_COMMON_DIR
    "${CMAKE_CURRENT_LIST_DIR}/../src/common/verified")

# Link the Verus-verified completion gate (replaces the C++ implementation in
# src/common/utils/thread_completion_gate.h, which forwards to this ABI).
function(simpler_link_completion_gate target mode)
    set(lib "simpler_completion_gate_${mode}")
    if(NOT TARGET ${lib})
        find_program(SIMPLER_VERUS NAMES verus HINTS ENV VERUS_ROOT)
        if(NOT SIMPLER_VERUS)
            message(FATAL_ERROR "Set SIMPLER_VERUS to the Verus executable (or export VERUS_ROOT pointing at its directory)")
        endif()
        get_property(vdir GLOBAL PROPERTY SIMPLER_VERIFIED_COMMON_DIR)
        set(core_src "${vdir}/completion_gate_verified.rs")
        set(ffi_src "${vdir}/completion_gate_ffi.rs")
        # rustc requires --extern rlib file names to start with "lib".
        set(rlib "${CMAKE_CURRENT_BINARY_DIR}/libcompletion_gate_verified_${mode}.rlib")
        set(archive "${CMAKE_CURRENT_BINARY_DIR}/lib${lib}.a")

        # sim/host: the host archive. The onboard target would need the same
        # body cross-compiled for the AICPU's Linux ABI, which additionally
        # requires a vstd build for that target; not wired up yet.
        if(NOT mode STREQUAL "sim")
            message(FATAL_ERROR "simpler_link_completion_gate: only mode=sim is wired up (onboard needs a cross-compiled vstd)")
        endif()

        add_custom_command(OUTPUT "${rlib}"
            COMMAND "${SIMPLER_VERUS}" --no-cheating --crate-type lib --edition 2021 "${core_src}"
            COMMAND "${SIMPLER_VERUS}" --compile --crate-type lib --edition 2021 "${core_src}" -o "${rlib}"
            DEPENDS "${core_src}" VERBATIM)
        add_custom_command(OUTPUT "${archive}"
            COMMAND "${SIMPLER_VERUS}" --compile --crate-type staticlib --edition 2021
                -C panic=abort -C opt-level=3
                "${ffi_src}" --extern completion_gate_verified=${rlib} -o "${archive}"
            DEPENDS "${ffi_src}" "${rlib}" VERBATIM)
        add_custom_target(${lib} DEPENDS "${archive}")
    endif()
    add_dependencies(${target} ${lib})
    target_link_libraries(${target} PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/lib${lib}.a")
endfunction()

# Wire the verified common components into a target based on the sources it
# compiles. thread_completion_gate.h is included aicpu-side; both current
# runtimes' executors use it, so the AICPU kernel always needs it.
function(simpler_link_verified_common target mode)
    simpler_link_completion_gate(${target} ${mode})
endfunction()
