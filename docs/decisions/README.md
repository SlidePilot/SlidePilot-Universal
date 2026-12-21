# Architecture Decision Records

| ADR | Title | Status |
|---|---|---|
| [0001](0001-minimum-os.md) | Minimum OS: macOS 26 and iPadOS 26 | Accepted (iPhone: 0015) |
| [0002](0002-public-repo-english-gpl.md) | Public repository, English only, GPLv3 | Accepted |
| [0003](0003-app-store-distribution.md) | App Store distribution | Superseded by 0011 |
| [0004](0004-architecture.md) | One project, multiplatform target, local packages | Accepted |
| [0005](0005-pre-rendering.md) | Leaner pre-rendering cache | Accepted |
| [0006](0006-remote-protocol.md) | New remote protocol, shipping in 2.1 | Accepted (2.0 and remote mode: 0015) |
| [0007](0007-notes-companion-file.md) | Companion file for notes, drawings and settings | Accepted (location: 0012) |
| [0008](0008-ci-as-build-feedback.md) | GitHub Actions as build feedback | Accepted |
| [0009](0009-drop-touch-bar.md) | Drop Touch Bar support | Accepted |
| [0010](0010-native-design-first.md) | Native design first | Accepted |
| [0011](0011-universal-purchase-and-direct-download.md) | Universal purchase and free Mac download | Accepted (signing IDs: 0014; price: 0020) |
| [0012](0012-companion-file-location.md) | Companion file in the app container, folder access on demand | Accepted |
| [0013](0013-pdf-change-detection.md) | Detect PDF changes with a file presenter | Accepted |
| [0014](0014-commit-signing-ids.md) | Commit the bundle ID prefix and development team | Accepted |
| [0015](0015-iphone-and-remote-mode.md) | iPhone support and remote as a mode of the app, both in 2.0 | Accepted (pricing: 0020) |
| [0016](0016-drawing-engine.md) | Drawing: shared relative model, PencilKit input on iPad, own toolbar | Accepted (remote drawing: 0024) |
| [0017](0017-remote-wire-format-and-pairing.md) | Remote wire format, versioning, pairing and encryption | Accepted (remote drawing: 0024) |
| [0018](0018-mac-test-host.md) | Mac test host: capture and drive only the SlidePilot test build | Accepted |
| [0019](0019-slidepilot-file.md) | The `.slidepilot` file: export and import of a PDF's stored data | Accepted |
| [0020](0020-free-app-with-pro-purchase.md) | Free App Store app with the in-app purchase SlidePilot Pro | Accepted |
| [0021](0021-user-docs-on-github-pages.md) | User documentation in this repository, published with GitHub Pages | Accepted (changelog: 0023) |
| [0022](0022-feature-catalog.md) | Feature catalog instead of parity with SlidePilot 1 | Accepted |
| [0023](0023-changelog-from-github-releases.md) | Changelog from the GitHub releases | Accepted |
| [0024](0024-remote-drawing.md) | Drawing from the remote | Accepted |
| [0025](0025-icloud-sync.md) | iCloud sync of notes, drawings and deck settings | Accepted |

## Process
1. Propose the decision in chat with the product owner (context, options, recommendation).
2. Only after approval, write the ADR with the next free number using the template below, and update this index in the same PR.
3. Accepted ADRs are not edited. To change a decision, write a new ADR and mark the old one `Superseded by NNNN`.

## Template
```markdown
# NNNN – Title

- Status: Proposed | Accepted | Superseded by NNNN
- Date: YYYY-MM-DD

## Context
## Decision
## Consequences
```
