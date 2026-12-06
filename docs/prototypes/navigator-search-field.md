# Prototype: system search field in the slide navigator

Issue #337, decision #344 · LAY-06, LAY-11, LAY-12 · Release 2.1

## Question

The navigator's page and search field is hand-made: a plain text field in a glass capsule with its own magnifier, clear button, style switch and close button. ADR 0010 asks for the system component where one exists. This prototype checks whether the system search field (`.searchable`) can replace it in the Mac sidebar, the iPad sidebar and the iPhone sheet, without losing what the field does today:

1. Return goes to a page or shows the highlighted match; Return again goes to the next match (LAY-06).
2. Down and Up (and Cmd-G, Shift-Cmd-G) step through the matches while the field has the focus.
3. Esc ends a break, then clears the search, then closes the navigator.
4. Cmd-F puts the focus in the field and selects its text.
5. Where the field sits, and what the iPad column and the iPhone sheet need for it.
6. Where the style switch and the match count go; light and dark mode; accessibility text sizes.
7. What comes for free and what is lost (page entry, prompt, VoiceOver value, plain keys).
8. How much hand-written code and how many platform branches go or come.

## What was tried

Prototype code on the branch `prototype/navigator-system-search` (draft PR #351, never to be merged), one commit on top of the navigator fixes of #337. Only `SlideNavigator.swift` changed.

| Part | How |
|---|---|
| Field | `.searchable(text:placement:prompt:)` with the prompt "Page or Search", plus `.searchFocused`, `.searchSelection` and `.onSubmit(of: .search)` calling the existing submit logic |
| Keys | The existing `onKeyPress` handlers for Esc, Down and Up, attached to the view that carries `.searchable` |
| Sidebar (Mac, iPad) | Placement `.sidebar` |
| Sheet (iPhone, iPad narrow window) | The sheet content wrapped in a `NavigationStack`, placement `.navigationBarDrawer(displayMode: .always)`; with the launch argument `-PrototypeSheetSearch bottom` placement `.automatic` (bottom of the sheet on iOS 26 and later) |
| Style switch and count | A row of their own in `safeAreaInset(edge: .top)` below the field: the segmented style picker and the text "N matches" |
| Close button (compact height) | A standard `Button(role: .close)` in the sheet's toolbar (`.cancellationAction`) |
| Clearing after Return | As today, the field is cleared inside the submit; with `-PrototypeDeferClear YES` one run loop later (see the iPad results) |

Every submit, Esc, Down and Up logs a line starting with `PROTOTYPE` to the console, so a run with `simctl launch --console` shows which keys reached the app.

## Environment

- iPad Pro 13-inch (M5) simulator and iPhone Air simulator, iOS 27.2 SDK, Xcode 26.6, fixtures `outline.pdf` and `plain-slides.pdf` from "On My iPad/iPhone".
- The simulators had no hardware keyboard attached to the app (`GCKeyboard.coalesced` was nil), so all typing went through the on-screen keyboard. The simulator tool cannot send Esc or Cmd shortcuts.
- Mac: the test host did not answer (`mac-test-host.py status`), so the Mac was not driven. The Mac snapshot target renders the navigator outside a split view, where a sidebar search field has no place to go (see Mac).

## Results per platform

### iPad, sidebar

| Point | Result |
|---|---|
| 1 Return, text search | OK for the first Return: the list shows the highlighted match and the next match gets the highlight. The field gives up the keyboard, so Return again goes to the presenter (next slide), the same as the hand-made field without a hardware keyboard today. The refocus path for a hardware keyboard (`keepsFieldFocus`) was not reached |
| 1 Return, page number | Goes to the page and clears the field. **The app quit in 2 of 4 tries**, both times on the first Return after an install or launch. Not reproduced in later tries, with or without the deferred clear; no crash report was available in the sandbox. With the deferred clear the on-screen keyboard once stayed up after the jump |
| 2 Down, Up | **Not delivered.** With the field focused, Down did not reach the `onKeyPress` handler (no log line, the highlight stayed). The system field keeps the arrow keys. Cmd-G not testable |
| 3 Esc | Not testable in the simulator |
| 4 Cmd-F | Not testable in the simulator. `.searchFocused` and `.searchSelection` compile and set the focus and selection when driven from code |
| 5 Placement | The column bar exists (it holds the sidebar toggle); the field sits full width below it. The hidden column bar that #286 gave as a reason for the hand-made field does not apply on iOS 26 and later. Cost: the style switch moves to a row of its own, about 31 pt more height before the first thumbnail. Thumbnails scroll under the field with the system scroll edge effect |
| 6 Style switch, count | Row below the field, count right-aligned next to the switch. Light mode checked; dark mode did not apply to the running app in the simulator; accessibility sizes not checked |
| 7 Free / lost | Free: system look, clear button, dictation. Lost: the "Go" key label (the keyboard shows the search key), Down and Up stepping, the match count in the field's VoiceOver value (it moved to the count label) and the hint "Goes to a page number or searches the text of the slides.". The system clear button ends editing, after which typed keys go to the presenter |

**Not tested:** iPad narrow window (sheet), VoiceOver, accessibility text sizes, hardware keyboard.

### iPhone, sheet

| Point | Result |
|---|---|
| 1 Return, text search | Goes to the match and closes the sheet, as today |
| 2 Down, Up | Not testable (no hardware keyboard in the simulator) |
| 3, 4 Esc, Cmd-F | Not testable |
| 5 Placement, top | Needs a `NavigationStack` in the sheet. With the bar drawer the sheet gets an **empty navigation bar** with a system back chevron that dismisses the sheet (not added by the prototype); about 45 pt of the medium detent go to it. Focusing the field grows the sheet to the large detent, the bar collapses and the field moves up with a system Cancel (X) button |
| 5 Placement, bottom | `.automatic` puts the field at the bottom of the sheet, close to the keyboard; the style switch stays at the top below the empty bar, so switch and field are split |
| 6 Style switch, count | Row below the field, count right-aligned. Dark mode checked; accessibility sizes not checked |
| 7 Free / lost | Same as iPad. The empty bar and the system back chevron are new and look like navigation where there is none |

**Not tested:** compact height (landscape), where the toolbar close button would show; VoiceOver.

### Mac, sidebar

Not tested. The test host did not answer, and the snapshot target shows the navigator in a window of its own, not in a `NavigationSplitView`, so `.sidebar` placement has nowhere to put the field. Points 1 to 4 are the ones that matter most on the Mac and need a manual run (see Re-running):

- Return: does it submit, or does the field only select its text, as #286 reported?
- Return again: next match?
- Down, Up, Cmd-G, Shift-Cmd-G while the field has the focus.
- Esc order (break, clear, close) and Cmd-F (focus and select).

## Code

| | Hand-made field (today) | Prototype |
|---|---|---|
| Field view | `PageNumberField`, about 115 lines: capsule, magnifier, clear button, style switch, close button, VoiceOver value and hint | `SystemSearchField` modifier, about 60 lines, plus the `NavigationStack` around the sheet content |
| `#if os` branches | 1 (keyboard type and submit label on iOS) | 3 (the same one, plus the placement and the sheet placement) |
| Unchanged and still needed | `NavigatorFieldFocus`, `keepsFieldFocus`, `KeyboardHandBack`, `navigatorEscape()`, the typed-letter-to-field key handler | same |

The prototype removes the custom capsule and its clear button, but none of the keyboard logic: focus hand-back, Return again, Esc order and typing into the field from the thumbnails stay as they are. It adds a navigation stack and a placement branch for the sheet.

## Recommendation

**Keep the hand-made field for 2.1 on all platforms, and keep its justification in the code.** The system field loses Down and Up stepping on the iPad (the arrow keys stay in the field), adds an empty bar with a back chevron to the iPhone sheet, splits the field from the style switch, and quit the app twice on a page-number Return without a known cause. It removes only the drawing of the field; all keyboard and focus logic stays. The original reason, Return on the Mac sidebar field, is still unverified.

Revisit after 2.1 only if a manual Mac run shows that Return submits and Return again goes to the next match in the sidebar field, and a way is found to step through matches with Down and Up (for example Cmd-G only, which needs a product decision for LAY-06).

## What a real implementation would need

- A decision on LAY-06 for Down and Up while the field has the focus (keep, or replace by Cmd-G only).
- The cause of the quit on a page-number Return, with a crash report from a run outside the sandbox; probably clearing the bound text inside the system field's own submit.
- On the iPhone, a sheet without the empty navigation bar (`.toolbarVisibility(.hidden, for: .navigationBar)` or the bottom placement), tested at both detents and at compact height with the close button.
- The match count and the hint moved into the VoiceOver output of the field or the list, so VoiceOver users still hear how many matches there are.
- Layout at accessibility text sizes for the separate switch row, on iPad and iPhone.
- A Mac snapshot (or test host scenario) that shows the navigator inside the split view, so the sidebar field can be captured.
- Updates to LAY-06 in `docs/features.md`, the user docs page on the navigator, and the justification comment in `SlideNavigator.swift`.

## Re-running

Check out `prototype/navigator-system-search` and build the scheme `SlidePilot`.

iPad and iPhone simulator:

1. Copy the fixtures with `scripts/sim-copy-fixtures.sh <UDID>`, install the app, open `outline.pdf` from "SlidePilot Fixtures".
2. Launch with the console to see which keys reach the app: `xcrun simctl launch --console --terminate-running-process <UDID> <bundle ID> -AppleLanguages "(en)"`. Add `-PrototypeSheetSearch bottom` for the bottom field in the iPhone sheet and `-PrototypeDeferClear YES` to clear the field one run loop after a page-number Return.
3. Open the navigator, type a page number and Return; type a word and Return twice; with a hardware keyboard press Down and Up while the field has the focus and watch for `PROTOTYPE down` and `PROTOTYPE up` in the console.

Mac (manual, points 1 to 4):

1. Run the scheme `SlidePilot` on the Mac and open `outline.pdf`. Show the navigator in the sidebar.
2. Type `result` and press Return. Expected: the first match is shown and the next one highlighted. Press Return again: the next match is shown. Note if the field only selects its text instead.
3. Type `result` again, press Down and Up, then Cmd-G and Shift-Cmd-G. Note whether the highlight moves.
4. Type `5` and Return: the presenter shows slide 5 and the field is empty.
5. Start a break, focus the field and press Esc three times: the break ends, then the search clears, then the navigator closes.
6. Click a thumbnail, press Cmd-F: the field gets the focus and its text is selected.
