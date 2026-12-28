# App Store metadata

App Store Connect is the source of the listing texts (subtitle, keywords, promotional text, description, What's New, notes for App Review) in English, German, French, Spanish (Spain), Portuguese (Brazil), Japanese and Italian; they are not copied here, so they are kept in one place. This file holds the rules for those texts and the reasons behind the record's settings and answers.

Rules for the texts:
- The App Store version and its listing do not mention the free Mac download (ADR 0011, 0020).
- No other company's trademarks (e.g. Keynote, PowerPoint) in the name, subtitle or keywords.
- The in-app purchase is named, so nobody downloads the app expecting unlimited presenting for free (App Review Guideline 3.1.1, 2.3.2). The description states the trial length; change it there when the trial changes (PRO-01).
- When a release adds a user-visible feature, add it to the description in all listing languages. Keep one short line per feature, grouped under the existing headings.
- What's New names only what changed for the user in that release.

## Record-wide settings

| Field | Value |
|---|---|
| Name | SlidePilot |
| Primary category | Productivity |
| Secondary category | Education |
| Price | Free, in every storefront (ADR 0020) |
| In-app purchase | SlidePilot Pro, non-consumable, 7.99 EUR, Family Sharing on (see `docs/release.md`) |
| Age rating | Every question "None" / "No" → 4+ |
| Copyright | `2026` followed by the copyright holder named in `LICENSE` |
| Support URL, marketing URL | The product website |
| Privacy policy URL | https://github.com/SlidePilot/SlidePilot-Universal/blob/main/docs/privacy-policy.md ([text](privacy-policy.md)) |

## App privacy (App Store Connect ▸ App Privacy)

- **Data collection:** "No, we do not collect data from this app." Result: **Data Not Collected**.
- Why this is correct: the app has no server, no analytics, no crash reporting of its own and no third-party SDKs. PDFs stay where the user keeps them; notes, drawings and settings are stored on the device (app container, ADR 0012). The remote connects two devices on the local network directly; nothing passes through a server of the developer (ADR 0017). Purchases are handled by the App Store; the app only reads its own entitlement. `PrivacyInfo.xcprivacy` declares no tracking and no collected data.
- **iCloud sync (2.3 and later, ADR 0025):** the answer stays **Data Not Collected**. With sync on, notes, drawings, per-document settings and a fingerprint of each PDF (file name, folder names inside iCloud Drive, title, page count, content hashes, dates) are stored in the user's private CloudKit database. Apple counts data as collected when it leaves the device in a way that the developer or its partners can access; the developer cannot read a private database, and nothing reaches a server of the developer. No new data type needs to be declared. Check that the privacy policy URL shows the iCloud section (it points to `main`) before 2.3 is released.
- Crash reports and usage data that users share with developers through Apple are collected by Apple, not by the app, and do not need to be declared.

## Accessibility Nutrition Labels

From the [accessibility audit](accessibility-audit.md), for macOS and iOS (iPad and iPhone). Declare a feature only after the audit's manual checks 1–3 passed on real devices.

| Feature | Mac | iPad, iPhone |
|---|---|---|
| VoiceOver | Yes | Yes |
| Voice Control | Yes | Yes |
| Larger Text | – (the Mac has no system text size) | Yes |
| Dark Interface | Yes | Yes |
| Differentiate Without Color Alone | Yes | Yes |
| Sufficient Contrast | Yes | Yes |
| Reduced Motion | Yes | Yes |
| Captions | Not applicable (the app plays only the presenter's own videos) | Not applicable |
| Audio Descriptions | Not applicable | Not applicable |

## Export compliance

`ITSAppUsesNonExemptEncryption = NO`; no export documentation. Reasoning in [`release.md`](release.md#what-each-build-contains) ("Export compliance").

## App Review information

**Sign-in:** not required (no account).

**Notes for App Review** (English only) explain how to reach each limited feature: the audience output (external display or AirPlay; on the Mac, Presentation ▸ Start Presentation), the 5-minute trial with its banner and purchase offer, Settings ▸ SlidePilot Pro with Restore Purchases, and remote control between two devices with the 6-digit code. Update them when one of these paths or the trial length changes.

## Screenshots

Made from the fixtures only, in each language, light mode. The images are rendered from versioned captions, background and layouts and are not committed; see [`store-screenshots.md`](store-screenshots.md). Required sets (App Store Connect screenshot specifications, checked 2026-11-25; up to 10 per size and language, PNG or JPEG without alpha):

| Device | Size (pixels) | Required |
|---|---|---|
| Mac | 2880 × 1800 (16:10) | Yes |
| iPad 13-inch | 2064 × 2752 or 2752 × 2064 | Yes |
| iPhone 6.9-inch | 1320 × 2868 or 2868 × 1320 | Yes (6.5-inch then not needed) |
| iPhone Duo outer display | 1398 × 2034 or 2034 × 1398 | Optional; required from April 2027 for builds with the iOS 27.1 SDK |
| iPhone Duo inner display | 2007 × 2853 or 2853 × 2007 | Optional; earns the iPhone Duo badge |
