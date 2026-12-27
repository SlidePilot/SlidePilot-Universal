---
title: iCloud Sync
---

SlidePilot keeps your notes, drawings and the settings of each PDF the same on all your Macs, iPads and iPhones that are signed in to the same iCloud account. There is nothing to set up: iCloud sync is on unless you turn it off.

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
- When SlidePilot is **not sure** that two PDFs are the same deck, for example a recompiled PDF outside iCloud Drive or another version with the same name, and the other one has notes or drawings, it asks once when you open the PDF: **Use Synced Data for This PDF?**

When only the synced PDF has notes or drawings, choose **Use Data** to use them for this PDF, or **Don't Use**. When both have notes or drawings, choose **Use Together** to join them, or **Keep Separate**. Closing the question with Esc counts as Don't Use or Keep Separate. Either way, the data of both PDFs stays intact, and SlidePilot does not ask again for these two. Until you answer, the PDF's data stays on this device.

Two PDFs that are both on the same device always keep their own data, however similar they are.

## When two devices change the same thing

You can work on a deck on several devices, also offline. When the devices sync:

- **Notes** of a slide that you changed on both devices are both kept: the text changed last comes first, then, after a blank line, the paragraphs of the other text that it does not have yet. If you cleared the notes on one device and changed them on the other, the changed notes stay.
- **Drawings** are joined: strokes drawn on either device are kept, and a stroke erased on one device is gone on both. Erasing never removes strokes that the device had not received yet.
- For a **setting** changed on both devices, the later change wins.

## During a talk

Sync never interrupts your talk. A talk is running while the audience sees your presentation and the time has started. Your first **Next Slide** starts it; a timer with an end time runs right away.

- **Notes and drawings** still arrive at once, so a change you made on another device shortly before is there. A drawing for the current slide then appears on it.
- **Settings of the PDF**, such as the notes mode or the pointer, wait until the talk is over.
- **Questions** wait too. So does the deletion of a PDF's data on another device.

The talk is over a few seconds after you end the presentation or disconnect the display, or when you choose **Reset Time** or close the PDF.

The **time** is protected even without a presentation: once it has started, sync never changes it. If you set another timer on a different device, it shows after **Reset Time** or when you open the PDF again.

## Turning it off and on

Turn sync off or on with **iCloud sync** in the **iCloud** section of the settings: on the Mac in **Settings ▸ General**, on iPad and iPhone below Stored Document Data. Turning it off deletes nothing, neither on the device nor in iCloud; your data keeps working on the device. Turning it on again syncs your changes from the time it was off.

**Status** below the switch shows **Up to date**, **Syncing…**, **Retrying…** or **Paused** with the reason. **Retrying…** means iCloud hasn't answered for a minute: SlidePilot keeps trying by itself, and you don't need to do anything. While sync is paused, everything keeps working on the device and nothing is lost. Most reasons end by themselves once fixed; after **Turn On Again** or an update you take the step yourself.

| Paused because | What you can do |
|---|---|
| You are not signed in to iCloud, or iCloud is off for SlidePilot | Sign in to iCloud, or turn on iCloud for SlidePilot, in System Settings (Mac) or Settings (iPad, iPhone). |
| Your Apple Account needs to be confirmed | Confirm your Apple Account under iCloud in System Settings (Mac) or Settings (iPad, iPhone). |
| iCloud is restricted on this device, for example by Screen Time or device management | Whoever manages this device can allow it. |
| There is no network connection | Nothing: sync continues once the device is online again. |
| Your iCloud storage is full | Free up iCloud storage or get more. |
| A newer version of SlidePilot synced with this iCloud account | Update SlidePilot on this device. |
| SlidePilot's data was removed from iCloud | Choose **Turn On Again** to upload the data on this device to iCloud again. |

If the iCloud section says that **iCloud sync couldn't start**, SlidePilot couldn't open its sync data when it launched. Restart SlidePilot.

Below the status, a line counts the documents that do not sync right now, for example because they belong to another iCloud account, wait for your answer to the question above, or couldn't be uploaded yet. [Stored Document Data](/your-data/) shows for each of them why, and what helps.

Another line appears when deletions made on this device haven't reached your other devices yet. Where you can help, it says how: update SlidePilot, or delete the data on your other devices too.

## Deleting data

- Deleting the data of a PDF in [Stored Document Data](/your-data/#stored-document-data) removes it on your other devices too. Changes that this device had not seen yet, or that another device had not synced yet, are kept. While iCloud sync is off, deleting removes the data on this device only. The data of a PDF that belongs to another iCloud account is deleted on this device only too; that account keeps its copy.
- Turning off [Save drawings](/features/drawing/#keeping-drawings) on one device deletes the drawings on that device only. Your other devices keep theirs.
- Sync never deletes data by itself. When a PDF's data is gone from iCloud for another reason, your devices keep their copy.

To remove all of SlidePilot's data from iCloud, use the iCloud storage management in the system settings of any of your devices.

## Requirements and limits

- iCloud sync needs the **App Store version** of SlidePilot. The Mac app downloaded outside the App Store does not sync for now.
- All devices must be signed in to the **same iCloud account** and need an **internet connection** to sync.
- Data you stored **before the update** syncs once each device has the update.
- If you sign in to **another iCloud account**, data that synced with the previous account stays on the device but does not sync with the new one until you decide. SlidePilot asks once whether to sync these documents with the account you're signed in to now. **Not Now** (or Esc) keeps them on this device and doesn't ask again for this account; you can still choose **Sync with This Account** later in the iCloud section of Settings or for single documents in **Stored Document Data**. Syncing them with the new account doesn't change or delete anything in the previous account. If you never take them over, they sync again when you sign back in to the previous account. If you take them over and later switch back, text or drawings that you replaced or deleted in the previous account can come back once; SlidePilot keeps rather than loses data.
- If a newer version of SlidePilot stored sync information on this device, iCloud sync pauses until you update SlidePilot here, so nothing goes into an account you didn't choose.
