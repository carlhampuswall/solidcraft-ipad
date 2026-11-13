# Apple project sync

SolidCraft can exchange unchanged native design snapshots through two transports:
an authenticated Apple Network connection and a user-selected iCloud Drive
folder. Local saves remain available offline. Sync is off until enabled.

## Set up

1. Enable **Project sync** in the iPad Projects menu and **File > Project sync**
   on the Mac. Existing iPad library projects receive an initial backup; on the
   Mac, use **Sync current project** to share a saved design.
2. Create a pairing code on one device and enter that code on the other device.
   The code is a random secret stored in the device's Keychain. Keep it private.
3. Choose the other device from the nearby device list. Both apps need local
   network permission. Start with both apps open on the same local network.
4. Choose the same backup folder in iCloud Drive on both devices. Folder access
   is retained through native bookmarks. No custom iCloud container, CloudKit
   database, app account, hosted server or new cloud billing account is needed.
5. Start sharing from one project. Open its synced counterpart on the other
   device rather than independently importing the same file twice: library
   project UUIDs, not filenames, identify a shared project.

The cloud folder contains immutable `.screvision` archives. Each contains bounded
sync metadata and the original `.solidcraft` payload with a SHA-256 digest. It is
an app-managed backup folder, not a folder of directly editable design files.
Use **Recovery history** to restore a revision through the app. Retaining every
revision consumes storage; this first implementation does not prune backups.

## Editing and handoff

One connected device edits each shared project. The other can inspect and move
its camera. **Edit here** asks the editor to freeze modelling, save its last
committed state and send that revision. Editing is granted only after the other
host acknowledges loading that checkpoint. A failed save, failed load or dropped
connection must not grant both devices editing rights.

An engine gate blocks modelling commands and rejects revoked background work;
the existing engine's file `read_only` option alone does not provide that rule.
Draft previews are not committed by networking. Finish a draft before switching
devices if its changes should become part of the project.

A registered Mac file that differs from its current synced revision also stays
locked. Its local contents are preserved; use **Open project** in the synced
project list to continue from the current copy, or save a separate local copy.

A disconnected viewer remains locked. **Edit offline** explicitly starts local
editing. If both devices work independently, their revisions are preserved as
branches. Recovery history allows choosing which revision to continue from while
disconnected. CAD timelines are not automatically merged.

## Delivery and recovery

Each revision carries its project UUID, revision UUID, full bounded ancestry,
name, creation date and content digest. Timestamps are display information, not
an ordering rule. Repeated delivery is harmless; an old cloud archive cannot
replace a descendant received over the nearby connection. Different descendants
of the same saved revision are conflicts, not last-writer-wins replacements.

Only the native project payload is transferred. External referenced files and
device-specific security bookmarks are not included or automatically relinked.
The Rust engine retains its normal reference validation and recovery behavior.

Snapshots and the local index are atomically written and flushed. Startup
recovers archives written before an interrupted index update. Cloud provider
reads and writes are coordinated and run separately from the connection queue.
Cloud scanning runs approximately every 15 seconds while the service is active;
that is not an iCloud delivery guarantee. The UI reports local backup-folder
completion separately from Apple's eventual upload.

Nearby transfers send complete snapshots after saves, not individual pointer
events or CAD commands. The iPad's existing autosave debounce is 1.5 seconds;
large files and model reconstruction add latency. This is fast saved-state sync,
not a guarantee of instantaneous modelling or internet-wide live collaboration.

Pairing uses TLS 1.2 PSK with a cryptographically random 256-bit key. Discovery
advertisements are untrusted. Frame lengths, archive sizes, names, ancestry and
payload digests are checked before use. Current payload limit is 128 MiB and
history depth is bounded at 16,384 ancestors; exceeding a limit reports an error
and leaves the saved project available locally.

## Platform boundary

`apps/solidcraft-ipados/AppleSync` contains the shared native services. The iPad
host calls them directly. The Rust Mac app uses a small embedded Swift helper
over bounded local standard-input/output messages. The helper never evaluates
CAD, drives a camera or implements a second design format. The existing Rust
engine opens, validates, evaluates and saves all active designs. Shared Rust
libraries retain their non-Apple and wasm boundaries.

## Verification

Run `apps/solidcraft-ipados/scripts/check-sync.sh` for revision-store and fake
transport coordinator regressions. `--network` also runs real Bonjour/TLS
transport checks. These standalone macOS tests do not launch CAD or an emulator.
File coordination needs Apple's coordination daemon and the real transport check
needs local sockets; restricted sandboxes can deny those services.

Also run the native workspace harness, iPad device-target compilation and the
affected Rust checks. The engine test suite requires a separate explicit request
under `TASK-COORDINATION.md`. Physical iPad/Mac handoff, background transitions,
actual iCloud propagation and signed distribution remain separate acceptance
checks; loopback networking or compilation cannot establish those results.
