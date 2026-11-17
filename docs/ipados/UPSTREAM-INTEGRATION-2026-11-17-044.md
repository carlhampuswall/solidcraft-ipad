# Upstream integration — 2026-11-17, SolidCraft 0.44.0

This local `develop` integration brings in 495 upstream commits through
`3cc7ca4da79bc318599d5f05eeb282156ba9a08f`, including SolidCraft 0.44.0. Its
first parent is `011274a895ff57df23ecbdf2a1c61600cdc54305`, which had integrated
upstream through `5af8cbe387feec12bd9a630597f8079a0a69664a`. The fork’s `main`
and remote refs were not updated by the merge.

## Compatibility decisions

- Move retains ordered, expression-based rotations around a common pivot. These
  compose with upstream’s edge-referenced axis and captured copy placements.
  The desktop mesh preview retains upstream’s GPU layers, body appearance and
  selection outlines while using the ordered transform. Matrix replacement
  clears both the geometric reference and the ordered turns.
- Multi-face extrusion captures the selected boundaries before changing any
  source faces and aggregates all body changes for the native preview. Upstream
  material and appearance propagation remains in the extrusion path.
- Offscreen capture retains the native host’s separate model, guide and highlight
  layers and adopts upstream’s ambient occlusion and section clipping data.
  The iPad renderer supplies empty section arrays, matching its existing UI.
- Upstream folds design format v58 and adds one pending change. The fork’s four
  pending changes remain independent, so the effective format is v59. The
  construction-plane round-trip test now accounts for the new placement field.
- The vendored egui subtree and SolidCore stay identical to upstream. The lockfile
  retains upstream’s registry package checksums and refreshes the two native
  adapter entries to 0.44.0. Rust remains pinned at 1.99.1.

Changes a default: no additional fork defaults changed. New upstream behavior
is imported. Grouped Thread reselection remains unverified in the native editor.

## Verification

Logs are in `target/upstream-20261117-044/`. Rust checks used 1.99.1.

| Check | Result |
| --- | --- |
| Rust formatting and fork delta whitespace | Passed |
| Assets, icons, licences, lists, skills, layers, UI containers and mesh decisions | Passed |
| Pending format migrations | Passed: synthetic fold into design v59 and drawing v2 |
| iPad dependency boundary | Passed: 33 shared crates and 370 resolved CAD packages |
| Native workspace harness | Passed: 944 adaptive cases and 57 tool icon mappings |
| Unsigned iPad application | Passed: arm64 Rust archive and Swift/UIKit compile and link |
| Desktop app, CLI, UI, viewport and iPad adapter Clippy | Passed: all targets, `-D warnings` for the selected packages |
| Engine test target compilation | Passed; engine tests were not executed |
| Wasm compilation | Passed for the web app and both iPad adapters, with upstream warnings |
| Browser offline/update harness | Passed in Chrome with its stand-in app |
| GPU capture integration tests | 21 passed on macOS Metal |
| iPad bridge library tests | 42 passed |
| iPad session library tests | 324 passed; one existing tangent chamfer failure |
| GPU library tests | 234 passed, three ignored, one upstream depth-of-field failure |

The iPad tangent chamfer still refuses the smooth edge at `(20, 2, 10)`, as
recorded in the [0.43.0 integration](UPSTREAM-INTEGRATION-2026-11-15-043.md).
The upstream `gpu_thin_lens_focus_and_defocus_match_geometric_oracle` test missed
its `5e-6` focus tolerance by about `0.32e-6` on the Apple M3 Pro Metal adapter;
the same result reproduced in an isolated run. The path tracer and its tests
are unchanged from upstream. Both tests remain enabled without changes to their
expectations or tolerances.

The engine suite and full CI were not run under
[TASK-COORDINATION.md](TASK-COORDINATION.md). No simulator or physical iPad was
used. These checks cover local development and do not qualify `main` or a
release.
