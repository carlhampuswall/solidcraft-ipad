# SolidCraft 0.57.0 on iPad develop

On 2026-12-06, local `develop` integrated 6,883 upstream commits after
`f226caa5ad`, through the SolidCraft 0.57.0 release at
`ab809e22d376cf49f4bfc7e88c0273657f4c1455`. The first parent is
`7372f5706565ad2b587c2286d09da4e96f9ea996`.

## Integration decisions

- The engine's grouped face extrusion uses the pre-edit model to infer whether
  to add or remove material. It keeps upstream validation and component handling
  and returns the bodies from every group to the native caller.
- The standalone native point command uses upstream's per-point merge controls
  to keep snapped points separate when requested. Ordinary drawing follows
  upstream's joining rules.
- The native sketch editor uses upstream measurements for driven offsets and
  keeps the saved gap visible for driving spline and topology-changing offsets.
- A floating assembly joint is placed on a full solve. The native undo test
  now checks the analytically derived 45-degree pose restored after undoing
  suppression. A drive on the suppressed joint leaves its value and history intact.
- The desktop Move editor keeps ordered rotations when reopening a feature or
  switching to Translate. The existing iPad moves retain their saved pivots and
  rotation order.
- Upstream adds protection against saving over a file changed by another
  program. The native adapter exposes its error and preserves the last working
  recovery copy when a save is refused.
- The current design format is 81, comprising upstream's folded format 80,
  the pending OBJ change and four pending iPad changes. The current drawing
  format is 17. The design reader recognises both iPad format 77 histories.
- Upstream's Solidcore source is unchanged by the fork delta. The Cargo lock
  records both native adapters at 0.57.0 alongside upstream's pinned versions.
  Instruction file wording was shortened to fit the repository's size checks.

## Verification

Checks used Rust 1.99.1. Local logs are in `target/upstream-20261206/`.

| Check | Result |
| --- | --- |
| Native workspace, icons and catalogs | 944 layout cases and 57 tool icon mappings passed. Static Swift message IDs and placeholders resolve across the 39 source catalogs. |
| iPad dependency boundary | Passed for 59 shared crates and 494 resolved CAD packages. |
| Repository checks | Passing results for formatting, skills, lists, attributed assets, icons, UI containers, UI message IDs, package includes and mesh decisions. Licences identified the notice update handled by upstream's generated-files workflow. |
| Layers and application geometry | All 67 crates passed the layer check. Against the upstream parent, application geometry found no new sites. |
| Pending format fold | The synthetic fold passed for design version 81 and drawing version 18. |
| GPU capture | All 15 capture tests passed on the Mac GPU. |
| WebAssembly | The web app and both native adapters compiled, with warnings in upstream code. |
| Documents and file handling | All 105 selected document tests and all 10 selected I/O tests passed. |
| Desktop Move editor | All 140 Move tests passed. |
| iPad session and bridge tests | Session tests passed 328 of 329. All 43 bridge tests passed. |
| Desktop lint | Clippy passed with warnings denied for the desktop app, CLI, engine, desktop UI, GPU viewport and both iPad adapters. |
| Unsigned device-target iPad build | Xcode built the arm64 app for a generic iPadOS device. The source snapshot and staged catalogs excluded concurrent workspace edits. The linker again warned about compact unwind table size. |

The only session failure is the [existing tangent-chamfer case](UPSTREAM-INTEGRATION-2026-12-01.md). The kernel refuses the smooth edge at `(20, 2, 10)`, where the two faces are tangent. Browser tests, full engine CI and physical iPad acceptance remain pending.
