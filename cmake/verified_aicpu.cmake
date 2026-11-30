include_guard(GLOBAL)
set_property(GLOBAL PROPERTY SIMPLER_PREDICATE_SOURCE
    "${CMAKE_CURRENT_LIST_DIR}/../src/common/host_build_graph/device/predicate_verified.rs")

# The simulator and host unit tests use the host object. The onboard target
# uses the identical executable Rust body compiled for the AICPU's Linux ABI.
function(simpler_link_graph_predicate target mode)
    set(lib "simpler_graph_predicate_${mode}")
    if(NOT TARGET ${lib})
        find_program(SIMPLER_VERUS NAMES verus HINTS ENV VERUS_ROOT)
        if(NOT SIMPLER_VERUS)
            message(FATAL_ERROR "Set SIMPLER_VERUS to the Verus executable")
        endif()
        get_property(src GLOBAL PROPERTY SIMPLER_PREDICATE_SOURCE)
        set(obj "${CMAKE_CURRENT_BINARY_DIR}/${lib}.o")
        set(flags --crate-type lib --edition 2021 -C panic=abort -C opt-level=3 -C relocation-model=pic)
        if(mode STREQUAL "onboard")
            find_program(SIMPLER_DEVICE_RUSTC NAMES rustc)
            if(NOT SIMPLER_DEVICE_RUSTC)
                message(FATAL_ERROR "SIMPLER_DEVICE_RUSTC must support aarch64-unknown-linux-gnu")
            endif()
            add_custom_command(OUTPUT "${obj}"
                COMMAND "${SIMPLER_VERUS}" --no-cheating --crate-type lib --edition 2021 "${src}"
                COMMAND "${SIMPLER_DEVICE_RUSTC}" ${flags} --target aarch64-unknown-linux-gnu
                    --emit=obj "${src}" -o "${obj}"
                DEPENDS "${src}" VERBATIM)
        else()
            add_custom_command(OUTPUT "${obj}"
                COMMAND "${SIMPLER_VERUS}" --no-cheating --compile ${flags} --emit=obj "${src}" -o "${obj}"
                DEPENDS "${src}" VERBATIM)
        endif()
        add_library(${lib} STATIC "${obj}")
        set_target_properties(${lib} PROPERTIES LINKER_LANGUAGE CXX)
    endif()
    target_link_libraries(${target} PRIVATE ${lib})
endfunction()

function(simpler_link_graph_sources target mode)
    foreach(source IN LISTS ARGN)
        get_filename_component(name "${source}" NAME)
        if(name STREQUAL "graph_execution.cpp")
            simpler_link_graph_predicate(${target} ${mode})
            return()
        endif()
    endforeach()
endfunction()
