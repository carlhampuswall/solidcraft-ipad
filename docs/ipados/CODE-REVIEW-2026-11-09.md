# iPad fork review, 2026-11-09

The local annotated tag `ipados-pre-review-2026-11-09` records the clean
checkout at `2768ae53c9ac569918baf709449e2c42451aa166`, including the
completed Extrude dismissal and Move/Copy work. The integrated upstream
parent is `ae1d85e5d4e32183258b3d301fb26b8687f4b969`.

To inspect the original state in a separate directory, use
`git worktree add --detach ../solidcraft-before-review ipados-pre-review-2026-11-09`.
To resume, read this file and inspect
`git log --oneline ipados-pre-review-2026-11-09..develop` and `git status`.
Keep subsequent work on the shared `develop` checkout.

The local tag `ipados-reviewed-2026-11-09` identifies the build verified on the
iPad. The tag `ipados-verified-2026-11-09` includes this verification record.
To undo just the review on a clean branch, inspect
`git diff ipados-pre-review-2026-11-09 ipados-verified-2026-11-09`, then use
`git revert --no-commit ipados-pre-review-2026-11-09..ipados-verified-2026-11-09`
and review and commit the resulting changes. This preserves both histories.

| Review area | Status |
| --- | --- |
| Development tooling, build integration and assets | Reviewed. Task protocol, CI grading, resources, assets and catalogue lists checked. |
| Project library, references and browser | Reviewed. Reference polling, legacy links and export cleanup verified. |
| Native workspace, input, session lifecycle and presentation | Reviewed. STEP export, sharing callbacks and Files cancellation passed on the physical iPad. |
| Rust session, bridge, renderer and native ABI | Reviewed. Adapter tests graded, Clippy, wasm, native linking and project-insertion render proof checked. |
| Fork edits to shared crates and dependency integration | Reviewed. Embedded import contract and multi-plane Extrude fixed. |

Compare the tag to the integrated upstream parent. For vendored solidcore,
review the fork's compatibility patch against the recorded dependency pin.
The pre-review adapter run reported the documented chamfer failure.
Local review uses the focused checks in TASK-COORDINATION.md.

### Development checks

The helper launched full CI for an unfamiliar path even though the fork requires
an explicit request for engine tests. A failing CLI regression reproduced this
with a fake Cargo. The helper now accepts a targeted check for that path and
still runs its built-in checks for other paths in the batch. All 19 protocol
tests passed, including explicit full CI, cache reuse and iPad reservation.

The iPad workflow now uses the repository's nextest/JUnit grader and runs
the native workspace harness. An ordinary Cargo test exit previously stopped
the workflow before its build step on the known chamfer failure. Local execution
of the revised adapter test and grading commands ran all 349 tests, with 348
passing and only the listed chamfer failure. The hosted workflow was not run.
The asset check verified attribution for 1,085 files. Icon and list checks passed.

The native resource generator used to discard 26 locales because they lacked
iPad-specific keys. The built app now contains the native command labels from
all 35 source catalogues. The Swift harness also verifies regional fallback and
Simplified/Traditional Chinese selection for Apple language identifiers.

### Assembly browsing

Building an occurrence row and resolving a joint endpoint repeatedly walked
the same assembly. The adapter now shares the validated placement list across
browser construction, scene construction and lookups within each operation.
All 24 assembly-filtered session tests passed.

### Embedded project imports

Strict command validation rejected the fork's `link: false` snapshot option.
The input contract now accepts it and describes its incompatibility with
reusing a linked component. A public command probe imported a saved box in
strict mode and verified that it had a body and no external links. The engine
library built on Rust 1.95. The engine test suite was not run.

The 605 vendored solidcore source paths matched the integration's pinned
checkout apart from the documented array-to-slice coercion in
`blend/blend_corner/mixed.rs`.

### Multi-plane Extrude

The command now retains one copy of the shared input parameters across face
groups. It still determines each automatic operation before the first cut can
alter a later face. All 13 face-extrusion adapter tests passed, including a
failure on a later plane that restores the original document and undo history.
Engine-library Clippy and formatting passed. The shared review covered the
fork's document, sketch, engine, GPU, locale and build-integration edits.

### Sketch projection

Project now passes the requested construction flag to the engine's single
`sketch.project` command. The adapter previously issued a second command and
trimmed undo history by hand. A regression reproduced the wrong curve type
when the engine default conflicted with the native form. All seven projection
tests passed, along with formatting and both adapter packages' all-target Clippy.

### Native project lifecycle

Foreground requests queued during a stale frame now get a fresh read. A
suspension save runs behind pending project operations, checks dirtiness and
uses the authoritative document's current path. Temporary export files have
one owner through conversion and transfer to the share sheet or Files picker.

Polling reads a small eligibility response and skips projects without links.
Managed references resolve by project directory. Readable links share one
status scan, older links acquire their first digest, and native code honors
the engine's access refusals before touching a path.

The workspace harness passed, including 944 layout cases and regressions for
file ownership, legacy links and redraw coalescing. The unsigned iPad build,
wasm adapter check and dependency-boundary check passed. The Mac GPU proof
inserted a linked project, updated its source, reopened the saved design and
verified both bodies. Local captures are under `target/ipados-review/`.

### Device diagnostic isolation

Debug check launches use a separate preferences suite and a temporary project
library, including legacy and recovery paths. Restarting an interrupted check
gets clean state. Ordinary launches retain the app's saved settings and library.
Frame-driven sketch diagnostics time out with a failure, and cancelled checks
or failed evidence writes can no longer report success on the affected paths.
The final unsigned build, preference and library isolation harness, and native
resource checks passed.

### Physical iPad verification

The signed build at `e3b759bc0` passed the STEP-sharing check on the unlocked
iPad Pro. The disposable fixture produced a STEP file, exercised UIKit share
cancellation and simulated completion, cancelled the Files picker and verified
temporary-file cleanup. No file was sent. The driver relaunched the ordinary
app and released the device. The fresh report and three captures are in
`target/ipados-review/`. The app-window captures show the presentation backdrop
but omit the system picker contents. Full engine CI and manual Pencil input
were outside this review's verification coverage.

Normal completion, conversion failure and scene teardown release export
snapshots. A process kill during conversion can leave a hidden snapshot beside
the project because relative links require the snapshot to share its directory.
