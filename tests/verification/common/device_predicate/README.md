# AICPU graph predicate address resolution

During the scheduler's graph materialization, the graph loader rebinds a predicate's operand and resolves its address. A2A3 and A5 share this call in simulator and onboard builds. Verus checks the standard Rust body that validates the operator code, element width, declared width, extent, arithmetic overflow and last address of the read. C++ owns tensor rebinding and publishes the result. The arithmetic contract assumes the input base and offsets already describe the intended operand. Memory provenance, live ownership and physical accessibility remain caller obligations.

The simulator links the verified native object. The onboard build first checks the same source with Verus and compiles it with `rustc --target aarch64-unknown-linux-gnu`. The target Rust compiler needs the target standard-library component for `core`. Install it with `rustup target add --toolchain <toolchain> aarch64-unknown-linux-gnu`. Pass `SIMPLER_DEVICE_RUSTC` to CMake to choose its executable. The ghost-only attributes carry the specification. The executable body and data ABI are identical in both builds.

Obtain the extracted oracle through this directory's FM-Witness refinement manifest. Compare it against either built simulator kernel with

```sh
python3 tests/verification/common/device_predicate/compare.py /path/to/libaicpu_kernel.so /path/to/oracle
```

The same driver runs on AArch64 Linux without an oracle argument and checks the ELF library using exact Python integer arithmetic. Reference results also exercise the original graph cache test through the production materializer in both architecture configurations. Final onboard kernel linkage requires the CANN cross-toolchain and its `ascend_hal` library. Physical execution requires a supported device.
