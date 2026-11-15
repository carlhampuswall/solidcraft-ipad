# Upstream integration — 2026-11-15, SolidCraft 0.43.0

Local `develop` integrates 96 upstream commits through
`5af8cbe387feec12bd9a630597f8079a0a69664a`, including release `0.43.0`.
The development parent is `9cf43bea853c2015b3ed91cd99f51d768ad78f37`;
the previously integrated upstream parent is
`9f53ff00620edb8f25d30c39f4effbd75fb8a97b`.
The user requested detection and integration of new upstream changes.
The merge preserves upstream ancestry and all iPad development history.
This is a local development integration; `main` and remote branches are unchanged.

## Compatibility decisions

Five files needed conflict resolution. Component insertion retains the fork's
`link: false` embedded snapshots and validation alongside upstream's
configuration-aware insertion, reuse, relinking and source updates. The input
schema exposes both options. The imported configuration-selector test accesses
the fork's existing wrapper type correctly; an unused upstream schema helper is
removed. A new upstream native-import test fixture explicitly initializes the
fork's `internal_profile` flag to false so the engine test target compiles.
The native renderer draws upstream's hovered face materials with the
highlight palette before switching to the fork's sketch/reference-guide palette.
Reference guides retain their existing depth and stroke ordering.

The known-failure catalog retains the iPad tangent-chamfer case and drops the
mirrored-copy case fixed upstream. No expected geometry, tolerances or kernel
behavior are changed to resolve the integration. The SolidCore subtree is
byte-identical to the fetched upstream commit.

All 750 external dependency identities, versions, sources and checksums are
unchanged. New dependency edges use the existing in-tree `solidcore-ops` crate.
Cargo's offline metadata refresh updates only the native session and bridge
package versions in the merged lockfile to `0.43.0`. Rust remains pinned at
`1.99.1`. Attribution changes add no new third-party licence terms.

Upstream folds seven design-format changes into v57. The fork's four independent
pending extensions remain pending, giving the fork effective format v58. No
generated upstream files are hand-edited.

Changes a default: no additional fork default changes. Upstream's published
shared behavior and compatibility preferences are imported. Desktop toolbar/view
tabs and assistant thinking visibility retain preferences for prior behavior.
Upstream removes the alternative Cube navigator; native iPad navigation is
separate. Newly grouped multi-face Thread features remain unverified in the
native editor, whose existing creation/editing form handles one face at a time.

## Verification

Validation results and logs are retained in `target/upstream-20261115-043/`.
Checks use Rust `1.99.1`, existing build caches and the `ci` profile for native
Rust compilation.

| Check | Result |
| --- | --- |
| Rust formatting and fork-delta whitespace | PASS |
| Assets, icons, licences, lists, skills, layers, UI containers, mesh decisions | PASS |
| Pending design/drawing format migrations | PASS: synthetic fold into design v58 and drawing v2 |
| iPad dependency boundary | PASS: 33 shared crates, 345 resolved CAD packages |
| Native workspace harness | PASS: 944 adaptive cases and 57 tool icon mappings |
| Bridge tests | PASS: 42 |
| Session tests | 324 passed; one known tangent-chamfer refusal, detailed below |
| Strict adapter Clippy, all targets | PASS |
| Strict document/engine/UI library Clippy | PASS; no engine test execution |
| Engine test compilation | PASS after the fixture adaptation; compile-only |
| Desktop app and CLI compilation | PASS: binary targets, compile-only |
| Full shared/web wasm | PASS: 32 crates |
| Adapter wasm | PASS: session and bridge |
| Browser offline/update harness | PASS: stand-in app; not a complete browser CAD runtime |
| Viewport reference-axis GPU regression | PASS: required Mac GPU; one test |
| Unsigned iPad application | PASS: Rust arm64 archive and Swift/UIKit application compile/link |
| Mac GPU modelling proof | PASS: preview, creation, original-feature edit, Undo/Redo and native save; captures inspected |

The initial engine test-compilation failure and successful resumed checks have
separate logs. That fix changes only the dummy feature's default-valued field;
affected formatting and compilation are rerun. Runtime adapter and library checks
apply unchanged. Both validation batches retain matching before/after source
fingerprints, with no concurrent source drift.

The session suite still fails
`tests::modelling_chamfer_cuts_across_a_fillet_face_join_without_replacing_the_fillet`.
The error matches the [earlier 0.42.0 integration](UPSTREAM-INTEGRATION-2026-11-15.md):
the selected edge at `(20, 2, 10)` is smooth because its faces meet tangentially,
so there is nothing to round. The unchanged test remains enabled; no tolerance,
expected geometry or kernel behavior is adjusted. The suite is not green.

Wasm compilation retains warnings in upstream rendering, engine and UI code.
The native linker retains its existing compact-unwind-size warning.
Imported whitespace diagnostics in SolidCore records remain unchanged; the
fork delta passes whitespace review.

GPU evidence includes `modelling-depth15.png` and `modelling-cut3.png` under
the local log directory. These are inspected real macOS GPU captures of the
native adapter, not UIKit screenshots or physical Pencil evidence.

Engine tests and complete `cargo xtask ci` require a separate explicit request
under [TASK-COORDINATION.md](TASK-COORDINATION.md), and are not run here.
This integration does not qualify `main` or a release. Physical iPad, Pencil,
simulator and full desktop/web application acceptance are outside this check.
