---
title: iCloud Sync
---

SlidePilot keeps your notes, drawings and the settings of each PDF the same on all your Macs, iPads and iPhones that are signed in to the same Apple Account. There is nothing to set up: iCloud sync is on unless you turn it off.

## What syncs

- **Notes** of every slide.
- **Drawings**, while [Save drawings](/features/drawing/#keeping-drawings) is on.
- **Settings of each PDF**: notes mode and notes position, the pointer and its appearance, whether build steps are grouped, and the timer mode and set time.

What does not sync:

- **The PDF itself.** Keep it in iCloud Drive, or copy it to the other device. When you open it there, its notes, drawings and settings are already there.
- The **layout** and the **slide navigator**, because they fit the screen of each device.
- A timer set to an **end time**, because it belongs to one talk on one device.
- **App-wide settings**, such as the appearance, Save drawings, the timer warnings and the remote control settings.

## How SlidePilot recognizes a PDF

SlidePilot recognizes a PDF on another device by its content, not by its name or folder:

- A **renamed, moved or copied** PDF gets its data without a question.
- A **changed version** of the same deck, for example after you recompiled it, gets its data without a question if it keeps its name and folder in iCloud Drive.
- When SlidePilot is **not sure** that two PDFs are the same deck, for example a recompiled PDF outside iCloud Drive or another version with the same name, and the other one has notes or drawings, it asks once when you open the PDF. It also asks before it joins the notes or drawings of two versions of a deck that each have their own. Choose **Use Together** to use the data for both, or **Keep Separate** to keep them apart. SlidePilot remembers your answer. Until you answer, the PDF's data stays on this device.

Two PDFs that are both on the same device always keep their own data, however similar they are.

## When two devices change the same thing

You can work on a deck on several devices, also offline. When the devices sync:

- **Notes** of a slide that you changed on both devices are kept together: both texts, with a blank line between them, the later change first. No text is lost.
- **Drawings** are joined: strokes drawn on either device are kept, and strokes erased on either device are gone.
- For a **setting** changed on both devices, the later change wins.

## Turning it off and on

Turn sync off or on with **Settings ▸ General ▸ iCloud Sync**. Turning it off deletes nothing, neither on the device nor in iCloud; your data keeps working on the device. Turning it on again syncs your changes from the time it was off.

**Status** below the switch shows whether everything is up to date, whether SlidePilot is syncing, or why sync is paused. While sync is paused, everything keeps working on the device and nothing is lost; sync continues by itself once the reason is gone.

| Paused because | What you can do |
|---|---|
| You are not signed in to iCloud | Sign in with your Apple Account in the system settings. |
| iCloud is off for SlidePilot | Turn on iCloud for SlidePilot in the iCloud settings of your Apple Account. |
| Your iCloud storage is full | Free storage in iCloud or choose a larger plan. |
| There is no network connection | Wait until the device is online again. |

If you remove SlidePilot's data from iCloud in the system settings, your data stays on the device and sync pauses until you turn it on again in SlidePilot.

## Deleting data

- Deleting the data of a PDF in [Stored Document Data](/your-data/#stored-document-data) removes it on your other devices too. Changes that this device had not seen yet, or that another device had not synced yet, are kept. While iCloud sync is off, deleting removes the data on this device only.
- Turning off [Save drawings](/features/drawing/#keeping-drawings) on one device deletes the drawings on that device only. Your other devices keep theirs.
- Sync never deletes data by itself. When a PDF's data is gone from iCloud for another reason, your devices keep their copy.

To remove all of SlidePilot's data from iCloud, use the iCloud storage management in the system settings of any of your devices.

## Requirements and limits

- iCloud sync needs the **App Store version** of SlidePilot. The free download from GitHub does not sync for now.
- All devices must be signed in to the **same Apple Account** with iCloud, and need an **internet connection** to sync.
- Data you stored **before the update** syncs once each device has the update.
- If you sign in to **another Apple Account**, data that synced with the previous account stays on the device but does not sync with the new one; Status says so. It syncs again when you sign back in to the previous account.
