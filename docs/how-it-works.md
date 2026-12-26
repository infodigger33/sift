# How Sift works

Technical notes: how each kind of photo is found, how to build the apps, and how to test them. For an overview, see the [README](../README.md).

## How each section is found

| Section | What's in it | How it's detected |
| --- | --- | --- |
| **Duplicates** | The same picture saved more than once, including re-compressed, resized or re-dated copies (e.g. a Google Photos import). | Perceptual hashes find candidates. Each pair must then match on shape, brightness, detail level, a 32×32 pixel comparison and Apple's Vision feature print. Close calls are then compared up close (1,024 px, block by block): real copies differ nowhere, while look-alike screenshots (the same song a minute later) always differ somewhere. Copies saved sideways or upside down are found too. Dates are not required to match: copies whose clock is off by whole hours (wrong time zone on import) still match, and get a "time zone" label. |
| **Duplicate Videos** | The same video saved more than once (e.g. an MP4 copy from Google Photos next to the iPhone's MOV). | Same length and a matching frame, or the same file name, length and capture moment. Space plays a video in the large preview. |
| **Similar Shots** | Series of nearly the same shot. | Taken within 2 minutes of each other and close in Vision feature print. Sift compares faces, open eyes, sharpness, light and Apple's rating within the series and suggests the best one, or up to five when a longer series holds different good moments. |
| **Accidental Shots** | Floors, pockets, fingers, smeared frames. | Blur, brightness, detail and Apple's rating together, and only when there is no face and nothing that stands out as a subject. |
| **Dark & Black** | Pocket shots and covered-lens frames. | Brightness statistics, cancelled out when Apple's model rates the photo as a normal picture (low-key portraits and concerts are not flagged). |
| **Blurry** | Out-of-focus and shaky shots. | How far edges are smeared in the sharpest part of the photo (a sharp subject on a blurred background is fine), with the same Apple-rating check. |
| **Blank & Washed Out** | Walls, ceilings, fingers, blown-out white frames. | Flatness and edge density. |
| **Low Quality** | Photos Apple's on-device model rates as poor. | `VNCalculateImageAestheticsScoresRequest`. |
| **Screenshots** | All screenshots, by month. | Photos' screenshot tag, plus filename and PNG-at-phone-shape for imports that lost the tag. |
| **Receipts & Documents** | Receipts, documents, whiteboards, labels. | Apple's "utility" image flag. |

Each accidental-photo section has a **Sensitivity** slider that updates the list instantly, and photos are sorted with the most obvious first.

## How the copy to keep is chosen

In every duplicate group Sift outlines one copy in green and says why. By default it keeps **the original**: a copy you made a favorite or edited, then the higher resolution, a Live Photo, the iPhone's own format (HEIC photos, MOV videos), a location, a date more than a day earlier (copies often get their import date) and a normal file name. A clearly bigger file (over 5%) or the copy saved first only break ties. Each photo shows tags: green ones are signs of the original.

To keep a different copy, hover it and click **Keep This** (or right-click → Keep This One Instead). Sift remembers your choice. You can also switch the rule to "largest" or "earliest date" on the Duplicates page or in Settings.

Every list can be sorted newest, oldest, largest or smallest first.

## Reviewing and deleting

- **Click** a photo to mark it for deletion (red). Click again to unmark.
- **Hold the mouse button down** on a photo to see it larger until you let go. Videos and Live Photos play, without sound. Holding never marks a photo; a quick click does.
- Hover and click ⤢, or press **Space**, for a large preview. In the preview, use ← → to move, **D** to mark, **⌫** to mark and move on, and **Esc** to close. For Live Photos, click **LIVE**, press **L**, or hold the mouse button down on the photo to play it with sound.
- **Mark All Except Best** (duplicates) and **Mark All** (other sections) mark in bulk. Favorites are never bulk-marked while *Protect favorites* is on.
- Everything marked collects in **Marked for Deletion**, which keeps its contents across relaunches.
- **Delete…** sends the photos to Photos' *Recently Deleted* (recoverable for 30 days). macOS asks you to confirm once more. Or use **Add to Album Instead** to put them in an album named "Sift – Review for Deletion" and delete them in Photos yourself.
- Use **Not Junk** or **Not Duplicates** (right-click, or the ⋯ menu on a group) to hide a false match permanently.

## Speed

The first scan is limited by the Mac's Neural Engine: about 130 items a second on an M1 Max, so roughly 10 minutes for 83,000. Screenshots and videos skip Apple's quality rating, which they don't need. A scan with nothing new takes a few seconds. Results are cached in
`~/Library/Application Support/Sift/analysis.sqlite`, so later scans only look at new or edited photos.
Stopping a scan is safe: the next scan continues where it left off. Sift only requests small (~512 px) previews from Photos,
never full originals, so iCloud libraries with *Optimize Mac Storage* don't download your whole library.

## Building the Mac app

Double-click **Build and Open.command**, or run `bash build.sh`. Either one installs Sift in Applications (quit Sift first if it's open).
It needs Xcode (installed) and macOS 27. The first time, allow access to Photos.

build.sh signs with your Apple Development certificate when one is installed, so macOS keeps Sift's Photos access across rebuilds. Without one it falls back to an ad-hoc signature, and macOS asks for Photos access again after each rebuild.

## iPhone app

`iOS/Sift.xcodeproj` builds Sift for iPhone. It uses the same scanning and duplicate code as the Mac app
(`Sources/SiftCore` plus the shared model in `Sources/Sift/Shared`); only the screens in `iOS/App` are iPhone-specific.

- Open the project in Xcode, choose the **Sift iPhone** scheme and your iPhone, and press Run. Or from Terminal:
  `xcodebuild -project iOS/Sift.xcodeproj -scheme "Sift iPhone" -configuration Release -destination 'id=<iPhone UDID>' -derivedDataPath iOS/build/DerivedData.noindex -allowProvisioningUpdates build`
  then `xcrun devicectl device install app --device <UDID> iOS/build/DerivedData.noindex/Build/Products/Release-iphoneos/Sift.app`.
- Pick your own team under Signing & Capabilities. With a free Apple account the app stops opening after 7 days, so rebuild and reinstall it.
- Sharing results: on the Mac choose Library › Export Results for iPhone, AirDrop the file to the phone, then
  Settings › Import Results from Mac in the phone app. With the phone plugged in, this does the same:
  ```
  open -n -g /Applications/Sift.app --args --export-results "/path/Sift Results.sqlite"   # quits when done
  xcrun devicectl device copy to --device <UDID> --domain-type appDataContainer \
    --domain-identifier app.sift.photocleaner.phone --source "/path/Sift Results.sqlite" \
    --destination "Library/Application Support/Sift/Sift Results.sqlite"
  ```
  The phone imports that file the next time it opens, then deletes it. Photos are matched through iCloud Photos
  IDs, and a result is only used if the photo's size, dates, edit state and length are the same on both devices.
  Photos not in iCloud Photos are scanned on the phone as usual.

## Syncing choices

Turn it on in Sift's settings on the Mac, then choose the folder it made (iCloud Drive › Sift) in Settings on the iPhone.
This works without a paid developer account, which Apple's own app syncing needs.

- Each device writes one file, `Choices from … .json`, with only its own choices, and reads the others'. Two devices never
  write to the same file. It holds marks, kept copies, "Not duplicates" and "Not junk", when each was chosen, and the names
  iCloud Photos uses for the photos. No pictures, file names or places.
- For each photo or group the latest choice counts (`ChoiceBook.swift`). A tie is never marked.
- Photos are matched only by iCloud's own record, never by what they look like, so a choice can't land on another copy.
- If one device marked one copy and another device the other, Sift unmarks the best one, so a group is never lost that way.
- Nothing changes while Sift asks whether to delete, and only the photos you were asked about are deleted.
- `SIFT_SYNC_FOLDER=/folder` together with `SIFT_DEMO` shares choices through that folder, for testing.

## Project layout and testing

- `Sources/SiftCore`: image analysis, junk scoring and grouping. It has no Photos dependency, so it can be tested.
- `Sources/Sift`: the SwiftUI app (PhotoKit, SQLite cache, views).
- `Sources/sift-probe`: `swift run sift-probe analyze <folder>` prints metrics, scores and duplicate groups for image files. `sift-probe variants <image> <outdir>` writes blurred, dark and re-encoded test copies of an image.
- `swift test` runs the core tests (83).
- `bash build.sh --no-install` leaves a copy in `build/test.noindex` instead of replacing the one in Applications.
- `SIFT_HIDE_PHOTOS=1` shows every picture as colour blocks, for checking the layout without showing anyone's photos.
  In this mode Sift is read-only: marks and settings aren't saved, and nothing can be deleted.
  `SIFT_OPEN=videos` (or `similar`, `blurry`, `live`, `dark`) opens the large preview at launch.
- `SIFT_MEASURE="request.json|answer.json"` runs read-only measurements and quits (see `DeveloperTools.swift`).
