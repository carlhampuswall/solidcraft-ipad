# Upstream integration — 2026-11-15

`develop` integrates 227 upstream commits through
`9f53ff00620edb8f25d30c39f4effbd75fb8a97b`, version `0.42.0`.
The development parent is `0add450a9adb9c0efabfed9adf8a20c8b5638187`;
the previously integrated upstream parent is
`b8de035c644fec7741580aeaae0a4344540c745d`.
The user requested the upstream update, commit and push to the existing fork.
The merge preserves upstream ancestry and all iPad development history.
This is a development integration on `develop`; `main` is unchanged.

## Compatibility decisions

Two files required conflict resolution. The root agent instructions retain
the native fork's scope and check policy alongside upstream's platform-integration
rule. The command-schema test retains the fork's optional `occurrences` input
for position capture and adds upstream's history-visibility and color schemas.
Cargo refreshed only the two native adapter package versions in the merged
lockfile, from `0.41.0` to `0.42.0`.

Upstream adds the in-tree `solidcraft-display-units` crate, with no external
dependencies. No external dependency version or source changes, or Rust pin
changes, are introduced. The selected toolchain remains Rust `1.99.1`.
Imported Discord and Ko-fi marks retain their recorded brand/trademark terms
in ATTRIBUTION.md; those marks are outside the project's MIT/Apache licence.

The upstream design format is v56. Its pending migrations coexist with the
fork's pending files. Multi-face extrusion retains upstream's central capture
of the placements referenced by its extents. Compound rotations, scoped position
capture and the existing native command calls remain intact.
The SolidCore subtree is byte-identical to the fetched upstream commit.
No generated upstream files are hand-edited.

Changes a default: no additional fork default changes. Upstream's shared
behavior and its compatibility preferences are imported as published.

## Verification

Logs and command results are retained in `target/upstream-20261115/`.
Validation uses Rust `1.99.1`, existing build caches and the `ci` profile for
native Rust builds.

| Check | Result |
| --- | --- |
| Rust formatting and fork-delta whitespace | PASS |
| Assets, icons, licences, lists, skills, layers, UI containers, mesh decisions | PASS |
| Pending design/drawing format migrations | PASS: synthetic fold into design v57 and drawing v2 |
| iPad dependency boundary | PASS: 33 shared crates, 345 resolved CAD packages |
| Native workspace harness | PASS: 944 adaptive cases and 57 tool icon mappings |
| Bridge tests | PASS: 42 |
| Session tests | 324 passed; one known tangent-chamfer refusal, detailed below |
| Strict adapter Clippy, all targets | PASS |
| Strict document/engine/UI library Clippy | PASS; no engine test execution |
| Desktop app and CLI compilation | PASS: binary targets, compile-only |
| Full shared/web wasm | PASS: 32 crates |
| Adapter wasm | PASS: session and bridge |
| Browser offline/update harness | PASS: stand-in app; not a complete browser CAD runtime |
| Unsigned iPad application | PASS: Rust arm64 archive and Swift/UIKit application compile/link |
| Mac GPU modelling proof | PASS: preview, creation, original-feature edit, Undo/Redo and native save; captures inspected |

The initial locked Cargo invocation identified stale native package versions
in the automatically merged lockfile. Cargo's offline metadata refresh changed
only those two versions; all subsequent Cargo validation uses that lockfile.
The root instruction file was shortened without dropping rules to pass its
5,000-character gate. The native harness and icon tests passed outside the
sandbox after filesystem-coordination and localhost-bind restrictions prevented
their initial sandbox runs. These initial results remain in the logs.

Wasm compilation retains warnings in upstream rendering, engine and UI code. The native
build retains the existing unreachable-catch warning and the linker's
compact-unwind-size warning. Imported whitespace diagnostics in SolidCore
records remain unchanged; the integration's own changes pass whitespace review.

GPU evidence includes `modelling-depth15.png` and `modelling-cut3.png` under the
local log directory. These are real macOS GPU captures of the native adapter,
not UIKit or physical Pencil evidence.

The session suite still fails
`tests::modelling_chamfer_cuts_across_a_fillet_face_join_without_replacing_the_fillet`.
The refusal matches the [previous integration](UPSTREAM-INTEGRATION-2026-11-13.md):
the selected edge at `(20, 2, 10)` is smooth because its faces meet tangentially,
so there is nothing to round. The unchanged test remains enabled; no tolerance,
expected geometry or kernel behavior is adjusted. The suite is not green.

Engine tests and complete `cargo xtask ci` require a separate explicit request
under [TASK-COORDINATION.md](TASK-COORDINATION.md), and are not run here.
This integration does not qualify `main` or a release. Physical iPad, Pencil,
simulator and full desktop/web application acceptance are outside this check.
