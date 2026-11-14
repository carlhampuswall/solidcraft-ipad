# Apple project sync

SolidCraft can exchange unchanged native design snapshots through two transports:
an authenticated Apple Network connection and a user-selected iCloud Drive
folder. Local saves remain available offline. Sync is off until enabled.

## Set up

1. Enable **Project sync** in the iPad Projects menu and **File > Project sync**
   on the Mac. Existing iPad library projects receive an initial backup; on the
   Mac, use **Sync current project** to share a saved design.
2. Choose the same **private** backup folder in iCloud Drive on both devices.
   This enables automatic pairing through that folder. Folder access is retained
   through native bookmarks. No custom iCloud container, CloudKit database, app
   account, hosted server or new cloud billing account is needed.
3. Leave both apps open while iCloud transfers their public device records. With
   exactly one other device record, each app selects the other device and starts
   the nearby connection automatically. Both apps need local network permission;
   start with both apps on the same local network. The initial pairing depends on
   iCloud propagation, even though later project updates use the direct connection.
4. If the folder contains more than two devices, choose the intended counterpart
   from the device list on **both** devices. An existing counterpart selection is
   retained. A listed cloud device may be offline; its record alone does not
   establish a nearby connection.
5. Start sharing from one project. Open its synced counterpart on the other
   device rather than independently importing the same file twice: library
   project UUIDs, not filenames, identify a shared project.

The selected folder establishes trust for automatic pairing. Anyone who can
write to it can enroll a device. Use a private folder; this is not a check of
Apple Account identity or proof that every device belongs to the same person.

You can still create a pairing code on one device and enter it on the other.
Using a manual code disables automatic folder pairing so the two methods do not
replace each other's connection keys. Keep the code private. To return to folder
pairing, enable **Pair nearby devices through this iCloud folder** on the Mac or
use that action on the iPad; choosing a folder on the iPad also re-enables it.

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

If both devices remain viewers after recovery or a restart, **Edit here** can
request the selected saved revision from the other viewer. Reconnection alone
never grants editing. Simultaneous requests choose one editor deterministically;
the receiving host must still acknowledge loading the revision.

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

If devices have selected different historical heads, handoff can remain locked
rather than choose a branch. Disconnect nearby sync and select the same revision
through **Recovery history** on both devices before requesting editing again.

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

## Pairing identities

Automatic pairing writes public `.scpeer` device records alongside the revision
archives. A record identifies a device and its X25519 public key. The corresponding
private key stays in that device's Keychain; it is never written to the cloud
folder. Devices derive a shared connection key through X25519 and HKDF, binding
both device UUIDs and public keys in a deterministic order. The derived secret
also stays out of the cloud folder.

The first accepted public key for a device UUID is pinned locally. A replacement
key for that UUID is rejected instead of silently trusted. A reinstall or identity
change can therefore require manual pairing: create a pairing code on one device
and enter the same code on the other. Switching to a manual code disables the
folder pairing path; it does not rewrite an existing public-key pin.

Public device records persist when a device is offline or no longer used. Stale
records can prevent the two-device automatic choice. Select the current
counterpart on both devices rather than treating every listed record as an
available peer. The app does not automatically prune these records.

Both pairing methods authenticate the direct connection with TLS 1.2 PSK. Manual
pairing codes contain a cryptographically random 256-bit key. Discovery
advertisements are untrusted. Frame lengths, archive sizes, names, ancestry and
payload digests are checked before use. Current payload limit is 128 MiB and
history depth is bounded at 16,384 ancestors; exceeding a limit reports an error
and leaves the saved project available locally.

The version 2 connection greeting includes a fresh session UUID for each native
transport start. A restarted app can replace its previous authenticated socket
without waiting for that socket to time out. Retired sessions and delayed older
connections cannot replace the current session. Both devices must use this
greeting version; the earlier development greeting is rejected. Pairing keys and
backup archives remain compatible across this transport change.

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
under `TASK-COORDINATION.md`. Loopback networking or compilation cannot establish
physical-device results.

Physical acceptance on 2026-11-14 used a separate signed iPad test app and a Mac
acceptance app, with a disposable project and private iCloud folder. It confirmed
folder-based pairing without entering a code, saved-state transfer and editor
handoff in both directions, and rejection of modelling changes on the viewer.
With nearby pairing disabled on the Mac, archives reached both devices through
iCloud. Recovery retained both branches of a conflict and opened the selected
revision. Cloud delivery sometimes took minutes and continued across a relaunch;
the 15-second scan interval did not imply a 15-second delivery time.

Restart testing also exposed two recovery regressions: desktop reserialization
changed cache bytes and caused a false stale-copy lock, and two persisted viewers
could not request ownership while connected. Subsequent physical runs verified
exact-byte recovery, explicit ownership recovery when both devices were viewers,
and reopening received files without the false lock. A separate transport
regression retained an old authenticated connection after the other app restarted;
the version-2 greeting distinguishes each process session.

Candidate `a93cb011` passed Mac-only restart and handoff, followed by a separate
iPad-only restart and return handoff with the Mac left running. The final Mac edit
changed the test extrusion from 16 to 17 mm. Both devices retained the identical
revision archive, the iPad rejected viewer edits, and **Open project** reopened the
current Mac working file without a stale-copy lock. The Mac measured the expected
3400 mm³ volume, and iCloud metadata reported the new backup uploaded. Evidence is
in the ignored `target/apple-project-sync-device/handoff-resume-session.json`, with
links to the earlier cloud-only, conflict and backup-restore cases. Earlier failed
and partial session records remain preserved.

The acceptance helper uses ad-hoc signing, whose Keychain identity changes after
a rebuild. **Always Allow** can therefore prompt again for the rebuilt helper or
for its other Keychain item. The unchanged candidate restarted without another
prompt. Consistent certificate-based signing across updates remains a packaging
follow-up. Background/suspension, physical Pencil input and signed distribution
remain separate checks.
