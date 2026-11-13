# Upstream integration — 2026-11-13

Local `develop` integrates 530 upstream commits through
`b8de035c644fec7741580aeaae0a4344540c745d`, version `0.41.0`.
The development parent is `6f7990950310958d6555151351397b5058666a59`;
the previously integrated upstream parent is
`5608c7b930260e6f06567768100caee195cde2d2`.
The merge retains upstream ancestry and all existing iPad development history.
This is a local development integration; `main` and remote branches are unchanged.

## Compatibility decisions

Upstream behavior takes priority. The user explicitly selected upstream's shared
neutral-room viewport lighting, including its metal-reflection updates, rather
than a local lighting override. Other resolutions preserve existing native
appearance and functionality. Changes a default: yes, the selected upstream lighting.

The ten conflicted files span agent instructions, the document's Move fields
and evaluation, engine exports and commands, frame mapping, and desktop Move
forms/previews. Move uses upstream's expression-based pivot and rigid-matrix
input, while retaining the fork's ordered parametric rotation steps. The strict
command contract accepts those steps. Saved numeric pivots remain readable;
named pivot and angle expressions rebuild after reopening a design.

Multi-face extrusion retains atomic native operations and captures every source
boundary before modifying a body. Upstream's fixed-face option is passed to
each captured boundary, and the reply aggregates affected bodies across groups.
Native camera exports coexist with upstream's import-cache API.

All native tooling and the iPad workflow use upstream's Rust `1.99.1` pin.
The native renderer follows the new scene-value field and reversed-depth row;
value-bearing meshes retain their values instead of using uniform instancing.
New engine plugin errors use the native adapter's structured engine-error path.
The session adapter disables the engine's desktop plugin runtime default at its
own dependency boundary. The existing native host exposes no plugin launcher;
desktop plugin defaults and shared engine source remain upstream-owned.
The selected iOS adapter graph contains no Wasmtime, Cranelift or plugin JIT.

The SolidCore subtree is byte-identical to upstream. New dependency, signature,
format and advisory-policy changes are imported without local overrides.
The fork's pending document-format extensions remain separate from upstream's
folded formats. No generated upstream files are edited by this integration.

## Verification

Validation completed on **2026-11-14 (Europe/Stockholm)** with Rust `1.99.1`
and the `ci` profile. The integration began on November 13. Primary logs, commands and
initial failures remain under `target/upstream-20261113/`; successful retries
have separate `*-final.log` files.

| Check | Result |
| --- | --- |
| Rust formatting and fork-delta whitespace | PASS |
| Assets, icons, licences, lists, skills, layers, UI containers, mesh decisions | PASS |
| Task-protocol tooling | PASS: 19 tests |
| Pending design/drawing format migrations | PASS: fold into design v56 and drawing v2 |
| iPad dependency boundary | PASS: 32 shared crates, 344 resolved CAD packages; selected adapter graph excludes the desktop JIT |
| Native workspace harness | PASS: 944 adaptive cases and 57 tool icon mappings |
| Bridge tests | PASS: 42 |
| Session tests | 325 passed; one known tangent-chamfer refusal, detailed below |
| Document Move tests and feature walks | PASS: 5 Move-related cases and 7 feature-walk cases |
| UI Move-related tests | PASS: 110 in the final rebuilt test executable |
| Strict adapter Clippy, all targets | PASS |
| Strict document/engine/UI library Clippy | PASS; no engine test execution |
| Adapter wasm and full shared/web wasm | PASS; the full gate covers 31 crates |
| Browser offline/update harness | PASS; this uses its stand-in app, not a complete browser CAD runtime |
| Unsigned iPad application | PASS: Rust arm64 archive and Swift/UIKit application compile/link |
| Mac GPU modelling proof | PASS: preview, creation, original-feature edit, Undo/Redo and native save; captures inspected |

The new session regression combines strict command validation, ordered turns,
a named pivot, native save/reopen and parameter changes. Two stale local test
records were adapted to upstream's `PointExpr` contract: the feature-walk record
now includes the fixture's literal `[9, 9.5, 9.25]` placement, and reopened UI
coordinates are expression strings. Angle, preview and body-centre assertions
remain intact. No geometry tolerance, model-result reference or test is relaxed.

Rust 1.99 Clippy also required four `fetch_update` to `try_update` aliases and
replacing a loop over the single `target` field with the equivalent conditional.
The atomic API was independently compiled with Rust 1.95 to preserve the
manifest's minimum version. These changes preserve behavior.

The sole observed model-test failure is
`tests::modelling_chamfer_cuts_across_a_fillet_face_join_without_replacing_the_fillet`.
It matches the previously recorded SolidCore refusal: the selected edge is smooth
because its faces meet tangentially, leaving nothing to round. It remains enabled
and failing; the session suite is not reported as green.

Full wasm compilation retains warnings in unchanged upstream tessellation,
render, engine and UI code. The large UI test executable also emits the linker's
compact-unwind-size warning. The imported upstream whitespace diagnostics in
generated licences and SolidCore records remain unchanged; the fork delta passes
whitespace review.

GPU evidence includes `modelling-depth15.png` and `modelling-cut3.png` under the
local log directory. These are real macOS GPU captures of the native adapter,
not UIKit or physical Pencil evidence.

## Concurrent working-tree coverage

The user authorized coordination with the separate Apple project-sync and macOS
build chats. Their changes remain outside this integration commit. Overlapping
Rust edits were frozen, and only owned merge hunks were staged. Some checks ran
on the combined working tree; this record does not qualify the separate sync
feature or claim an exact-candidate release gate.

The parallel tasks also passed a refreshed unsigned iPad build and an ARM64
macOS release build of the app and CLI 0.41.0, including their sync helper.
The macOS package passed architecture/version checks and ad-hoc signature
verification; its receipt is `target/macos-build-receipt.json`. Its only recorded
source drift was the test-only feature-walk record above. The latest combined
unsigned build log is `/private/tmp/solidcraft-sync-ipad-xcode-latest.log`.


Engine tests and complete `cargo xtask ci` require a separate explicit request
under [TASK-COORDINATION.md](TASK-COORDINATION.md). They are not run here.
This integration does not qualify `main` or a release, and does not claim
physical iPad, Pencil, simulator or full desktop/web application acceptance.
