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
- The user's **private CloudKit database** through **`CKSyncEngine`**, in one custom zone. **One record per companion entry** (record type `Deck` in the zone `Decks`) with one field, the **asset** `payload`: the synced data as JSON with its own format version (drawings can exceed the 1 MB record limit). Nothing else is stored in plain fields.
- After a removal of the app's data from iCloud (zone purged), the device keeps its data and sync waits (Deleting and accounts, rule 8). After a reset of encrypted data, and after any other loss of the zone, the device keeps its data and the entries go up again under their record names (rule 2); sync does not wait. Apple's guidance for a purge and a reset is to delete the local copy; not doing so is intended, because data is never deleted automatically.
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
| `settings` | per setting, as the table below says | Each setting is one unit |
| `notes` (pages, `separatePages`) | yes, per page | `separatePages` belongs to the notes of its page |
| `drawings` (background, strokes, hidden strokes per page) | yes, per page, only while Save drawings is on | See below |
| `declinedOrphans` | local | Refers to local entry IDs |

- **Save drawings off** (DRAW-06) on a device: it neither sends nor applies drawings, and its writes keep the drawings of the record unchanged. Turning it off deletes the drawings on that device only.
- Every payload of a record also carries its **lineage**, which is not content: `revision`, a random ID made when the payload is built, and `ancestors`, the revisions of the versions it replaced on the server, newest first (at most 64). A new record has no ancestors. Deletion marks carry a lineage too, built the same way, so a device can tell that a mark replaced one of its own sends. The merge, a record's equality and the decision to send never see it. Random IDs, not a counter per device: a sync state copied to a second Mac would repeat a device's IDs, and a wrong "descends from my send" would replace unsent text, while a missed one only falls back to the stored base.
- **Settings are decided in one place** (decisions of the product owner, 2026-12-23): one row per setting in `DocumentSettings.CodingKeys.reach`, an exhaustive `switch` without a `default:` case, says whether the setting syncs and whether `.slidepilot` files (ADR 0019) hold it, like a flag. A new setting does not compile until its row is decided, and nothing else names a setting. That code table is the source; this one mirrors it:

  | Setting | Syncs | In `.slidepilot` files | Why |
  |---|---|---|---|
  | `layout` | no | yes | This device's screen (LAY-05). Before it could sync, `PresenterLayout` needs an encoding with a fixed order: it encodes dictionaries keyed by an enum as arrays in no fixed order, and equal layouts would read as different |
  | `isNavigatorDisplayed` | no | yes | This device's screen (LAY-06) |
  | `declinedLegacyNotes` | yes | no | About the legacy notes file next to this PDF (NOTES-08) |
  | `isPointerDisplayed`, `pointerAppearance` | yes | yes | PTR-07 |
  | `notesMode`, `notesPosition` | yes | yes | NOTES-01, NOTES-02 |
  | `groupsBuildSteps` | yes | yes | NAV-10 |
  | `timerMode`, `timerDuration` | yes | yes | TIME-04, TIME-03 |
  | `timerEndTime` | no | no | The moment of one talk on this device (TIME-10); decided by the product owner on 2026-12-23 |

  Timer mode and set time are two units, not one group, and the end time stays on the device: `PresentationTimer.applyStoredTimer` reads every combination as a valid timer (an end time in the future wins, otherwise mode and set time). A setting whose row later stops syncing keeps the values already in iCloud there.
