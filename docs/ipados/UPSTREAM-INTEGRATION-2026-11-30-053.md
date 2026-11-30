# SolidCraft 0.53.0 on iPad develop

On 2026-11-30, the iPad fork integrated 1,524 upstream commits from
`8a6d7cbaa2` through `41d0a70242bd176a0b6fdf01b3c845b943f6dbb2`.
The first parent is `f4fc776c386d8d2eab788ee1c11e2d4c5caea479`.

## Integration decisions

- The native document reader preserves internal face-profile sketches when it
  streams a design. Upstream folded design format 76 and drawing format 13.
  The fork's four pending design changes make its current design format 77.
  The migration regression uses the pending-change names written by the
  previous iPad build to distinguish its version 76 from upstream version 76.
- Sketch profile capture preserves both complete drawn boundaries split by
  projected edges and upstream's resizable selections of free curves.
- Native component insertion can still embed a project without retaining its
  source. Live links use upstream's update, reuse and flexible-occurrence
  handling. A flexible occurrence requires a live link.
- The Metal renderer passes body and face finishes to the shared renderer.
  Opaque bodies with a plain colour still use the native instancing path.
  Selection and construction overlays keep their own colours.
- Native icon generation uses the shared palette resolver. The desktop
  translation tables and compile-time message IDs use the same shared keys.
  UIKit reads its messages from the source catalogs.
- iPadOS uses file-lock expiry when process information is unavailable.
  Its session obtains geometry record types through the shared kernel API.
- The CLI library now owns script detection for both the command-line binary
  and the macOS application bundle.

## Verification

Checks used Rust 1.99.1. Local logs are in `target/upstream-20261130-053/`.

| Check | Result |
| --- | --- |
| Fork compatibility against the upstream parent | Layer checks passed for 52 crates. The app-geometry check found no new sites. |
| iPad dependency boundary | Passed for 44 shared crates and 465 resolved CAD packages. |
| Native workspace | All 944 layout cases and 57 tool-icon mappings passed. |
| Unsigned iPad app | Xcode built the arm64 app and its debug symbols for a generic iPadOS device. The linker warned that the unwind data exceeded its compact-table limit, as in the previous integration. |
| Document and file handling | All 92 selected document tests and all nine file-lock tests passed, including the iPad 0.52 save/reopen regression. |
| iPad bridge and session on macOS | All 42 bridge tests passed, including the body and face finish regression. Of 325 session tests, 324 passed. |
| Catalog and repository checks | All six message macro tests and the desktop catalog regression passed. Formatting, whitespace, assets, icons, licences, lists, skills, UI containers, UI message IDs, package inputs and mesh decisions passed. |
| Pending format fold | The harness merged independent changes and folded them into design version 77 and drawing version 14. |
| Desktop and web compilation | macOS Clippy passed with warnings denied for the desktop app, CLI, engine, UI, GPU viewport and both iPad adapters. The web app and both adapters compiled for WebAssembly with upstream warnings. |
| Browser offline/update | All 20 stand-in scenarios passed on retry, including overlapping downloads. The harness now reads the completion marker written for the scoped cache. An earlier run hit the Chrome update race tracked in upstream issue 14591. |

The session failure was the [previously recorded](UPSTREAM-INTEGRATION-2026-11-29-052.md)
tangent-chamfer case. The kernel still refuses the smooth edge at
`(20, 2, 10)` where the two faces meet tangentially.

Full engine CI and physical iPad acceptance remain pending for release qualification.
