# 0025 – iCloud sync of notes, drawings and deck settings

- Status: Accepted
- Date: 2026-12-20

## Context
Notes, drawings and per-document settings live in one companion entry per PDF in the app container, matched by bookmark and document identifier (ADR 0012). Both only work on the device that created them, so the data does not follow the user to another device; `.slidepilot` files (ADR 0019) move it by hand. Issue #93 evaluated iCloud sync. The evaluation happened in chat; the product owner approved the decisions below on 2026-12-20 and decided that this ADR replaces the findings document.

Facts checked during the evaluation:
- Apple's capability table lists iCloud (CloudKit) and push notifications as supported for Developer ID apps on macOS, so the free download (ADR 0011) can sync.
- pdfTeX writes a new trailer `/ID` on every compile, so the PDF's own ID cannot identify a deck. File content hashes change on every compile too.

## Decision

### Transport
- The user's **private CloudKit database** through **`CKSyncEngine`**, in one custom zone. **One record per companion entry**: the synced data as a JSON **asset** (drawings can exceed the 1 MB record limit) plus plain fields for the format version, file name, page count and change date.
- **One iCloud container** for the App Store app and the free download, so they can sync with each other although their bundle IDs differ.
- Conflicts reported by CloudKit (`serverRecordChanged`) are merged (see Merging) and sent again.

### What syncs
Field by field through `CompanionEntry`:

| Field | Syncs | Why |
|---|---|---|
| `id` | local | The record has its own name; the sync state maps it to the local entry, so two devices that each created an entry for the deck end up with one record |
| `pdf.bookmark`, `pdf.documentIdentifier` | local | Only valid on this device; the bookmark contains local paths |
| `pdf.fileName`, `pdf.pageCount` | yes, as part of the fingerprint | Needed to match the PDF (see Matching) |
| `lastOpened` | yes, the latest of all devices | The expiry (SET-03) must not remove an entry that another device opened recently. Sent at most once a day |
| `settings.notesMode`, `notesPosition`, `groupsBuildSteps` | yes | They describe the deck |
| `settings.layout`, `isNavigatorDisplayed` | local | They describe the device and its screen |
| `settings.isPointerDisplayed`, `pointerAppearance` | local | Pointer state of this device |
| `settings.declinedLegacyNotes` | local | About a SlidePilot 1 file next to the PDF on this device (as in ADR 0019) |
| `notes` (pages, `separatePages`) | yes, per page | `separatePages` belongs to the notes of its page |
| `drawings` (background, strokes, hidden strokes per page) | yes, per page, only while Save drawings is on | See below |
| `declinedOrphans` | local | Refers to local entry IDs |

- **Save drawings off** (DRAW-06) on a device: it neither sends nor applies drawings, and its writes keep the drawings of the record unchanged. Turning it off deletes the drawings on that device only.
- Everything not in `CompanionEntry` (global settings, presenter layout store, trusted remote devices) stays local.
- The `.slidepilot` format (ADR 0019) and the companion file format do not change, except the optional stroke ID below.

### Matching a PDF across devices
A **deck fingerprint**, never a path: file name, the last two folder names (where the system gives them), the PDF Info title, the page count and one **text hash per page**. Page text is normalized before hashing: lines that repeat on at least 80 % of the pages (footline, date, author) are removed, then digits, then whitespace is collapsed. Pages with no text left have no hash. A **generic name** (main, slides, presentation, talk, lecture, document, untitled, beamer, folien, vortrag, praesentation, and these with a version or copy suffix) never counts as a name match on its own.