- In the record, `settings` is an object keyed by setting name, each value in its canonical form (the setting's own encoding, dates as whole seconds since 1970, rounded down as the companion file stores them), and `changeDates.settings` an object from setting name to milliseconds.
- Everything not in `CompanionEntry` (global settings, presenter layout store, trusted remote devices) stays local.
- The `.slidepilot` format (ADR 0019) and the companion file format do not change.

### Matching a PDF across devices
A **deck fingerprint** is compared with the decision matrix below. The matrix was decided by the product owner on 2026-12-21, after a review of the first rules (#398) found silent matches between different versions of a deck. Its principle: **a match is silent only if the content is identical, or if it is the same place in iCloud Drive and the content does not contradict. Everything else that could fit asks once.**

**The fingerprint** holds the file name, the place, the PDF Info title, the page count and hashes of the content, with an `algorithm` number (1):
- **File hash:** SHA-256 of the file's bytes.
- **Text hash:** one hash over the text of all pages, digits included. Only Unicode form, case and whitespace do not count.
- **Page hashes:** one per page over its sorted words, without digits and case, in three variants: with every line, and without the lines whose words are all on at least 90 % or 70 % of the pages (footline, date, author). In decks with fewer than 5 pages no line is removed, because there content repeats as often as a footline. Text and page hashes are the first 8 bytes of SHA-256.
- **Place:** the iCloud container (the folder right below "Library/Mobile Documents", such as iCloud Drive or the container of another app) and the folder path inside it, which are the same on every device. A local file has no place, and its folder names are not stored: they are no safe sign and can hold the user's name. The Mac's Desktop and Documents folders in iCloud have local paths; #400 maps them.
- A PDF that could not be read (not downloaded, not found) has names only, and the page count if it is known from elsewhere.

**Overlap** is the number of equal page hashes (as a multiset) divided by the larger number of hashed pages, in the variant where it is highest. Two PDFs are **comparable** if both have at least 3 pages with text and the same `algorithm`.

| Content | Meaning |
|---|---|
| identical | the same file hash; or the same page count and text hash, if comparable |
| similar | comparable, overlap of at least 0.5 and at least 3 equal pages; or fewer than 3 pages with text and the same page count and text hash |
| loose | comparable, overlap of at least 0.3 |
| different | everything else where both were read and at least one has text |
| unknown | neither has text, another `algorithm`, or one was not read |

| Content | Same place | Same file name | Other name |
|---|---|---|---|
| identical | strong | strong | strong |
| similar | strong | weak | weak |
| loose | weak | weak | weak |
| different | weak | weak with an own name and similar page counts, else none | none |
| unknown | strong if both were read and have the same page count, else weak | weak with an own name and similar page counts, or the same title, else none | weak with the same title, else none |

- **Strong** attaches the data silently, **weak** asks once, like NOTES-12.
- **Same place** means the same container, folder path and file name. Names compare without extension, case and Unicode form.
- **Similar page counts** differ by at most 20 % of the larger one.
- An **own name** is not generic. Generic are names made only of these words, version and copy words, numbers and punctuation: main, slides, presentation, talk, lecture, document, untitled, beamer, folien, vortrag, praesentation, powerpoint, microsoft, keynote. A generic title, like "PowerPoint Presentation", counts as missing.

**Several candidates.** Only one is ever attached or offered: of those with the best result (strong before weak) the ones at the best place (same place, then same name, then other), of these the identical ones if there are any. The place comes before identical content, because the same path is the same file on every device, while an identical file elsewhere is another one: a recompiled PDF gets its own record and not that of a copy. If several are left, the one with the highest overlap wins if all of them are comparable with the PDF and it leads the next by at least 0.2. Otherwise there is no match, the PDF opens without the synced data, and nothing is lost.

**Measured** in #398 with 23 decks compiled with pdfTeX (7 themes, some with notes on the right or at the bottom), each compiled again with a later month and one slide inserted or removed, and with constructed cases. The last column is the first rule, one limit of 80 %:

| Overlap | Every line | 90 % | 70 % | Highest | One limit of 80 % |
|---|---|---|---|---|---|
| 23 decks, lowest of all recompiles | 0.00 | 0.86 | 0.86 | 0.86 | 0.86 |
| Different decks with the same theme, highest | 0.03 | 0.03 | 0.03 | 0.03 | 0.03 |
| A section line on 16 of 20 pages, one slide inserted | 0.95 | 0.95 | 0.95 | 0.95 | 0.19 |
| The same with a new month | 0.00 | 0.95 | 0.95 | 0.95 | 0.19 |
| A footline on 15 of 20 pages, new month | 0.25 | 0.25 | 1.00 | 1.00 | 0.25 |
| From 4 to 5 pages | 0.80 | 0.00 | 0.00 | 0.80 | 0.00 |
| The same with a new month | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 |

Whole lines are not compared, because PDFKit joins parts of a footline with slide text: with the Madrid theme no line was on most pages, and a new month changed every page. Removing common words from every line was rejected: one word like "the" that crosses the limit changes most pages. Small versions of three such decks are in `Fixtures/` (`recompiled-*`).

**Limits that remain**
- Decks that differ only in their images are identical by their text.
- An identical copy that is opened first on a device takes the record; the original then starts without data.
- A similar deck saved at the exact iCloud path that the record of another deck still names counts as that deck: the path was reused before the record learned that the old file moved.
- A recompiled local file asks once on another device, also with the same name.
- A deck that grows from 4 to 5 pages and has a new month looks different.
- The iCloud paths on iPad and iPhone are not verified. #400 checks them on devices; a place that is not recognized counts as local, so the app asks.

**Order when a PDF opens.** The bookmark stays the first way, unchanged from ADR 0012: the device looks for its own companion entry through the bookmark and the document identifier. Both stay on the device; a record never holds a bookmark or a path, so one record can belong to entries on several devices, each with its own bookmark. Only a PDF for which this finds no entry is compared with the synced records by its fingerprint. When a record is attached, the device gets a companion entry of its own with its own bookmark, and every later open finds it through the bookmark again; the sync state remembers which record belongs to which local entry, so that PDF needs no fingerprint match on that device again. An entry that has no record yet (created before sync started or while it was paused) is linked to a matching record by its fingerprint once, in the same way; without a match it gets a new record.

**One entry per record on a device.** On a device a record belongs to at most one companion entry. The candidates for a PDF without an entry are the records that have no entry on this device and the records whose entry there has lost its PDF (next paragraph). A record whose entry still has its PDF is no candidate: two PDFs that are both on a device keep their own data and their own records, however similar they are, as before sync. So a copy that is opened next to its original starts without data, as today.

**Lost bookmark** (decided 2026-12-21). When the bookmark of an entry no longer resolves (the PDF was copied, moved to another volume or downloaded again) and a PDF without an entry matches the record of that entry strongly, the entry is attached to that PDF silently: it takes the new bookmark and keeps its data and its record. Without a strong match NOTES-12 applies as before (the same file name and page count, or a weak match: ask once), and an accepted offer keeps the record with the data, so the deck never gets a second record. Without sync NOTES-12 is unchanged.

A record whose PDF this device has not opened lives **in the sync state only**: it is no companion entry and is not listed in Stored Document Data (SET-07). When a PDF matches it, the companion entry is created from the record.

Fingerprints are computed when a PDF opens or reloads (in the background, only while sync is on) and kept in the sync state. When sync starts the first time, entries whose bookmark resolves get a fingerprint in the background; entries whose PDF is not found sync with file name and page count only and can only match weakly.

#### How a match is carried out
Decided by the lead developer on 2026-12-22 for part 2c of #400; the product owner confirms it with the merge of that PR. One decision function (`SyncMatching`) picks at most one candidate with the rules of "Several candidates" (ambiguous means none) and decides; "notes or drawings" means a page with note text, or a canvas with a stroke or a background, never settings or `lastOpened`:

| Best match | Content identical | Notes or drawings | Decision |
|---|---|---|---|
| none, or ambiguous | | | no match |
| strong | yes | any | attach |
| strong | no | on at most one side | attach |
| strong | no | on both sides | ask (joining) |
| weak | | not on the candidate | no match |
| weak | | only on the candidate | ask |
| weak | | on both sides | ask (joining) |

- **Two kinds of candidates, one decision.** (a) Records in the sync state without an entry on this device that are readable, not waiting for a deletion, an expiry check or a deletion mark, and not declined for this entry: attach links the entry and the record (the first merge follows), ask is a question, no match gives the entry a new record once it has synced content. (b) Only when a PDF without stored data opens: the entries of this device whose PDF is not found and that have a fingerprint (their link's own PDF, their record's, or a kept one): attach takes the lost entry over without a question (it keeps its ID, data and record), ask is the NOTES-12 offer for that entry, no match leaves NOTES-12 as before. The kind of the winner tells how the decision is carried out. **Order:** (1) first among the lost entries alone, whether or not records may be decided (offline, before the account is known, during a fetch): a single strong match is this device's own entry of the PDF and is taken over at once, from fingerprints the device holds; two strong ones are ambiguous and nothing is taken over. The entry taken over is then decided against the records like any other. (2) Otherwise, when records may be decided, the one decision of lost entries and records above. (3) Otherwise NOTES-12 by name, as without sync. A record whose entry still has its PDF is never a candidate. While the open document still has a NOTES-12 decision to make (an offer is shown, or sync could not decide yet and an entry's PDF is lost), its empty entry takes no record, so a takeover never replaces synced data; once nothing was offered, the offer was declined or no takeover happened, it is decided as any other entry.
- **A waiting entry.** An entry whose decision is ask gets no link and no record until the answer, and it is asked only while its PDF is open; a closed one waits and counts in the status. A weak match with a candidate that holds no notes or drawings is not worth a question: the entry gets its own record. A no stores the entry, as declining a NOTES-12 offer does, so the PDF keeps it and is not asked again; the no passes to the entry that takes the PDF over (NOTES-12) and goes with the entry when the user deletes it.
- **When entries are decided.** Only while sync is on, after the account's first full fetch, and never while a fetch is under way (from its first fetched change until it finished): a partial set of records could turn an ambiguous case into a wrong single match. That first fetch counts per run of the app: after a launch, after sync is turned on, and after a pause or an account change, an entry waits until a fetch has finished since then, because the record list of an earlier run lacks what other devices uploaded meanwhile and would give a recompiled deck a second record instead of a question. Every entry without a link is decided again when a record without an entry arrives, changes or goes away, a fetch finishes, its PDF opens, it is written or released, or a question is answered. Full fingerprints of entries without a link are kept in the sync state for this, never names-only ones.
- **A PDF without an entry** gets an entry only through its open document: the store keeps the entry that the open created while the document holds it, and the first merge, applied through the document, stores it.
- **Names of new records.** A new record of a PDF whose content was read is named from the SHA-256 of a fixed prefix and its file hash, the same on every device, so two devices that each create a record for the same file meet in one record: the second save is refused and merged. A random name is used for names only, or when this device already has a record of that name or knows it to hold a deletion mark. **A refused first save** (a version under the name of a new record that this device never sent) is decided with the table as if that record had just arrived: attach merges as usual; ask or no match gives the name up, the record stays without an entry here, and the entry is decided again; a deletion mark there removes nothing and the entry takes a random name; a version this app cannot read keeps the name and the link (the same name is the same file): the entry is held as with any unreadable record and merges once a readable version arrives. The name is taken then, so this cannot repeat.

### Merging
Three-way **per page** against the last synced state (the base). The principle: per unit, a side that did not change never overrides a side that did; when both changed, strokes are combined, both texts of a page's notes are kept, and settings and backgrounds take the later change; without a base nothing is dropped.

| Unit | One side changed | Both changed, with a base | Without a base |
|---|---|---|---|
| Each setting | that side | the later change date; equal dates: the record | the value of the side opened last if it has one, else the other |
| Notes of a page (text and separate flag) | that side | text and flag merge on their own, three-way. Text: equal or changed on one side only: that text; both changed and one is empty: the other text, whatever the dates; both have text: joined, the text with the later change date first (equal dates: the record's). Flag: the side that changed it. Date: that of the side whose value it is, else the later one | equal: that; text on one side: that text; different texts: joined, the text of the side opened last first. Separate if separate on either side |
| Background of a page | that side | the later change date; equal dates: the record | only one side has a drawing on the page: that side; else the side opened last |
| Strokes of a canvas of a page | that side | the strokes of the base that neither side removed, and those added on either side | all strokes of both sides, each once |
| `lastOpened` | the later one, always | | |
| Fingerprint | that side | the one with the later modification date of the PDF; unknown or equal: the record | the same |

- **Changed** means that the value differs from the base. The same change on both sides is no conflict, and the later date counts. A missing date is older than every date.
- **Opened last** compares the two `lastOpened` dates in whole seconds, as the companion file stores them; equal: the record.
- **Order of strokes** in a merged canvas: those of the record that stay, then those only this device has.
- **Both texts of a page are kept** (decision of the product owner, 2026-12-22): when two devices change the notes of the same page before they sync, neither text is lost, and emptying a page never wins over a change of the other device. This replaces "the later change" for notes; settings and backgrounds keep it. "Changed" stays a comparison of values with the base: when each side removed another paragraph and the join gives back the text of the base, the next device sees the record unchanged and keeps its own text, and the devices agree one round later. A paragraph is then gone only because a device that had it removed it.
- **Notes that cannot be joined** (one of the texts cannot be read) fail the merge, with or without a base, and the two decks stay apart. No text is dropped.
- **Drawings that a side does not carry** (Save drawings off) say nothing about the drawings of the other side: the record keeps its drawings, and the device gets none. The base of that device then holds no drawings either, from the moment Save drawings is turned off. When it is turned on again, its drawings merge without a base, so the empty side never deletes the strokes in the record.
- **The fingerprint of the local side** is that of the base unless this device's own PDF changed since its last sync, in its content or its place in iCloud; a name or place that only differs from the record's is no change, or two devices would rewrite the record in turns.
- An entry with data that the record cannot hold (another notes format, impossible values) does not sync.
- A deletion removes what was synced and never a change the deleting device did not know or the receiving device had not synced yet (see Deleting and accounts).
- **First merge without a base** (two devices already had data for the deck before they synced; no base, no change dates): the last column of the table. Joined texts have a blank line between them; texts that differ only in formatting are taken once. Notes join **by paragraph** (runs of lines between empty lines), because joined notes meet each other again (three devices, a refused save): if one note holds every paragraph of the other as a run of whole lines, it stays as it is, the same bytes; otherwise the second note adds only the paragraphs the first does not hold, in their order. So repeating a merge changes nothing and no text stands twice. The separate flag keeps the joined note from being copied onto the other steps of its frame.
- **Asking before joining** (decided 2026-12-21). Joined notes are hard to take apart again, so the first merge happens silently only when the content of the two PDFs is identical (see Matching) or when only one side has notes or drawings. When both sides have notes or drawings and the match is strong but the content is not identical, the app asks once when the PDF opens, like NOTES-12: use the data together, or keep them apart. Until the answer the entry is not uploaded and keeps its data on the device; after a no it gets its own record, and the no is remembered for that pair on this device. Settings alone never ask.

What the model needs, from the code as it is:
- **The identity of a stroke is derived**, not stored: the SHA-256 of its color and points, rounded as the companion file stores them. A stroke never changes after it was drawn, it is only added or removed, so its values identify it on every device. Within a canvas, strokes with the same values are one stroke. This replaces the optional stored ID of the first version of this ADR: the drawing model, the companion file and the `.slidepilot` format stay as they are, and the drawing code of the remote (ADR 0024) is not touched. Decided by the lead developer on 2026-12-21, together with the table above; the product owner confirms it with the merge of the PR for part 1 of #400.
- **No change dates exist** (`lastOpened` is the only date). Change dates per page (notes, background) and per synced setting, in whole milliseconds, live in the **sync state and the record**, not in the companion file. The engine sets them by comparing each save with the last known local state. Clocks of different devices may differ slightly; for "later change wins" that is accepted.
- The **base** per record is kept in the sync state, a store of its own next to the companion files, per iCloud account.
- A record from a later format version is kept and never overwritten (as in ADR 0012). Every new field needs a new format version, because an older app would drop it when it writes the record. Settings are the exception, so that a new setting needs no new version:
- **Settings this version cannot hold pass through.** When a record is decoded, each setting is held if this version syncs it and its value decodes and encodes again to itself; otherwise (a setting of a later version, or a new value such as a new case) it passes through with its change date, in a part of the record that no comparison of decks sees. In the merge (decided by the product owner on 2026-12-23), a value that this version cannot read, of a setting it syncs, takes part like any other value, with its own date and the rules of the table above; only where the winner goes differs: a value this version holds goes to the deck, an unreadable one back to the pass-through part. So with a base, an unchanged local value gives way to it (it is removed on this device and nothing is sent), a local change later than its date replaces it and an earlier one does not; without a base, the side opened last decides, as for two readable values. Settings this version does not sync (unknown, or a row that says no) are carried from the remote untouched. The payload for the server writes both together. The copies on the device (the base, the local side, sent records that may become the base) never hold pass-through settings, so after an app update that learns a setting the base does not claim the device held it, and the remote value is applied instead of removed. Until then a value this version cannot read counts as not saved on this device.

### The engine
Decided by the lead developer on 2026-12-22 for #400; the product owner confirms it with the merge of the PR for part 2b.

- **A reconciler.** Every trigger (a write or deletion in the companion store, a fetched change, a send result, an account or setting change, the launch) only marks links and runs the same reconcile step for them, strictly one after another. A link is one companion entry with one record. An entry is linked to at most one record, in at most one iCloud account; a record to at most one entry on a device.
- **The step:** a record this version cannot read is held; otherwise the entry's content is read from its owner, its changes are dated (in every paused state and with the switch off too; only talking to iCloud stops), the local side gets the fingerprint of the base unless this device's own PDF changed since its last sync, and it is merged with the fetched record. A change of `lastOpened` alone of less than a day and a changed fingerprint alone are not sent at once; they go along with the next real send, and the fingerprint also when the document closes or the app leaves the foreground.
- **Apply and commit, in this order:** (a) the sync state notes the new base, the new local content and that an apply is in progress, keeping the old values; (b) the merged content is written to the entry by compare-and-swap against the content that was merged, and if it changed meanwhile, (a) is undone and the link waits for that change; (c) the state is committed. After a crash in between, a unit that the apply changes tells which side is current: the new value commits, the old one rolls back, neither forgets the base (a merge without a base drops nothing). The other orders were simulated with the real merge: they bring removed strokes back, double joined notes, let an older value win or revert the edits of another device.
- **The base** after a merge is the fetched record that was merged (without drawings if the device does not carry them), not the result; the result becomes the base when the server confirms it. A payload is built at the moment it is sent, by the same step, and only after its content was applied to the entry. **Unconfirmed sends** (the app quit right after a send): when a fetched, conflicting or confirmed version's revision or ancestors hold the revision of an unconfirmed send, the newest such send is a common ancestor: it becomes the base (without drawings if the device does not carry them), and it and all older unconfirmed sends are forgotten. So a send whose confirmation was lost ends exactly as a confirmed one: a text, paragraph or stroke of it that another device replaced or removed stays so. A send that no fetched version descends from (still on its way, refused, or beyond the 64 ancestors) stays unconfirmed and changes nothing: the merge then uses the older base, which drops nothing. A stored send never holds more than the entry held when it was built: on a device without drawings it is kept without them, although the payload passes the record's strokes through, so it never makes them look erased once Save drawings is on again.
- **Records that cannot be read** (a later format version or damaged) are kept and never overwritten; their entry does not sync, its changes keep being dated, and when a readable version arrives it merges with the kept base. Notes that cannot be joined and entries with data a record cannot hold are held the same way. The status counts held entries.
- **When an entry gets a record:** once its synced content is not empty (a deck setting, a note, or a drawing it carries), and only after the first fetch of the account finished. A linked entry that becomes empty keeps its record.
- **Deletions.** The companion store reports every deletion with its cause, and the engine follows the rules of Deleting and accounts: a deletion by the user is a pending deletion mark (with the base and the fetched record it needs), sent also after a pause and a restart; what the mark removes is computed with the merge when the payload is built and when a mark arrives. An apply of a mark changes or deletes the entry through its owner by compare-and-swap, like any apply. NOTES-12 keeps the orphan's entry ID, so its record stays.
- **Open documents.** While a document is open its window holds the entry in memory, with edits that are not saved yet, and is the entry's only owner: sync reads what it saved last and changes the entry only through it, by compare-and-swap, and the store knows the owner atomically with the open. Otherwise the document's next save would put the old content back and send it as a new change. A deletion from iCloud clears the open document as SET-07 does.
- **The sync state** is a folder per account next to the companion files, with one file per record, so an edit rewrites only its record's file. A state from a later app version is left alone and its account does not sync; a state that cannot be read is never fatal, its entries simply have no links.

### Switch, states and cost
- **On by default**, one switch and a status line in Settings: up to date, syncing, retrying, or paused with the reason (table below). Sync follows the system's iCloud state: signed out, an account that needs confirming, iCloud restricted, no network or iCloud storage full **pause** it; local data keeps working, nothing is lost, and sync resumes on its own.
- **Every failure states its cause and remedy** (#445, decided by the product owner on 2026-12-24): each failure shows a hint with its true cause and what to do, or that nothing needs doing and sync goes on by itself; no hint may be untrue. Failures change only how sync is retried and shown, never a matching, merge or deletion rule. The transport retries every failure on a backoff (15 s, 30 s, 1 min, 2 min, 5 min, then every 10 min; reset only once every kind of operation that failed (account check, fetch, send) has worked again, so a working fetch does not shorten the wait of failing sends; at once when the app becomes active; storage full every 10 min; a record CloudKit retries itself after the server's wait gets no retry of the transport's own, though an app activation or another retry still sends it). A failure becomes visible after 60 s without a success. Time limits: the account check 30 s, a fetch 2 min and a send 10 min without an event of the session, also for the fetches and sends CKSyncEngine starts on its own (a send with a fetch behind it gets the send limit; batches hold at most 4 MiB, so a slow uplink sends one within the limit). When a fetch or send times out, the transport ends the session; the next try starts a new one from the persisted state, so a late answer is never applied, nothing past the silent step is persisted, the intents stay, and a save that had in fact arrived comes back as a conflict and is merged. Changes added during the ended session may be missing from the persisted state, so the next session reports the status again even if it did not change, and the engine schedules all its pending changes anew. "Not responding" is a display-only health signal of the transport (`SyncTransportEvent.health`), not a pause, because the engine sends only while the transport is available.

  | Status row | True cause | Text (reason; every reason also says the data on this device is safe and keeps working) | Ends |
  |---|---|---|---|
  | Up to date | the last fetch succeeded, nothing waits to be sent (apart from held and failing records), health fine | – | – |
  | Syncing… | no account status yet at launch; a fetch or send runs; a failure under 60 s | – | success, or Retrying… after 60 s |
  | Retrying… | no success for 60 s: the account check fails or times out, a fetch or zone save fails or times out, a send times out, a deletion keeps failing | iCloud doesn't respond right now. SlidePilot keeps trying; nothing needs doing. | the first success |
  | Paused: signed out | no account (the system also reports this when iCloud is off for SlidePilot) | Not signed in to iCloud, or iCloud is turned off for SlidePilot under iCloud in (System) Settings. | account change |
  | Paused: account needs confirming | account temporarily unavailable | Your Apple Account needs to be confirmed. Open iCloud in (System) Settings and follow the steps there; sync then continues by itself. | account change, app active |
  | Paused: restricted | iCloud restricted (Screen Time, device management) | iCloud is restricted on this device … Whoever manages this device can allow it. | account change, app active |
  | Paused: no network | the network path is down, or the last try failed with a network error | No network connection. | the path comes back or a probe succeeds |
  | Paused: storage full | quota exceeded | Your iCloud storage is full. Free up iCloud storage or get more; sync then continues by itself. | retry every 10 min, app active |
  | Paused: removed from iCloud | the zone was purged | SlidePilot's data was removed from iCloud. (Turn On Again) | Turn On Again |
  | Paused: newer version | a later format version | A newer version of SlidePilot synced with this iCloud account. Update SlidePilot to sync. | update |
  | Paused: this build does not sync | the transport cannot sync | This build does not sync with iCloud. | – |
  | (instead of the switch) couldn't start | a build that would sync could not open its sync data, its transport folder or the companion store at launch | iCloud sync couldn't start because SlidePilot couldn't open its sync data. Restart SlidePilot to try again. | relaunch, the only retry the code has |

  Per document (SYNC-08 notes): a record whose save keeps failing for 60 s while others work, or whose payload file cannot be written, is "Couldn't be uploaded to iCloud yet. SlidePilot keeps trying." until its next success. An entry whose payload cannot be encoded is held at once (it is never dropped): "SlidePilot couldn't prepare it for iCloud. It syncs once it changes here or on another device, or after an update of SlidePilot." Deletion marks that are held (no document on this device to show them on) get one line per hold reason in the iCloud section, counted apart from documents: "N deletions haven't reached your other devices yet." with the remedy of the reason (a later version: update SlidePilot on this device; damaged: left as it is until another device saves a readable copy; notes changed on another device: delete the data on the other devices too; cannot be encoded: goes out when the documents change on another device or after an update).
- **No Pro gate** (ADR 0020 unchanged).
- **Free download: no sync for now** (product owner, 2026-12-23, #405; left open on 2026-12-21). `SLIDEPILOT_ICLOUD_SYNC` stays off in its build configuration, so it is built and signed as before: no iCloud or push entitlement, no registered App ID, no provisioning profile. Its Settings show that iCloud sync is available in the App Store version (SYNC-03). Turning it on later is that one setting plus the maintainer steps 2 and 4; the container, the records and the code are the same. With sync on, a build whose profile is missing or does not match does not launch, and the free download has no update mechanism (ADR 0011), so the release steps would then have to check the signed app before notarization.

### Deleting and accounts
**The principle** (decision of 2026-12-22, from the product owner's requirement that data is never lost or deleted unless the user wants it): content disappears from a device only through a user action on a device that had already seen that content. When in doubt, keep: data that comes back is a nuisance, lost notes are fatal.

1. **Only a deletion mark deletes on other devices.** Deleting an entry in Settings ▸ Stored Document Data or in the document (SET-07) does not delete the record: it writes a deletion mark into it, a payload with the format version, the deletion date and the lineage only (no names, fingerprint or content). Marks stay in iCloud for good; they are tiny.
2. **A record that disappears** (deleted without a mark, the zone or all data removed, an error, a reset) never deletes or changes anything on a device. The linked entry keeps all its data and goes up again under the record's name, as a new record: other devices that do the same meet in that one record (a refused save, merged without a base, which keeps everything), so the deck does not split into several records.
3. **What a deletion removes** is computed with the merge and an empty side without change dates, so it never wins over a change it did not know (confirmed by the product owner on 2026-12-22):
   - On the deleting device, when the payload is built: merge(base, empty, fetched). An empty result sends the mark. Otherwise iCloud holds changes this device never saw: the result goes up as a normal record, which then has no entry on this device. A refused save repeats this with the server's version.
   - On a device that fetches a mark for a linked entry: merge(base, local, empty). A send of this device that the mark replaced (by its lineage) counts as synced: it is the base, so its content is deleted too, also when its confirmation was lost. An empty result deletes the entry (through its owner; an open document's data is cleared as SET-07 does; never a pending deletion). Otherwise the entry keeps exactly what it changed and had not synced yet, loses its link and gets a record again.
   - The empty side has no drawings on a device that does not carry them, so a device with Save drawings off never deletes drawings.
   - A deletion on a device without a base (it never had a confirmed version of the record) removes nothing from iCloud: no mark is sent, and the record stays, without an entry on this device.
4. **An expiry** (SET-03) never writes a mark. It deletes the record plainly, and only if the record as fetched after the expiry has no notes and no drawings and was not opened anywhere within the limit; otherwise only the link is dropped. The check is made again when the deletion goes out (the transport asks the engine, as it asks a save for its payload): a record that got content or was opened meanwhile, a mark, an unreadable or a missing record is not deleted. By rule 2 this deletes nothing on another device.
5. **Every other way an entry disappears** (NOTES-12 removing the fresh entry, a missing file, a lost store) never touches iCloud: the link is dropped, the record stays.
6. **While the switch is off,** a deletion by the user stays on the device: the link is dropped and the record stays in iCloud.
7. **A fetch that fails, a record without its payload, or a payload that cannot be read** is never an empty record and never a deletion: the link is held.
8. **All data removed from iCloud** in the system settings (`CKSyncEngine` reports the zone as purged): every link of the account is dropped, nothing on the device changes, and sync pauses (records that other devices upload again in the meantime are only kept, to be linked later) with a reason of its own until the app turns it on again; then the entries upload as new records, after a first full fetch, so a record another device uploaded first can be linked (#400 matching) instead of uploaded twice. A reset of encrypted data drops the links too, and the entries upload again after a full fetch.

- Turning sync **off** keeps the data on the device and in iCloud. The user can remove it from iCloud in the system's iCloud storage settings.
- **Sign-out:** sync stops, the local data stays and keeps working. Signing in to the same account again merges as usual.
- **Switch to another account** (decided by the product owner on 2026-12-21): the local data stays on the device and keeps working. Entries that were synced with the old account are not uploaded to the new one, also when they are edited later. Entries that were never synced with any account, and entries created after the switch, sync with the new account. The sync state of the old account is set aside and used again when the user signs back in to it, which merges as usual. The Settings status says that some documents belong to another iCloud account and are not synced.
- **Taking documents into the new account** (SYNC-08, decided by the product owner on 2026-12-23): nothing moves on its own; the user decides. Once the current account may decide entries (sync on, a fetch finished since sync could run), the app asks once whether the documents of another account should sync with this one. Not Now is stored in the current account's state and never asks again; the documents keep working on the device. Stored Document Data notes such an entry and offers the same per entry and for all of them. Taking over releases the entry's link in the other account (the link's record stays in that account's state as a record without an entry; never deleted, never marked, nothing scheduled for it) and decides the entry in the current account as any entry without a link: attach, ask or a new record. The entry's data on the device is not touched by the release, and changes not yet uploaded to the old account go to the new one only. Back in the old account the entry belongs to the new one and counts as another account's there, with the same question; taking it over again finds the old record by the usual matching. An account written by a later app version is never touched. A takeover asked for while the current account cannot decide is refused and changes nothing; the app offers it again later.

### Architecture
- **Packages:** the fingerprint type and matching rules, the sync record model, the merge and the **engine** that decides what to send and what to apply live in `SlidePilotCore`, behind a small **transport protocol** with an in-memory fake, tested with Swift Testing. Computing the fingerprint reads the PDF and lives in `SlidePilotRendering`.
- **The CloudKit transport** lives in its own package, `SlidePilotCloudSync` (#402), because the translation between `CKSyncEngine` and the transport protocol is logic that must be tested and the app target has no unit tests: an actor that decides what to report and what to keep pending, tested with a fake of a small backend protocol, and a thin adapter, the only code that touches `CKContainer`, `CKSyncEngine` and `CKRecord`. Private database, one zone `Decks`, record type `Deck` with one asset field `payload` (the schema is in `docs/release.md`); the change tag is the record's encoded system fields; the account ID is the SHA-256 of the container's user record name.
- **App target:** only creates the transport (the unavailable one in builds without the Info.plist key, in test runs and in the Mac test host build) and holds the settings UI.
- **Entitlements per build:** today the app has no `.entitlements` file; its sandbox entitlements come from build settings. Sync adds an entitlements file with iCloud (CloudKit, the container) and push notifications, and an Info.plist key with the container ID. **One build setting of its own, `SLIDEPILOT_ICLOUD_SYNC`, sets both together.** It is on in the Release configuration (App Store, TestFlight), off in Debug and, until the decision in #405, off in the `FreeDownload` configuration; the git-ignored `Config/Local.xcconfig` can turn it on for Debug, for the maintainer's own device runs. A switch on `SLIDEPILOT_BUNDLE_ID_SUFFIX` alone is not enough: an ad-hoc signed Mac build with these entitlements does not launch, and a team-signed one needs a provisioning profile with iCloud, which `xcodebuild` creates only with `-allowProvisioningUpdates`. So the Mac test build, the Mac snapshots (also their ad-hoc fallback), CI (`CODE_SIGNING_ALLOWED=NO`) and the build and test commands of local sessions never carry the entitlement and need no profile. Without the Info.plist key the app uses a transport that reports "unavailable" and **never creates a `CKContainer`**; the Settings row then explains that this build does not sync. App-hosted tests never start the CloudKit transport. Xcode merges the build-setting sandbox entitlements into the file (verified in #402).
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
- Two strokes with exactly the same color and points on one canvas count as one.
- Releases need a schema deployment. If the free download syncs, it needs a Developer ID provisioning profile.
- New feature rows SYNC-01 to SYNC-07. Implementation: #398, #400, #402, #404, #405.
