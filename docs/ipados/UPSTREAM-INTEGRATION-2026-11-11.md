# Upstream integration — 2026-11-11

Local `develop` integrates 80 upstream commits through
`5608c7b930260e6f06567768100caee195cde2d2`, following the previous integration at `b52bcc7ca`.
The imported version is `0.40.0-rc.4`.

## Compatibility

The fork uses upstream's Rust 1.98.0 pin, including its native build, task
helper and iPad workflow. The manifest's minimum supported Rust version
is 1.95. iPad workflow paths now include the imported SolidCore,
viewport and look crates and the toolchain pin.

All six merge conflicts are resolved. The engine exports retain native
navigation together with upstream link state APIs. Sketch exports retain
native intersection filtering together with upstream 3D profiles.
Capture Position accepts the native occurrence scope. Global capture saves
joint values as upstream specifies. Scoped capture preserves unrelated
joint baselines, including an empty occurrence list. The native adapter
maps the engine's new cancellation error to its structured error response.

The SolidCore tree is identical to the upstream parent. The native test extension covers scoped and global capture,
joint Revert, Undo/Redo and persistence.

## Verification

Rust 1.98.0 was installed with Clippy, rustfmt and the iOS and wasm targets.
Standalone SolidCore checks passed 126 tests, including supplementary
Unicode STEP strings, closed-spline seams, sliver tessellation and two
dome-seam Boolean cases. Four upstream tests are ignored, covering
external STEP corpora, a benchmark and the known short-loop refusal.

The dependency boundary covers 29 shared crates and 155 CAD packages.
Native workspace checks passed 944 layout cases and 57 icon mappings.
Task helper tests passed all 19 cases. Format migrations, asset attribution,
licences, layering, catalogue packaging and the browser offline-update
harness passed. Host adapters passed 42 bridge tests and 323 session tests.
The sole session failure matches the recorded tangent-chamfer smooth-edge
refusal. STEP project round trips and scoped joint capture passed.
The unsigned arm64 native build, adapter wasm checks, strict adapter Clippy
and Rust formatting passed. Three RGBA iteration sites in the GPU proof
example use the array chunks API required by Rust 1.98 Clippy.

The signed application for merge `64371485c` installed on the connected
iPad Pro. Both acceptance launches timed out in devicectl, and the retry
produced no fresh report. Its ordinary-app relaunch also timed out.
Physical STEP-sharing verification is blocked pending a responsive,
unlocked device. The reservation was released. The host STEP round-trip
and standalone STEP reader/writer tests above passed.

Local logs are under `target/upstream-20261111/`. Device attempts are in
`checks/device-initial.log` and `checks/device.log`. Engine tests and complete CI require a separate
explicit request under [TASK-COORDINATION.md](TASK-COORDINATION.md).
