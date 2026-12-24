# Reply to App Review (Guideline 2.1, Information Needed, 1.0)

Also pasted in App Review Information › Notes.

---

Hello,

Thank you for the review. Here is the information requested; it is also in the App Review notes for future submissions.

1. Screen recording
Attached (EvictLib-review.mp4). Recorded on an iPhone 18 Pro running iOS 27.2.1, starting at app launch: the two welcome screens, the storage summary and recommendations, Largest Items with the iOS deletion confirmation (declined, so nothing is deleted), Similar Photos, Compress and the Swipe tab. Photo access had already been granted on this iPhone, so the iOS permission prompt does not appear; on a first install it appears right after the second welcome screen.
Since this recording (build 2), build 3 splits Similar Photos in two: Duplicates (near-identical copies, extras pre-selected, the best one kept) and Bursts (native bursts and series of look-alike shots, nothing pre-selected, with a full-screen viewer to pick what goes). Build 4 fixes behavior without a network connection and with iCloud-only photos, keeps the original capture date in converted files, adds Delete Both to This or That, and offers to delete the marked items when leaving a game early.

2. Purpose and target audience
EvictLib is for iPhone owners whose photo library fills their iPhone or iCloud storage. It finds what takes the most space (long videos, near-duplicate photos and bursts, Live Photos, screen recordings, screenshots, photos of documents, blurry or dark shots) and lets the user delete, compress or keep them in a few taps. Everything is analyzed on the device. The value: users get gigabytes back without buying more storage and without sending their photos anywhere.

3. Setup and main features
No account, no login, no sample files. The app works with the photo library of the device; results are most visible with a library that contains a few videos and several similar photos of the same scene.
- First launch: two short welcome screens, then the iOS photo library prompt. With full access the app works on the whole library; with a selection it works on the selected items and offers to add more.
- Clean tab: storage summary and recommendations (Largest Items, Duplicates, Bursts, Live Photos, Compress, Screen Recordings, Screenshots, From Apps, Documents & Receipts, Blurry & Dark). Select items, then Delete (iOS asks for confirmation and the items stay in Recently Deleted for 30 days) or Compress (a smaller HEVC or HEIC copy replaces the original and keeps its date, location, favorite and albums).
- Swipe tab: one item at a time, largest first. Swipe left to delete, right to keep, up to add to Favorites. Undo is always available.
- Play tab: four optional mini-games built on the same sorting: Daily 10, On This Day, 60-Second Sprint, This or That.
- Bell button: optional local reminders (every day, week or two weeks, or when many new photos arrive). Clock button: history of past cleanups.

4. External services
None. No server, no account, no analytics, no advertising, no third-party SDK and no AI service. The app only uses Apple frameworks on the device: PhotoKit, Vision (on-device image comparison), AVFoundation (compression), UserNotifications and BackgroundTasks (local reminders). When an original is only in iCloud Photos, PhotoKit downloads it through the user's own iCloud account so it can be compressed.

5. Regional differences
None. The app works the same in every region where it is available. The interface is in English.

6. Regulated industry or protected material
Not applicable. The app only handles the user's own photos, on the user's device.

7. In-App Purchase
None. The app is free, with no purchases, subscriptions or ads.

Best regards,
Vassili Joffroy