Proposed rules, **to be confirmed by tests against `Fixtures/` in #398**, which records the final values here as an amendment. *Overlap* is the number of equal page hashes (as a multiset) divided by the larger number of hashed pages of the two decks.
- **Strong** (attach silently): at least 3 hashed pages on both sides and overlap ≥ 0.8; or overlap ≥ 0.5 and one of: same non-generic name, same non-empty title, same folder names.
- **Without text** (fewer than 3 hashed pages on a side): strong only with the same non-generic name, the same page count and the same title or folder names.
- **Weak** (ask once, like NOTES-12): overlap ≥ 0.3; or the same non-generic name with a page count within 20 %; or the same non-empty title; or a generic name with the same folder names and page count.
- Otherwise no match. Only one candidate is ever attached or offered. With several, a single **exact match** wins (the same page count and every page hash equal, with at least 3 hashed pages; decided 2026-12-21); otherwise the best one counts only if its overlap is at least 0.2 higher than the next, otherwise none: the PDF then opens without the synced data, and nothing is lost.
- A recompile keeps most page hashes, so it stays a strong match; a renamed or moved deck matches by its hashes.

**Order when a PDF opens.** The bookmark stays the first way, unchanged from ADR 0012: the device looks for its own companion entry through the bookmark and the document identifier. Both stay on the device; a record never holds a bookmark or a path, so one record can belong to entries on several devices, each with its own bookmark. Only a PDF for which this finds no entry is compared with the synced records by its fingerprint. When a record is attached, the device gets a companion entry of its own with its own bookmark, and every later open finds it through the bookmark again; the sync state remembers which record belongs to which local entry, so that PDF needs no fingerprint match on that device again. An entry that has no record yet (created before sync started or while it was paused) is linked to a matching record by its fingerprint once, in the same way; without a match it gets a new record.

**One entry per record on a device.** On a device a record belongs to at most one companion entry. The candidates for a PDF without an entry are the records that have no entry on this device and the records whose entry there has lost its PDF (next paragraph). A record whose entry still has its PDF is no candidate: two PDFs that are both on a device keep their own data and their own records, however similar they are, as before sync. So a copy that is opened next to its original starts without data, as today.

**Lost bookmark** (decided 2026-12-21). When the bookmark of an entry no longer resolves (the PDF was copied, moved to another volume or downloaded again) and a PDF without an entry matches the record of that entry strongly, the entry is attached to that PDF silently: it takes the new bookmark and keeps its data and its record. Without a strong match NOTES-12 applies as before (the same file name and page count, or a weak match: ask once), and an accepted offer keeps the record with the data, so the deck never gets a second record. Without sync NOTES-12 is unchanged.

A record whose PDF this device has not opened lives **in the sync state only**: it is no companion entry and is not listed in Stored Document Data (SET-07). When a PDF matches it, the companion entry is created from the record.

Fingerprints are computed when a PDF opens or reloads (in the background, only while sync is on) and kept in the sync state. When sync starts the first time, entries whose bookmark resolves get a fingerprint in the background; entries whose PDF is not found sync with file name and page count only and can only match weakly.

### Merging
Three-way **per page** against the last synced state (the base):
- A page, the canvas background or a setting changed on one side only: that side wins.
- Changed on both sides: **drawings** are merged stroke by stroke (strokes added on either side are kept, strokes removed on either side stay removed); the **notes of that page**, the **background** and **each setting** take the later change.
- A deletion of the entry wins over edits on another device (SET-07 promises removal everywhere).
- **First merge without a base** (two devices already had data for the deck before they synced; no base, no change dates): nothing is dropped. Strokes of both sides are united per canvas (equal derived IDs collapse). A page with notes on one side only keeps them. Where both sides have different non-empty notes for a page, the page keeps both texts: the text of the entry opened last first, a blank line, then the other. A page is in `separatePages` if it is on either side, so the joined note is not copied onto the other steps of its frame. Settings and the canvas background take the entry opened last.
- **Asking before joining** (decided 2026-12-21). Joined notes are hard to take apart again, so the first merge happens silently only when the two PDFs are exactly equal (as in the candidate rule) or when only one side has notes or drawings. When both sides have notes or drawings and the match is strong but not exact, the app asks once when the PDF opens, like NOTES-12: use the data together, or keep them apart. Until the answer, and after a no, each keeps its own data and its own record; a no is remembered for that pair on this device. Settings alone never ask.

