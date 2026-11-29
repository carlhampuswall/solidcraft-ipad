# Upstream integration on 2026-11-29

The local `develop` merge brings in 10,589 upstream commits through
`8a6d7cbaa23fee9d4a0a70a1e8c996cc2def1cff`, including the SolidCraft 0.52.0
version bump. Its first parent is `c2e023e134b2b8834bcde09cddb1eb1676dacaa2`.

## Compatibility decisions

- Move keeps the native editor’s ordered, expression-based turns and shared
  pivot. The evaluated transform also carries upstream construction geometry,
  threads, captured copies, and drawing callouts. Edge- and face-based turns
  remain available through the same Move feature.
- Linked designs retain the native host’s embedded import and upstream’s
  resource and placement handling. Scoped Capture Position retains the native
  selection scope and uses upstream timeline steps. Native joint validation
  accepts upstream sketch-point and between-face origins through the shared
  resolver.
- Grouped face extrusions continue to capture boundaries before changing any
  source face. Drawn sketch regions keep their original complete boundaries
  when reference edges divide the region. Other ambiguous regions use upstream
  curve-side identities when available.
- Opening a native feature form keeps automatic body names automatic. The Point
  tool preserves a separately selectable point when snapping to an existing one.
  Coincident between curve endpoints follows upstream’s shared-point behavior.
- Isolate persists the resulting visibility. Its restore snapshot belongs to
  the open session and its undo history.
- The Metal bridge adopts the upstream renderer interfaces and keeps its model,
  guide, and highlight layers. The shared Rust camera continues to serve native
  gestures and `view.navigate`.
- Upstream folds design format 75 and drawing format 12. Four iPad fork
  changes remain pending, so this build writes design format 76. The existing
  loader recognizes pending change names on older fork files.
- iPadOS uses the shared fallback paths for unavailable RAM probes and for
  checking whether another process owns a file lock. STEP parser limits and
  time-based file-lock expiry still apply. The iPhoneOS CAD dependency boundary
  continues to exclude the desktop process and memory probe dependencies.
- iPadOS uses standard-library backtrace capture. Upstream’s crash symbol index
  remains enabled on desktop, where its address-capture dependency builds.

Changes a default: no additional fork defaults changed.

## Verification

Rust checks used 1.99.1. Logs are in `target/upstream-20261129-052/`.

| Check | Result |
| --- | --- |
| Rust formatting and whitespace against the upstream parent | Passed |
| Assets, icons, licences, lists, skills, layers, UI containers, and mesh decisions | Passed |
| App geometry against the upstream merge parent | Passed on the merge commit |
| Pending-format merge and fold harness | Passed, with synthetic folds into design v76 and drawing v13 |
| Document regression tests | 68 format tests and 9 feature-walk tests passed |
| iPadOS CAD dependency boundary | Passed for 42 shared crates and 465 resolved CAD packages |
| Native workspace harness | Passed 944 adaptive cases and 57 tool icon mappings on macOS |
| Unsigned iPad app | Passed, including arm64 Rust, Swift/UIKit, and Xcode bundle validation |
| iPad bridge tests | 42 passed on macOS |
| iPad session tests | 324 passed on macOS. The existing tangent-chamfer case failed |
| macOS Clippy | Passed for the desktop app, CLI, UI, viewport, and both iPad adapters. Final engine and adapter library recheck passed with `-D warnings` |
| WebAssembly | Passed for the web app and both iPad adapters, with upstream warnings |
| Browser offline/update harness | Passed in Chrome with the stand-in app |

The kernel still refuses the smooth edge at `(20, 2, 10)` in the tangent
chamfer regression. The [0.44.0 integration](UPSTREAM-INTEGRATION-2026-11-17-044.md)
records the same refusal. The regression remains enabled.

The final unsigned iPad relink used a temporary in-binary DWARF setting. The
linker reported that the Rust unwind data exceeded its compact-table limit.

Full engine CI and device acceptance remain pending for release qualification.
