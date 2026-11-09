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

| Review area | Status |
| --- | --- |
| Development tooling, build integration and assets | Pending |
| Project library, references and browser | Pending |
| Native workspace, input, session lifecycle and presentation | Pending |
| Rust session, bridge, renderer and native ABI | Pending |
| Fork edits to shared crates and dependency integration | Pending |

Compare the tag to the integrated upstream parent. For vendored solidcore,
review the fork's compatibility patch against the recorded dependency pin.
The pre-review adapter run reported the documented chamfer failure.
Local review uses the focused checks in TASK-COORDINATION.md.
