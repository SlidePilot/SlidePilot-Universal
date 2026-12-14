---
title: Presenting
---

SlidePilot shows two things: the **presenter view** for you and the **presentation** for the audience, which shows only the current slide (with the pointer, drawings and curtain).

## On the Mac

The presenter view is the document window. The presentation is a second window that runs in full screen.

- **With a second screen** (a display, projector or AirPlay with "Use as Separate Display"), opening a PDF starts the presentation on that screen right away.
- **With one screen**, only the presenter window opens. Click the **Presentation** button in the toolbar or choose **Presentation ▸ Start Presentation** (⌥⌘P) to show the presentation in full screen in its own Space. Switch Spaces with Mission Control or a swipe.
- **Screens that come and go** are handled for you: connect a screen while presenting and the presentation moves there; disconnect it and the presentation moves to a remaining screen. The move takes a few seconds, because SlidePilot waits until macOS has rearranged the windows; the presentation then opens again in full screen, your presenter window stays where it was, and the slide, drawings and a running trial carry on. If you close the lid of a MacBook while the presentation runs on a display, the presentation stays there and your keys still change the slides.
- While the presentation runs, the toolbar button is highlighted and the menu item says **End Presentation**. Both (and ⌥⌘P) close the presentation, also when it runs in its own Space and while it is still opening or moving to another screen. Closing the presentation window keeps the presenter; **Start Presentation** opens it again. Closing the presenter window closes both.
- **Choosing the display:** with two or more screens, choose one in **Presentation ▸ Presentation Display**. The presentation moves there right away. If your presenter window is on that screen, the two swap; a presenter window in full screen cannot be moved, so it stays, and the presentation opens in its own Space on the same screen (switch with Mission Control). SlidePilot remembers your choice for the same set of screens and starts there next time.

Each open PDF has its own presenter and presentation window.

## On iPad and iPhone

Connect a display with a cable, or choose an AirPlay receiver (Apple TV, a smart TV or a Mac) in **Control Center ▸ Screen Mirroring**. SlidePilot then uses the display for the presentation, while your device keeps the presenter view.

- Without an open PDF, the display shows a "Ready to present" screen.
- With several SlidePilot windows on iPad, the display shows the PDF of the window you are working in.
- AirPlay shows the presentation only while SlidePilot is in the foreground; otherwise it mirrors your screen again.
- As long as no display is connected, the **Present on a second screen** button in the toolbar explains how to connect one.

Without SlidePilot Pro, the presentation on a second screen can be tried for 5 minutes at a time; see [SlidePilot Pro](/pro/).

## Changing slides

| Action | How |
|---|---|
| Next slide | → ↓ Page Down, a presentation clicker, or swipe left on the presenter view |
| Previous slide | ← ↑ Page Up, or swipe right |
| Next or previous frame | ⇧ and the arrow keys, or swipe left or right with two fingers on the current slide; on iPad and iPhone also in the menu of **Go Back** |
| First or last slide | Home / End, **Presentation ▸ First Slide** and **Last Slide** (⌃⌘↑ / ⌃⌘↓), or on iPad and iPhone in the menu of **Go Back**; **Go Back** returns |
| Previously viewed slide | **Go Back** in the toolbar or ⌃G; press it again to return |
| Any slide | The [slide navigator](/features/layout/#slide-navigator) |

Most presentation clickers send the arrow or Page keys, so they work without any setup. On iPad and iPhone, the keys work with a hardware keyboard, and a [remote device](/features/remote/) can change slides too. A swipe changes the slide once your finger has moved about 40 points sideways, more sideways than up or down, the same on the presenter and on a remote device.

With VoiceOver on iPad and iPhone, swipe up or down on a slide to change slides. On every device, the current slide also has the **Next Slide** and **Previous Slide** actions, also while you draw.

## Links

Links in the PDF work on the current slide, the next-slide preview and the presentation:

- **Links to another slide** jump there; **Go Back** returns.
- **Web links** open in your browser.
- **Links to files** (`\href{run:…}` in LaTeX) open documents and videos in their app on the Mac and in Quick Look on iPad and iPhone. Programs and scripts are never opened. See [Beamer and LaTeX](/features/beamer/).

On iPad and iPhone, tap a link to follow it.

## Zooming into a slide

Magnify a detail of the current slide up to 500 %. You and the audience see the same part, and the [pointer](/features/pointer/), links, videos and [drawings](/features/drawing/) stay in place. Nothing needs to be switched on first:

| | Zoom | Move the visible part |
|---|---|---|
| Touch | Pinch on the current slide | Drag with one finger |
| Trackpad | Pinch; on the Mac also double-tap with two fingers | Scroll with two fingers |
| Mouse | ⌥ and the scroll wheel | Scroll wheel, or drag |
| Keyboard | ⌘+ and ⌘- | ⌥⌘ and the arrow keys |

While the slide is zoomed, the corner of the current slide shows the magnification. Click or tap it to see the whole slide again (⌘0), or hold it for more commands. The **Presentation** menu has them too.

- Going to another slide always shows it whole.
- While zoomed, dragging on the current slide moves it; double-tap and drag still [points](/features/pointer/). Swipe anywhere else, such as on the next slide or the notes, to change slides.
- In draw mode a drag draws: move the slide with a pinch, by scrolling or with the keyboard.
- On a zoomed slide a two-finger swipe moves the slide instead of changing frames (or slides while you draw).
- While you type notes, ⌘+ and ⌘- change the size of the notes text.

## Keeping the display awake

While a presentation is shown to the audience (the presentation window on the Mac, an external display or AirPlay on iPad and iPhone), the display never dims or sleeps, also during a break. Turn on **Settings ▸ General ▸ Keep display awake** to keep it awake the rest of the time too, while SlidePilot is open. On iPad and iPhone this applies while SlidePilot is in the foreground.

## When the PDF changes

When the PDF changes on disk, for example because you recompiled it with LaTeX, SlidePilot reloads it at once and stays on the current slide. Notes, drawings and a playing video stay where they are.
