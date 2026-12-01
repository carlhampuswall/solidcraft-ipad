# SolidCraft 0.53.0 upstream update on iPad develop

The December 1 update brings 1,398 upstream commits into local `develop`,
from the November 30 upstream tip `41d0a70242` through
`f226caa5adff1cb1c637922a95c97070f3510a7b`. The first parent is
`06aaafec6578cb6c3b7cb7c423673c23c4446531`. Upstream still identifies
this build as SolidCraft 0.53.0.

## Integration decisions

- The GPU capture conflict was resolved by retaining the iPad's prepared model,
  guide and selection layers in upstream's capture path.
- The iPad preview and Metal renderer preserve the motion slot on copied
  meshes and lines. Native guides, handles and other static geometry use slot
  zero. Bodies assigned an upstream motion slot use the shared renderer's
  motion-aware path. The native bridge draws opaque open sheets alongside solids
  and glass, keeps their selection ranges, and counts only closed geometry
  when drawing a section.
- In an active sketch, determined construction curves keep their dashes and
  use the native constrained-curve colour. The dash display still follows the
  construction-dash and appearance preferences. Ordinary sketch drawing uses
  upstream point merging. A native standalone point can still request a
  separate, coincident point.
- Live links use upstream's transitive cycle check and content fingerprint.
  An embedded Files import can still copy a component without recording a
  link to its temporary source. On a real cycle the native adapter returns
  its existing `refused` error with the upstream chain of file names.
- Nineteen upstream changes and the fork's four pending changes share design
  format 77. Drawings with the new long-edge-name change use drawing format 14.
  The streaming reader retains internal face-profile sketches. The Move
  feature keeps its ordered rotations while upstream tracks the frame used by
  a moved Form's supports separately from its source frame.
- The browser offline test conflict resolved to upstream's expectation for
  the single WebAssembly download. The harness waits for the scoped cache's
  completion marker before checking the overlapping update.

## Verification

Local logs are in `target/upstream-20261201/`. The Rust toolchain is 1.99.1.

| Check | Result |
| --- | --- |
| Layers and application geometry | Against the upstream parent, all 52 crates passed the layer check. The geometry check found no new sites and reported ten stale ledger entries. |
| iPad dependency boundary | Passed for 44 shared crates and 465 resolved CAD packages. |
| Native workspace and catalogues | All 944 layout cases and 57 tool-icon mappings passed. Checked 39 locale files and 1,723 English native labels. |
| Repository checks | Assets, icons, licences, lists, skills, UI containers, UI message IDs, package includes and mesh decisions passed. |
| Pending format fold | The harness merged the synthetic pending changes and folded them into design version 77 and drawing version 14. |
| Browser offline/update | All 20 stand-in scenarios passed, including overlapping downloads. |
| Documents and file handling | All 93 selected document tests and all 10 selected I/O tests passed, including iPad format migration, moved component supports, file locks and generator metadata. |
| iPad bridge and session on macOS | All 43 bridge tests passed. Session tests passed 326 of 327, including embedded assemblies, determined construction curves and native point snapping. |
| GPU capture on macOS | All 14 capture tests passed with a GPU required, including interleaved host-prepared images and live animation sequences. |
| Rust formatting, desktop lint and WebAssembly compilation | Formatting passed. macOS Clippy passed with warnings denied for the desktop app, CLI, engine, UI, GPU viewport and both adapters. The web app and both adapters compiled for WebAssembly with warnings in shared code. |
| Unsigned device-target iPad build | Xcode built the arm64 app and its debug symbols for a generic iPadOS device. The native build reported an unused Rust helper, an unreachable Swift catch, the compact-unwind table size warning and skipped App Intents metadata extraction. |

The [November 30 integration](UPSTREAM-INTEGRATION-2026-11-30-053.md) records
the same tangent-chamfer failure seen in this run. The kernel refuses the
smooth edge at `(20, 2, 10)`, where the two faces are tangent. Full engine CI
and physical iPad acceptance remain pending for release qualification.
