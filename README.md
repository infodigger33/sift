<img src="docs/images/icon.png" width="96" alt="Sift app icon">

# Sift

Sift finds the clutter in an Apple Photos library: duplicates, screenshots, and the dark, blurry and accidental shots nobody meant to take. You review what it finds, then delete it all in one go. It runs on Mac and iPhone.

![Four iPhone screens: the overview, a duplicate pair saved an hour apart, a series of similar shots with the best one picked, and accidental shots](docs/images/iphone-screens.png)

*Screenshots are from the iPhone app. The pictures in them were drawn for testing, they aren't real photos.*

## Why I made it

I imported my Google Photos into Apple Photos and ended up with a lot of duplicates that Apple's own duplicate finder missed. Some had been compressed again or saved in a different format, and some came in with the wrong time zone, so two copies of the same photo could be hours apart.

## What it does

- **Finds copies that don't match exactly.** Resized, re-compressed, rotated and re-dated copies still count, and so do videos.
- **Picks the original.** It looks at resolution, format, location, date and file name, then explains its choice. You can always pick a different one.
- **Quick Sift** goes through one group at a time: keep the best, pick another, or skip. On the Mac it all works from the keyboard too.
- **Compares two copies on top of each other**, with a line you drag and zoom that moves both. Videos play in step.
- **Groups similar shots** and suggests the best of a series, based on faces, open eyes, sharpness and light.
- **Finds accidental photos**, with a slider for how strict to be.
- **Keeps screenshots, receipts and documents** in their own lists.
- **Stays in step on Mac and iPhone.** What you mark, keep or hide on one shows up on the other.

## Safe and private

- Everything is analyzed on your own device. Your photos never leave it.
- Syncing between Mac and iPhone is off until you turn it on. It shares only your choices, through a small file in your own iCloud Drive, and never deletes anything.
- Nothing is deleted until you review it and confirm. Deleted photos go to Recently Deleted in Photos, where you can get them back for 30 days.

## How it works

Finding a match happens in steps. A quick fingerprint of each picture narrows down what could be a copy, then each pair is checked on shape, brightness, detail and Apple's Vision framework. Close calls get compared up close, block by block. That last step is what keeps two screenshots of the same app a minute apart from being called duplicates.

It's written in Swift and SwiftUI, and both apps share the same scanning code. There are 83 automated tests for the matching and scoring. The details are in [How Sift works](docs/how-it-works.md).

## Try it

You need a Mac with macOS 27 and Xcode. Download the project, then double-click **Build and Open.command**. macOS will ask for access to your photos the first time.

For the iPhone app, see the [build notes](docs/how-it-works.md#iphone-app).

## How it was built

I built Sift with [Claude Code](https://claude.com/claude-code). I came up with what it should do, tested it on my own library, and reported what was wrong or looked off. Claude wrote the code.