What the model needs, from the code as it is:
- **Strokes have no identity** today (`DrawingStroke` is color and points). Each stroke gets an optional stable ID, in the model and in `CompanionDrawings` (an optional field, so the format version stays 1 and older versions just drop it). Strokes without an ID (files from 2.0 to 2.2) get one derived from their stored, rounded values at the first sync.
- **No change dates exist** (`lastOpened` is the only date). Change dates per page (notes, background, strokes) and per synced setting live in the **sync state and the record**, not in the companion file. The engine sets them by comparing each save with the last known local state. Clocks of different devices may differ slightly; for "later change wins" that is accepted.
- The **base** per record is kept in the sync state, a store of its own next to the companion files, per iCloud account.
- A record from a later format version is kept and never overwritten (as in ADR 0012).

### Switch, states and cost
- **On by default**, one switch and a status line in Settings: up to date, syncing, or paused with the reason. Sync follows the system's iCloud state: signed out, iCloud off for SlidePilot, no network or iCloud storage full **pause** it; local data keeps working, nothing is lost, and sync resumes on its own.
- **No Pro gate** (ADR 0020 unchanged).
- **Free download: decided later** (product owner, 2026-12-21). Whether the free download syncs is decided in #405, once sync works in the App Store app. Until then `SLIDEPILOT_ICLOUD_SYNC` is off in its build configuration, so it is built and signed as before: no iCloud or push entitlement, no registered App ID, no provisioning profile. Turning it on later is that one setting plus the maintainer steps 2 and 4; the container, the records and the code are the same. With sync on, a build whose profile is missing or does not match does not launch, and the free download has no update mechanism (ADR 0011), so #405 makes the release steps check the signed app before notarization.

### Deleting and accounts
- Deleting an entry in Settings ▸ Stored Document Data (SET-07) deletes the record, so the entry is removed on every device; the confirmation says so while sync is on. An incoming deletion clears an open document's data as SET-07 does.
- The expiry of settings-only entries (SET-03) counts from the latest open on any device and deletes the record too.
- Turning sync **off** keeps the data on the device and in iCloud. The user can remove it from iCloud in the system's iCloud storage settings.
- **Sign-out:** sync stops, the local data stays and keeps working. Signing in to the same account again merges as usual.
- **Switch to another account** (decided by the product owner on 2026-12-21): the local data stays on the device and keeps working. Entries that were synced with the old account are not uploaded to the new one, also when they are edited later. Entries that were never synced with any account, and entries created after the switch, sync with the new account. The sync state of the old account is set aside and used again when the user signs back in to it, which merges as usual. The Settings status says that some documents belong to another iCloud account and are not synced.

### Architecture
- **Packages:** the fingerprint type and matching rules, the sync record model, the merge and the **engine** that decides what to send and what to apply live in `SlidePilotCore`, behind a small **transport protocol** with an in-memory fake, tested with Swift Testing. Computing the fingerprint reads the PDF and lives in `SlidePilotRendering`.
- **App target:** only the CloudKit transport (`CKSyncEngine`) and the settings UI.
- **Entitlements per build:** today the app has no `.entitlements` file; its sandbox entitlements come from build settings. Sync adds an entitlements file with iCloud (CloudKit, the container) and push notifications, and an Info.plist key with the container ID. **One build setting of its own, `SLIDEPILOT_ICLOUD_SYNC`, sets both together.** It is on in the Release configuration (App Store, TestFlight), off in Debug and, until the decision in #405, off in the `FreeDownload` configuration; the git-ignored `Config/Local.xcconfig` can turn it on for Debug, for the maintainer's own device runs. A switch on `SLIDEPILOT_BUNDLE_ID_SUFFIX` alone is not enough: an ad-hoc signed Mac build with these entitlements does not launch, and a team-signed one needs a provisioning profile with iCloud, which `xcodebuild` creates only with `-allowProvisioningUpdates`. So the Mac test build, the Mac snapshots (also their ad-hoc fallback), CI (`CODE_SIGNING_ALLOWED=NO`) and the build and test commands of local sessions never carry the entitlement and need no profile. Without the Info.plist key the app uses a transport that reports "unavailable" and **never creates a `CKContainer`**; the Settings row then explains that this build does not sync. App-hosted tests never start the CloudKit transport. #402 verifies that Xcode merges the build-setting entitlements into the file.
- The container ID is derived from `BUNDLE_ID_PREFIX` in `Config/Shared.xcconfig`; no code hard-codes it.

