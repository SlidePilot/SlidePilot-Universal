---
title: Your Data
---

SlidePilot stores your **notes**, **drawings** (with Save drawings on) and the **settings of each PDF** (layout, notes mode, pointer) by itself. It saves every change right away. Nothing is written into the PDF or next to it. With [iCloud Sync](/icloud-sync/), the notes, drawings and most settings of each PDF are the same on all your devices.

## If your changes can't be saved

When your device has no storage left, SlidePilot can't save new notes and drawings. It then shows **Your Changes Can't Be Saved**. Your changes stay in SlidePilot while it is open, so don't close the app. Free up storage and return to SlidePilot; it saves them by itself after a few seconds. During a presentation the message waits until the end. On the Mac, SlidePilot also asks before you quit with unsaved changes.

If the message says that SlidePilot can't write to the storage for another reason, [export a SlidePilot file](#moving-data-to-another-device) to keep your changes.

This is about the storage of your device. iCloud Sync doesn't replace it, because SlidePilot saves every change on your device first. If your iCloud storage is full, your data stays safe on this device; see [iCloud Sync](/icloud-sync/).

## Moving and renaming PDFs

The data stays with the PDF when you rename or move it, and when LaTeX replaces it. If SlidePilot cannot find the PDF any more, for example because you copied it to another drive or downloaded it again, it asks when you open the new copy: **Use Data from a Missing PDF?**

## Moving data to another device

With [iCloud Sync](/icloud-sync/) on, your devices signed in to the same iCloud account get the data by themselves. To give the data to someone else, to move it without iCloud, or to keep a copy, export a **SlidePilot file**:

- Mac: **File ▸ Export ▸ SlidePilot File…**
- iPad and iPhone: **Import and Export ▸ SlidePilot File…** under Export in the toolbar, which opens the share sheet (Save to Files, AirDrop, Mail)

Open the file on the other device (for example with AirDrop or from Files) to import it into the matching PDF. If the PDF is already open, you can also choose **File ▸ Import ▸ SlidePilot File…** (Mac) or **Import and Export ▸ SlidePilot File…** under Import (iPad and iPhone). SlidePilot asks before it replaces existing notes, drawings or settings, and warns if the file was made for a PDF with another name or number of pages. If the PDF is in draw mode, the import starts when you stop drawing; exporting works while you draw. The PDF itself is not part of the file.

## Stored Document Data

**Settings ▸ General ▸ Stored Document Data…** lists the data of every PDF: what it holds, when the PDF was last opened, and **PDF not found** when SlidePilot cannot find the PDF. From there you can export an entry as a SlidePilot file, or delete entries: **Delete…** next to the list deletes the selected entries (on iPad and iPhone, tap **Edit** first to select them; the same goes for the sync actions for a selection), and the **More** menu (… on iPad and iPhone) holds **Delete Data of Missing PDFs…** and, when they apply, the sync actions below. With iCloud sync on, deleting an entry removes the data on your other devices too, except for an entry of another iCloud account, which is deleted on this device only; see [Deleting data](/icloud-sync/#deleting-data). With iCloud sync on, an entry shows a note only when it doesn't sync like the rest. The note says why and what helps:

- **Belongs to another iCloud account**: choose **Sync with This Account** in its context menu or, for the selection, in the **More** menu, or **Sync All with This Account** (above the list on iPad and iPhone, in the **More** menu on the Mac). If the note adds that it needs a newer version of SlidePilot, update SlidePilot on this device first.
- **Waits for your answer**: SlidePilot asks when you open the PDF.
- **A newer version of SlidePilot saved it**: update SlidePilot on this device.
- **The notes of a page differ on two devices**: SlidePilot couldn't combine them. Make the notes of that page the same on both devices; then the document syncs again.
- **Its copy in iCloud can't be read**: SlidePilot keeps the data on this device and leaves the copy in iCloud as it is. Choose **Sync as New Copy…** in its context menu or, for the selection, in the **More** menu to upload this device's data as a new copy. Do the same on your other devices that show this note: their data is combined with the new copy, and nothing is deleted.
- **Holds data that SlidePilot can't sync** (or, for another iCloud account, **Can't be synced**): the data stays on this device only.
- **Couldn't be uploaded to iCloud yet**: nothing to do; SlidePilot keeps trying.
- **Can't be synced yet**: SlidePilot keeps the data on this device. It syncs once the document changes on this or another device, or after an update of SlidePilot.

SlidePilot never deletes notes or drawings by itself; settings of PDFs without notes or drawings are removed after 12 months.
