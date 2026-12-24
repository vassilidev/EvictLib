# EvictLib on the App Store

Everything App Store Connect asks for, ready to paste. Previews: `screenshots/` (1320 × 2868, rebuilt with `store.py` from the app screens in `raw/`; the simulator needs Mac-made fingerprints for Duplicates and Bursts, see EvictLib-tools). App Store Connect's main iPhone slot now takes 6.3" (1206 × 2622): resize with `sips -z 2622 1206`. Share image: `og.html` → `docs/og.png`.

## App information

| Field | Value |
| --- | --- |
| Name | EvictLib |
| Subtitle | Free Up Photo & Video Space |
| Bundle ID | com.vassilidev.evictlib |
| SKU | evictlib |
| Primary language | English (U.S.) |
| Primary category | Photo & Video |
| Secondary category | Utilities |
| Content rights | No third-party content |
| Age rating | 4+ (every answer: None / No) |
| Price | Free, 174 countries and regions (China mainland removed: it needs a Security Assessment and an AIGC declaration) |
| Copyright | 2026 Vassili Joffroy |
| Support URL | https://evictlib.com/support/ |
| Marketing URL | https://evictlib.com/ |
| Privacy Policy URL | https://evictlib.com/privacy/ |
| App Privacy | Data Not Collected |

## Promotional text (170 max, editable any time)

Find the videos and photos that take up the most space and free it in a few taps. No subscription, no daily limit: everything stays on your iPhone.

## Keywords (100 max)

storage,cleanup,duplicates,similar,compress,hevc,heic,swipe,live,screenshots,bursts,large,files

## Description

Your photo library is full, and a handful of long videos are usually the reason. EvictLib finds them in seconds and frees the space in a few taps.

BIGGEST WINS FIRST
Every photo and video is sorted by its real file size, so you start with what frees the most space. Every action shows how much it will save before you tap it.

SWIPE TO SORT
Go through your library one item at a time, largest first. Swipe left to delete, right to keep, up to mark as a favorite. Videos and Live Photos play right on the card, and Undo is always there.

DUPLICATES AND BURSTS
Near-identical copies are grouped: EvictLib keeps the sharpest one and selects the rest, so you only have to confirm. Bursts and series of look-alike shots are laid out side by side, full screen if you like, and you pick what goes. A few "same shot?" questions teach EvictLib what you consider a series.

COMPRESS WITHOUT LOSING THE MEMORY
Turn heavy videos into HEVC and photos into HEIC, or keep only the still of a Live Photo. The new version keeps the date, location, favorite, albums and metadata of the original.

MORE WAYS TO FREE SPACE
Screen recordings, screenshots, photos of receipts and documents, blurry and dark shots: each list shows what it would free.

PLAY TO SORT
• Daily 10: a few items a day, one swipe each.
• On This Day: look back at what you shot years ago and keep only what matters.
• 60-Second Sprint: how much space can you free in a minute?
• This or That: two look-alikes, tap the one to keep.

GENTLE REMINDERS
Get a reminder every day, week or two weeks, or when new photos pile up. Reminders stay on your iPhone.

SAFE BY DESIGN
• Favorites and album items are protected by default.
• iOS asks you to confirm every deletion.
• Deleted items stay in Recently Deleted for 30 days.

PRIVATE
Everything happens on your iPhone. No account, no server, no upload, no tracking.

## App Review notes

No account or sign-in. EvictLib works on the photo library: it reads sizes, groups duplicates and look-alike series on the device and, only when the user taps an action, deletes, compresses or converts items through PhotoKit. Every deletion is confirmed by the iOS system dialog and goes to Recently Deleted. With limited photo access, the app works on the selected items. Reminders are local notifications.

## Screenshot captions

1. See what fills your iPhone · Measured on your iPhone. Nothing is uploaded.
2. Biggest files first · Pick a few videos, free gigabytes.
3. Swipe to sort · Left to delete, right to keep. Largest first.
4. Keep the best shot · Near-identical copies grouped, extras pre-selected.
5. Shrink, don't delete · Same memories, a fraction of the space.
6. Clean up while you play · Daily 10, On This Day, a 60-second sprint.
7. This or That · Two look-alikes. Tap the one to keep.
8. A nudge when it's time · Weekly, or when new photos pile up.

## TestFlight

Internal group « Vassili », automatic distribution of every uploaded build.

## Submissions

| Version | Build | Sent | Status |
| --- | --- | --- | --- |
| 1.0 | 1 | 2026-12-20 | 2.1 Information Needed (screen recording + questions) |
| 1.0 | 2 | 2026-12-21 | Replaced by build 3 before review: onboarding added, answers in `review-reply.md`, recording attached |
| 1.0 | 3 | 2026-12-21 | Replaced by build 4 before review: Duplicates split from Bursts (series of look-alikes, nothing pre-selected, full-screen viewer), "same shot?" calibration |
| 1.0 | 4 | 2026-12-25 | Waiting for Review: offline and iCloud-only items, capture date kept inside converted files, Delete Both, marked items offered when leaving a game, safer deletions |
