---
title: Notes
---

Show or hide the notes with **N** or the toolbar's **Layout** menu. SlidePilot has two notes modes, chosen in **Layout ▸ Notes Mode** (Mac: **View ▸ Notes Mode**):

- **Text**: notes you type, one page of notes per slide. Works with any PDF.
- **Split**: the notes are part of the PDF pages, as Beamer creates them with `show notes on second screen`. You see the notes half; the audience sees the slide half.

## Text notes

Click or tap into the notes and type. A slide without notes shows "Add notes for this slide".

- **Formatting**: bold, italic, underline, alignment, lists and spacing. On the Mac use the **Format** menu; on iPad and iPhone use the buttons above the keyboard.
- **Lists**: type `* ` or `- ` at the start of a line to start a bullet or dash list. Return continues the list; Return on an empty item ends it.
- **Text size**: **Format ▸ Font ▸ Bigger / Smaller** (⌘+ / ⌘- while you type notes) changes the size for all slides of the PDF.
- **Done**: finish editing with ⌘↩ or Esc, by clicking outside the notes or, on iPad and iPhone, with **Done**. While you edit, the arrow keys move in the text; change slides with ⌃⌘← and ⌃⌘→.

Notes are **saved automatically** with the PDF inside SlidePilot. There is nothing to save, and nothing changes in the PDF. See [Your Data](/your-data/).

### Notes of build steps

All [build steps](/features/beamer/#frames-and-build-steps) of a slide share one note: type it on any step, and it is there on all of them.

- To write a note for each step, turn off **Layout ▸ Share Notes Between Build Steps** on that slide. Each step then starts with a copy of the note.
- If the steps already have different notes, for example from an older version or an imported file, they stay as they are. Turning on **Share Notes Between Build Steps** combines them into one note, after asking.

On the Mac the item is also in the **View** menu. If you turn off **Group Build Steps**, every PDF page has its own note.

## Split notes from Beamer

With `\setbeameroption{show notes on second screen=right}`, every PDF page holds the slide and its notes side by side. Choose where the notes are in **Split Position**:

| Split Position | Shortcut |
|---|---|
| None (no split) | ⌥⌘0 |
| Right | ⌥⌘1 |
| Left | ⌥⌘2 |
| Bottom | ⌥⌘3 |
| Top | ⌥⌘4 |

The audience, the next-slide preview, the navigator and remote devices then show only the slide half. The PDF can choose the position itself; see [Beamer and LaTeX](/features/beamer/#notes-on-the-second-screen).

## Importing and exporting notes

**Import Notes…** (⇧⌘O) and **Export Notes…** (⇧⌘E) read and write an RTF file with one section per PDF page. On the Mac they are in the **File** menu; on iPad and iPhone in the toolbar's **Import and Export** menu. Importing replaces all notes, after asking. A note shared by build steps is in the file once for each step. Exporting opens a save dialog on the Mac. On iPad and iPhone it opens the share sheet, where you can save the file to Files or send it with AirDrop or Mail.

The RTF format is the one older SlidePilot versions used, so notes files from SlidePilot 1 can be imported. On the Mac, SlidePilot also finds such a file by itself when it sits next to the PDF and is named like `<pdf name>-notes.rtf` (also with `_` or a space, and `Notes` or `Notizen`): it asks once for access to the folder, then imports it.

In the RTF file each page starts with a separator line; the number in it is ignored, the order counts:

```
#SLIDEPILOT-NOTES-PAGE-SEPARATOR#-Page-1
Notes for the first page
#SLIDEPILOT-NOTES-PAGE-SEPARATOR#-Page-2
Notes for the second page
```

When you add or remove slides in the PDF, the notes stay with their page. Check the notes after the change.