### Privacy
The data stays in the user's own iCloud; the developer cannot read the private database. SlidePilot still collects no data in the App Store's sense. To update in #402: the user docs (`site/`: Your Data and Settings), `docs/privacy-policy.md` (iCloud section instead of "stays on your device"), the App Store privacy answers in `docs/app-store-metadata.md` (still Data Not Collected, with the reason) and the privacy manifest if a required-reason API is added.

### Later steps (own issues, not designed here)
- Handoff of the open deck between the user's devices (#407).
- Selected global settings through the iCloud key-value store (#408). Candidates: appearance, crossfade slides, layout padding, time display size, the individual pointer, timer warnings. Device settings stay local (keep display awake, allow remote control, remote layout and last device, presentation display).
- Trusting the user's own devices for the remote without pairing (REM-02): needs a security design of its own and the product owner's decision (#409).

### Rejected alternatives
- **Hidden documents in the iCloud Drive container:** whole-file conflicts (`NSFileVersion`) instead of per-page merges, download and eviction states to handle, no change feed of its own.
- **SwiftData with CloudKit:** last writer wins per field without a custom merge, no unique constraints, the model must fit its CloudKit rules, and it replaces the JSON companion files of ADR 0012 and their tests with a store that is hard to fake.
- **Key-value store for document data:** 1 MB and 1024 keys in total; fits a few global settings, not notes and drawings.
- **A sidecar file next to the PDF as the default:** the sandbox needs a folder grant to write there (ADR 0012), it puts files into the user's LaTeX folders and repositories, and it only syncs when the PDF is in iCloud Drive. The `.slidepilot` export stays the explicit way.
- **On an account switch, uploading the old account's entries to the new one** would copy one person's notes into another account; **removing them from the device** would delete data in a local-first app.

## Setup by the maintainer
Only the account holder can do these, in this order:
1. In the developer account, create the **iCloud container** for SlidePilot (identifier derived from `BUNDLE_ID_PREFIX`, as `Config/Shared.xcconfig` will define it in #402).
2. Enable **iCloud (CloudKit)** with that container and **Push Notifications** for the App ID of the App Store app (`$(BUNDLE_ID_PREFIX).SlidePilot`). The same for the free download (`$(BUNDLE_ID_PREFIX).SlidePilot.FreeDownload`) only if #405 decides that it syncs.
3. Before the first TestFlight build or release with sync, **deploy the CloudKit schema to production** in the CloudKit Console (TestFlight and App Store builds use production); again whenever a release adds record fields.
4. Only if the free download syncs: create the **Developer ID provisioning profile** with the iCloud entitlement for it, and use it in its release steps (#405).

## Consequences
- Notes, drawings and deck settings follow the user to every device with the same Apple Account, with no action needed. `.slidepilot` files stay for sharing with others and for copies.
- Two devices may briefly show different notes until sync completes; edits made offline merge later.
- Strokes get an optional ID in the drawing model and the companion file.
- Releases need a schema deployment. If the free download syncs, it needs a Developer ID provisioning profile.
- New feature rows SYNC-01 to SYNC-07. Implementation: #398, #400, #402, #404, #405.

## Amendment (2026-12-21, #398): matching confirmed by tests
The numbers above are final as proposed: an overlap of 0.8, or 0.5 with the same non-generic name, title or folder names, for a strong match; 0.3 for a weak one; at least 3 hashed pages for a match by text; page counts within 20 %; a lead of 0.2 among several candidates. They are named constants in `DeckMatchRules`. The page hash is the first 8 bytes of SHA-256 over the normalized text, stored as hex, with an `algorithm` number (1). Fingerprints with different numbers are compared like PDFs without text.

**Exact match.** The fingerprint has one more, optional field: a strict hash over the text of all pages that keeps digits and repeated lines (only Unicode form, case and whitespace are normalized). Exact now means the same page count, every page hash equal with at least 3 hashed pages, **and equal strict hashes**. Without a strict hash no match is exact. Two reports from one template that differ only in numbers are therefore not "exactly equal", neither among several candidates nor for the silent first merge. A recompile with a new date is not exact either.

**File name** (decided by the product owner on 2026-12-21). A nearly equal PDF with another name can be another version of the deck, so the app asks:
- An exact match is strong whatever the file name: a copied, renamed or moved file.
- A match that is not exact is strong only if it meets the strong conditions above **and the file names are equal** (without extension, case and Unicode form; digits count). A generic name counts as equal here, because the evidence is the overlap. With another file name it is weak.
- The rules for PDFs without text and the other weak conditions do not change.

**Several candidates** (decided by the product owner on 2026-12-21: the file name decides). In this order:
1. **Exact matches:** a single one wins. With several, the only one with the PDF's file name wins (compared as above), so a PDF gets its own record and not that of an identical backup copy. If none or more than one has that name, there is no match.
2. **One strong match** wins if no other candidate has a higher overlap. Without an exact match a strong one always has the PDF's file name.
3. Otherwise the best one needs the lead of 0.2, and without it there is no match.

**The rule for repeated lines changed.** PDFKit joins parts of a footline with slide text and orders the lines of similar pages differently. With the Madrid theme no whole footline line was on 80 % of the pages, so a new month in the date changed every page hash. The rule is now:
- Digits are removed and Unicode compatibility forms (ligatures, composed characters) are made equal.
- A line is removed if **every word in it** is on at least 80 % of the pages. In decks with fewer than **5 pages** no line is removed: there, content repeats as often as a footline.
- The page's remaining words are **sorted** before hashing, so line order and line breaks do not matter.

Measured with 23 decks compiled with pdfTeX (7 themes, some with notes on the right or at the bottom), each compiled again with a later month and one slide inserted or removed:

| | Whole lines (before) | Lines of common words (now) |
|---|---|---|
| 3 decks with a split footline (Madrid with umlauts, the same with notes on the right, Madrid with notes at the bottom) | overlap 0.00 | 0.90 to 0.97 |
| 20 other decks | 0.86 or more | 0.86 or more |
| One random page removed from a deck cut to 8 to 30 pages: overlap below 0.8 | 7 of 1044 | 0 of 1044 |

Different decks with the same theme, title and vocabulary overlapped by at most 0.03. Removing common words from every line was rejected: 221 of the 1044 cases fell below 0.8, because one word like "the" that crosses the 80 % limit changes most pages. Small versions of the three failing decks are in `Fixtures/` (`recompiled-*`). The hashes of all fixtures are the same on macOS and in the iPad simulator.

**Generic names** also cover names made only of these words, version and copy words, numbers and punctuation ("Copy of slides (2)", "2026-12-21"), and spellings with accents ("Présentation"). The list also has powerpoint, microsoft and keynote. The same check applies to the **title**: a generic one like "PowerPoint Presentation", which apps write into exported PDFs, counts as a missing title.

**Limits that remain**
- A footline on fewer than 80 % of the pages, or in a deck with fewer than 5 pages, stays in the text. If its month changes, the deck falls back to the weak rules.
- A line that is as a whole on about 80 % of the pages, such as a title that most slides share, changes those pages when an inserted or removed slide moves it across the limit. Such a deck falls back to the weak rules too.
- A deck whose pages differ only in digits has no page hashes and matches like a PDF without text.
- A similar PDF with the **same file name** as the only candidate counts as the same deck that changed, also in another folder: two versions that are about 90 % equal, or two reports that differ only in numbers. The question before joining protects the case where both sides have notes or drawings. With both versions as candidates, an unchanged PDF gets its own version. One that was edited and compiled again gets the version with its file name; if both have that name, it gets none, because the lead is below 0.2.
