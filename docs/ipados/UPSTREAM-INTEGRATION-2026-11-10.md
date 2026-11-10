# Upstream integration — 2026-11-10

Local `develop` integrates upstream `main` at
`f56114219b2d7f6d16de8dd58700479646948f8a` into the iPad development parent
`7a6cd6e163d54e480adbcccb97735898ec9d71da`. The previous shared ancestor was
`ae1d85e5d4e32183258b3d301fb26b8687f4b969`.

## SolidCore and the platform boundary

Upstream now carries SolidCore in `solidcore/`. The iPad build uses that tree
directly, including its STEP reader and writer, B-rep record and tessellator.
The imported tree already contains the Rust 1.95 slice-coercion fix. The merge
removes the old `vendor/solidcore` copy, Cargo patch and its pending attribution.
The subtree is identical to the upstream parent.

The session and native renderer use the new viewport crates for camera math,
render scenes and GPU capture. Native view icons and their Xcode build inputs
follow the upstream move to `crates/look`. The iPad render-job memory policy
uses the existing conservative allowance because the desktop RAM probe would
pull IOKit into the shared iOS dependency graph.

Extrude retains fork support for multiple source faces and atomic edits, with
upstream's body and plane grouping. The adapter resolves joint datums against
the referenced occurrence and uses the new shared sketch dimension layout. The adapter sends an explicit history
marker option when editing a sketch so the native rollback preference continues
to control whether the user edits in place or rolls back the timeline.

## Verification

The focused standalone SolidCore runs used Rust 1.95 and passed 65 tests,
including STEP reader and writer round trips, hostile input, B-rep
serialization, booleans and tessellation. Two external-corpus STEP tests were
ignored. The iPad dependency check covered 29 shared crates and 155 resolved
CAD packages. All six SolidCore packages used by the iPad bridge resolve inside
the imported subtree.

The native workspace harness passed 944 layout cases and checked 57 tool icon
mappings. Desktop localization, icon attribution, design-format migration and
the browser offline-update harness also passed. Both native adapters passed
strict Clippy and compiled for wasm. Forty-two bridge tests passed. The
session suite passed 323 tests, including the 6,000 mm³ STEP round trip
and the sketch-regeneration checks. Its only failure was the documented
tangent-chamfer refusal. Two Metal regressions verified sketch stroke depth
and isolation between native and standard captures.

Local check logs and the
physical-device report, when available, are under
`target/upstream-20261110/`. Engine-suite and release qualification follow
[TASK-COORDINATION.md](TASK-COORDINATION.md).
