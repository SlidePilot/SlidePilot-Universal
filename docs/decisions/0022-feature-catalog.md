# 0022 – Feature catalog instead of parity with SlidePilot 1

- Status: Accepted
- Date: 2026-12-03

## Context
SlidePilot Universal began as a rewrite of SlidePilot 1 for macOS, and `docs/feature-parity.md` made the old app the binding reference: every feature had to match the old behavior unless a row recorded a deviation. By 2.1 every row was implemented, changed or dropped, and the app has grown well beyond the old one (iPad, iPhone, remote mode, zoom, frames, Pro). Comparing each change with the old app no longer helps.

## Decision
- SlidePilot 1 is no longer a reference for behavior or design. Changes are designed for the current app; a change of existing behavior still needs the product owner's approval.
- `docs/features.md` replaces `docs/feature-parity.md`. It describes what the app does today, keeps the feature IDs, and has only the statuses `done` and `planned` (a planned row names its open issue, checked in CI).
- Removed with it: the columns about the old app (source, docs, native replacement, milestone), the `changed` and `dropped` statuses, the lists of inconsistencies and known defects of the old app, the parity reviewer and the read access to the old app's code.
- The only remaining tie to SlidePilot 1 is data: its notes files stay importable (NOTES-06, NOTES-08, NOTES-09), and settings keep their `UserDefaults` keys so they carry over.
- The donation hint of the free Mac download moves from `DROP-03` to `SET-08`; it is a feature, not a dropped item. No other ID changes.

## Consequences
- Earlier ADRs and the Phase 1 findings in `docs/prototypes/` still mention parity and the old app. They are a record of how decisions were made and are not edited; where they conflict with this ADR, this ADR wins.
- The old catalog, with its history of decisions, stays available in git history.
