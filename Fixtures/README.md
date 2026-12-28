# Test fixtures

Sample LaTeX Beamer documents for prototypes, tests and manual checks. The `.tex` sources and the compiled PDFs are both committed, because CI has no LaTeX. All content is generated and free of personal data.

## Files

| File | Pages | What it covers | Feature IDs |
|---|---|---|---|
| `plain-slides.pdf` | 6 | Plain slides: title, bullets, formula, table, TikZ figure | – |
| `plain-slides-notes.rtf` | – | SlidePilot 1 notes file for `plain-slides.pdf`, see below | NOTES-08, NOTES-09 |
| `links_Notizen.rtf` | – | SlidePilot 1 notes file for `links.pdf` with edge cases, see below | NOTES-08, NOTES-09 |
| `plain-slides.slidepilot` | – | `.slidepilot` file for `plain-slides.pdf`: text notes on slides 1, 2 and 4, a blue stroke on slide 1, an orange stroke on a white sheet on slide 2, navigator shown, text notes mode. Written by hand in the format of ADR 0019; import it into another PDF to see the mismatch warning | NOTES-11 |
| `notes-right.pdf`, `notes-left.pdf`, `notes-top.pdf`, `notes-bottom.pdf` | 4 | `show notes on second screen=<position>`, **no** keyword. Slide 2 has an internal link (see [Links in split-notes decks](#links-in-split-notes-decks)); slide 3 has no notes | NOTES-01, NOTES-02 |
| `rotated-notes-right.pdf` | 6 | Split notes on the right on rotated pages: pages 2–5 have `/Rotate` 0, 90, 180, 270, and the content is stored turned back by the same angle. Displayed, every page shows the slide on the left and the notes on the right. With Split ▸ Right, the audience must see the slide ("Audience half shows this slide.") on every page. Built from `notes-right.pdf`; it has no links | NOTES-02 |
| `keyword-sp-right.pdf`, `keyword-sp-left.pdf`, `keyword-sp-top.pdf`, `keyword-sp-bottom.pdf` | 4 | Same decks with the PDF keyword `SP-Right` / `SP-Left` / `SP-Top` / `SP-Bottom`. Should open in Split mode with that position | NOTES-03 |
| `keyword-lowercase.pdf` | 4 | Notes on the right, keyword `sp-right`. Keywords are case-sensitive, so this must **not** be detected | NOTES-03 |
| `keyword-mixed.pdf` | 4 | Notes on the left, Keywords entry `Beamer, SP-Left` (one string in the PDF). PDFKit splits the string at the comma and trims the spaces, so `SP-Left` is detected (checked by `SplitNotesTests`, NOTES-03) | NOTES-03 |
| `text-annotations.pdf` | 7 | Notes as text annotations (`/Text`), written with pdfTeX's `\pdfannot`: page 1 none; page 2 two visible sticky notes (one with a CR line break); page 3 two hidden zero-size notes (flags Print and Hidden, `/F 6`), the second as UTF-16 text; pages 4–5 two build steps of one frame with their own notes; page 6 `/Rotate 90` with a hidden and a visible note; page 7 a square annotation with contents and an empty note, both left out, and one note that shows. No note icon may be drawn on any slide. The text of each note says where it belongs | NOTES-15 |
| `links.pdf` | 5 | Internal links (`\hyperlink`, Beamer navigation symbols), `https` and `mailto` URL links | NAV-05 |
| `media.pdf` | 4 | Page 2: `\movie` (multimedia package) with `media/test-pattern.mp4`. Page 3: `\href{run:…}` to the video and to `plain-slides.pdf` | NAV-06, NAV-07 |
| `media-without-video.pdf` | 4 | `media.pdf` with the video removed from page 2 (poster box only). Copy it over an opened `media.pdf` while the video plays to test a reload that removes a video: its sound and picture must stop. Copying `media.pdf` over itself instead must not restart the video | DOC-08, NAV-07 |
| `media-embedded.pdf` | 5 | A video stored inside the PDF: Movie annotations whose file specification embeds `media/test-pattern.mp4` (`/EF`), written with pdfTeX primitives because Beamer never embeds. Page 2 plays on Play; pages 3–4 are two overlay steps with the same embedded video (autostart, `/Mode /Repeat`) at the same place. Needs no other file and no folder access | NAV-07 |
| `video-options.pdf` | 11 | `\movie` playback options with `media/test-pattern.mp4`, one per slide: page 2 none, 3 `autostart`, 4 `autostart,loop`, 5 `repeat`, 6 `autostart,palindrome`, 7 `autostart,start=1s,duration=2s`; pages 8–10 are three overlay steps of one frame with the same `autostart,loop` video at the same place. Each poster says what to expect | NAV-07 |
| `overlays.pdf` | 16 | Build steps with navigation symbols and page labels. Page 1 title, 2–4 `<+->` items, 5 a `noframenumbering` frame (same label as 2–4), 6–7 `\only`, 8–9 `\pause`, 10 and 11 an `allowframebreaks` frame, 12 and 13 two frames with the same title, 14 the frame of page 12 again (`\againframe`), 15–16 appendix. Built from `common/overlays.tex` | NAV-10 |
| `overlays-notes-right.pdf` | 16 | The same deck with notes on the right, the keyword `SP-Right` and no navigation symbols. pgfpages shifts the page labels, so they are wrong | NAV-10, NOTES-14 |
| `outline.pdf` | 13 | Sections and subsections, which Beamer writes as the PDF outline. Pages: 1 title, 2 Motivation, 3 table of contents, 4–6 three build steps of Setup, 7 Measurement, 8 Calibration, 9–10 two build steps of Results, 11 Discussion, 12 Summary, 13 appendix. Outline (entry → page): Introduction → 2; Method → 4 with Setup → 4 and Measurement → 7; Results → 9 with Discussion → 11; Conclusion → 12; Appendix → 13 with Backup → 13. Slide numbers (page labels) 1, 2, 3, 4, 4, 4, 5, 6, 7, 7, 8, 9, 10 | LAY-12 |
| `rotated.pdf` | 6 | Pages with `/Rotate` 0, 90, 180, 270 (pages 2–5), no notes. The arrow points to the top edge of the unrotated page | – |
| `store-en.pdf`, `store-de.pdf`, `store-fr.pdf`, `store-es.pdf`, `store-pt-BR.pdf`, `store-ja.pdf`, `store-it.pdf` | 6 | The same short lecture (Kepler's laws) in English, German, French, Spanish, Portuguese (Brazil), Japanese and Italian for the App Store screenshots: 16:9 slides with figures, a formula and a table, Beamer notes on the right and the keyword `SP-Right`, so they open in Split mode with notes. Built from `common/store-deck.tex`, the Japanese one with XeLaTeX | NOTES-03 |
| `recompiled-plain-before.pdf`, `recompiled-right-before.pdf`, `recompiled-bottom-before.pdf` and the same with `-after` | 17–20 | Three decks before and after a recompile with a later month in the footline and one more slide (Madrid theme; no notes, notes on the right, notes at the bottom). PDFKit joins parts of their footline with slide text, so they test the deck fingerprint. Built from `common/recompiled.tex` | SYNC-01 |
| `large-deck.pdf` | 320 | Simple pages with a large page number, for render cache measurements | – |
| `media/test-pattern.mp4` | – | 4 s, 320×180, 15 fps, H.264 + quiet 440 Hz AAC tone. Generated with ffmpeg (`testsrc2`), so there are no licensing questions. Used by `media.pdf` and `video-options.pdf` | NAV-06, NAV-07 |

Paths in `media.pdf`, `media-without-video.pdf` and `video-options.pdf` are relative to the PDF, so keep the folder layout when copying the fixtures (for example to an iPad).

### What the PDFs contain

- `\movie` creates a `/Movie` annotation whose `/Movie` dictionary has `/F (media/test-pattern.mp4)`.
- `\movie` options go into the annotation's activation dictionary `/A` (`/Mode /Repeat` for `loop` and `repeat`, `/Mode /Palindrome`, `/Start [128 128]` and `/Duration [256 128]` in 1/128 s). `autostart` adds a hidden widget whose `/AA /PO` action plays the movie by its title `/T`.
- `media-embedded.pdf` writes its Movie annotations with `\pdfannot`: `/Movie << /F << /Type /Filespec /F (test-pattern.mp4) /UF (test-pattern.mp4) /EF << /F n 0 R >> >> >>`, where object `n` is the video as an `/EmbeddedFile` stream (`\pdfobj stream file{…}`). Autostart is a hidden widget with an `/AA /PO` movie action, like the multimedia package writes it.
- `\href{run:…}` creates link annotations with a `/Launch` action and a relative `/F` path.
- URL links are `/URI` actions, internal links are `/GoTo` actions.
- Split-notes decks: each PDF page holds the slide and its notes side by side (left/right: 725.7 × 272.1 pt) or stacked (top/bottom: 362.8 × 544.3 pt). The normal page size is 362.8 × 272.1 pt (4:3).

### Links in split-notes decks

pgfpages places the slide and the notes on one combined page, but pdfTeX does not move the link rectangles with them. Every link keeps the position it has on the plain slide, measured from the bottom-left corner of the combined page. This is how real Beamer output looks, so the fixtures keep it:

- Notes **right** or **top**: the slide is in the bottom-left half, so its links line up with the slide.
- Notes **left** or **bottom**: the links lie in the notes half, not on the slide.- In every split deck, the slide thumbnail in the notes template adds a second copy of the slide's links at the thumbnail's untransformed position.

Use `notes-right.pdf` or `notes-top.pdf` to test link clicks in Split mode (NAV-05).

### SlidePilot 1 notes files

`plain-slides-notes.rtf` uses the SlidePilot 1 notes format (NOTES-09): every page starts with a line `#SLIDEPILOT-NOTES-PAGE-SEPARATOR#-Page-N`, followed by the page's notes and a newline. Its name matches the auto-load rule `<pdf base name>-notes.rtf`. It covers multi-line notes with an empty line (page 2), bold and italic (page 3), non-ASCII characters (page 4) and an empty page (page 5). `links_Notizen.rtf` covers the other auto-load name variant (`_` and `Notizen`) and the loader's edge cases: text before the first separator (dropped), a wrong page number (`Page-7`, ignored), a separator without a number, and fewer notes pages (3) than PDF pages (5).

Both files are written by hand in the RTF dialect that macOS produces, so they can be edited with TextEdit.

## Rebuilding

Requirements: TeX Live with pdfLaTeX, Beamer, PGF/TikZ and `latexmk`; `ffmpeg` only for the video. On Debian/Ubuntu:

```sh
apt-get install texlive-latex-extra texlive-pictures texlive-fonts-recommended latexmk ffmpeg poppler-utils
```

On macOS, MacTeX (or BasicTeX plus the `beamer`, `pgf` and `latexmk` packages) and `brew install ffmpeg` work as well.

```sh
./Fixtures/build.sh           # rebuild all PDFs
./Fixtures/build.sh --video   # also regenerate media/test-pattern.mp4
```

The script builds every `.tex` file in this folder (files in `common/` are only included; `rotated-notes-right.tex` is built last because it embeds pages of `notes-right.pdf`) and removes the auxiliary files afterwards. Commit the `.tex` source and the PDF together.

### Reproducibility and metadata

- `build.sh` sets `SOURCE_DATE_EPOCH=1767225600` (2026-01-01 00:00 UTC) and `FORCE_SOURCE_DATE=1`, so the dates and the PDF `/ID` are fixed. With the same TeX Live version, a rebuild produces byte-identical PDFs, independent of the folder the repository is in.
- `common/preamble.tex` sets empty Author, Creator and Producer and suppresses the `PTEX.*` entries (they can contain local file paths).
- The video is encoded without metadata (`-map_metadata -1`, bit-exact flags).

Check the metadata after a rebuild:

```sh
pdfinfo Fixtures/<file>.pdf
```

Author, Creator and Producer must be empty and the dates must be 2026-01-01 00:00:00 UTC.

## Adding a fixture

1. Add `<name>.tex` here; load `common/preamble.tex` right after `\documentclass{beamer}`.
2. Keep it small: plain text, no images or fonts beyond the defaults.
3. Run `./Fixtures/build.sh`, check the metadata with `pdfinfo`, and list the file in the table above.
