# 0012 – Companion file in the app container, folder access on demand

- Status: Accepted
- Date: 2026-11-12

## Context
ADR 0007 introduced one companion file per PDF (notes, drawings, per-document settings) and left its location open until sandbox and iPad file access were verified. The Phase 1 prototype (issue #9, [findings](../prototypes/file-access.md)) showed on macOS (local folder) and iOS (iCloud Drive):

- Without a folder grant a sandboxed app reaches only the opened PDF and its own container. It cannot write next to the PDF, read legacy notes or read videos. Related items (`NSIsRelatedItemType`) did not help.
- On macOS the app can see that a file next to the PDF exists; on iOS it cannot.
- One folder grant gives full access to the folder. Stored as a bookmark it works for other PDFs in the folder and after relaunches.

## Decision
- The companion file lives in the **app container**. It is matched to its PDF through a security-scoped bookmark (and the `documentIdentifier` where the system provides one), so renames and moves keep the match.
- Container entries that contain notes or drawings **do not expire**. The expiry of the old per-document settings applies only to entries that hold nothing but settings. It was 28 days in the old app; the new app uses 12 months (SET-03, amended 2026-11-15), so decks presented once a year keep their settings.
- Access to the PDF's folder is requested **only when needed** and stored as a bookmark:
  - when the PDF references neighbouring files (`\movie`, `run:` links; NAV-06/07), on all platforms;
  - on macOS, when a legacy notes file exists next to the PDF (NOTES-08).
- On iPadOS legacy notes are not detected automatically. An **Import Notes…** command imports an RTF file (parity deviation of NOTES-08, approved by the product owner).
- Whether a stored folder grant covers a PDF is decided by file system relationship, not by comparing path strings.

## Consequences
- Notes and drawings are saved without any prompt, on every platform and location.
- Notes do not travel with the PDF to another device or into a copied project folder. Sync is out of scope for 2.0; iCloud sync is evaluated for 2.1 (#93). A PDF that is copied, moved to another volume or downloaded again loses the bookmark match; the app then offers to take over the orphaned entry (NOTES-12). To move or keep them, users export a `.slidepilot` file with notes, drawings and settings (NOTES-11, amended 2026-11-16); RTF export (NOTES-06) stays for notes alone. The stored data overview in Settings (SET-07) shows what the container holds.
- Users who present videos or keep legacy notes grant folder access once per folder.
- NOTES-08 is `changed` (iPad import instead of auto-load). DOC-10, NOTES-10 and SET-02 notes reference this ADR.

## Amendment (2026-11-18, #25)
- Each PDF has one versioned JSON file in Application Support (`CompanionFileFormat` in SlidePilotCore). New fields are optional, so older files stay readable; files from a later version are used but never overwritten.
- Text notes are stored as one RTF document per page with the format tag `rtf` (product-owner decision). RTF names fonts instead of storing platform font objects, so the same notes open on Mac and iPad.

## Amendment (2026-12-01, #168)
- Build steps of a frame share one text note (NOTES-14). Notes stay **one RTF document per page**: an edited shared note is written to every page of its frame, so versions before 2.1 and a changed frame detection still show it. A note that is not edited is not copied, only shown on the other steps.
- `notes` gains the optional field `separatePages` (page indices whose frame does not share one note). It is written only when used and read leniently, because the notes are complete without it. The format versions of the companion file and the `.slidepilot` file stay 1; an older version that saves the file drops the field, and the pages keep their notes.

## Amendment (2026-12-03, #297)
- Each slide has two canvases, the slide and the white canvas, each with its own strokes (DRAW-04). The drawings keep the format tag `relative-strokes` and the format versions of the companion file and the `.slidepilot` file stay 1.
- Per page, `background` stays the visible canvas and `strokes` its strokes, as in 2.0. The new optional field `hiddenStrokes` holds the strokes of the other canvas and is written only when there are some.
- Version 2.0 reads such a file as before and shows the visible canvas. If it saves the file, it drops the hidden strokes, which 2.0 would have deleted on switching the canvas anyway. A new format tag was rejected: 2.0 would fail the whole entry and hide its notes too.

## Amendment (2026-12-22, #300)
- A highlighter stroke is stored in the same `strokes` and `hiddenStrokes` lists as pen strokes, with a fully transparent color (alpha 0) and the optional field `tool` (`"highlighter"`). Pen strokes are stored as before, without the field. The format tag and the format versions of the companion file and the `.slidepilot` file stay 1. The remote protocol (ADR 0024) and the sync record (ADR 0025) carry only a color per stroke, so there the transparent color alone stands for the highlighter; their formats do not change.
- Versions before the highlighter draw every stroke as a thin line in its stored color, so they show nothing for a highlighter stroke (product-owner decision: an earlier version does not show highlighter strokes). They keep the stroke when they save, because they write back color and points; they drop `tool`. A stroke without `tool` and with alpha 0 is therefore read as a highlighter stroke; a pen stroke is never transparent. An unknown tool name is read by the same rule, so a later tool does not make the drawings unreadable.
- Rejected: a list of their own for highlighter strokes. An earlier version rewrites the whole entry from what it read on every save (a note, a stroke, the last-opened date), so it would delete that list the first time it saves. Rejected: a higher format version for entries with highlighter strokes. Earlier versions then treat the entry as read-only and silently stop saving notes and drawings for that PDF.
- In an earlier version, Clear Drawing also removes the invisible highlighter strokes of the visible canvas, undo can step over one, and its PDF export writes them as invisible annotations.
