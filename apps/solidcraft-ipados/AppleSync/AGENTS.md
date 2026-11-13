# Apple project sync services

The user requested iPad and macOS project sync through Apple's Network framework
and iCloud Drive on 2026-11-13. This directory is a narrow extension of the native
file-service exception in `../AGENTS.md`: Foundation, Network, Security and
CryptoKit services may be shared with a macOS helper. The desktop UI remains
Rust; the helper only handles authenticated transport, revision archives,
security-scoped file access and device identity. It never evaluates CAD or
implements modelling commands, geometry, rendering or the design format.

Keep complete `.solidcraft` payloads opaque. Sync metadata belongs in separate
revision archives. All remote bytes are hostile: cap messages, validate hashes
and paths, preserve conflicts, and never grant editing before the receiving host
has loaded the saved revision. Use Keychain for pairing secrets. Bonjour does
not establish trust. Default project sync is off.

Tests compile as standalone macOS executables. Never use an emulator. A local
Network test needs socket permission; file coordination needs access to Apple's
coordination service. Compilation and loopback tests do not prove a physical
iPad-to-Mac workflow or iCloud delivery time.
