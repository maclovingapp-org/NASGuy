# Changelog

## 4.0.1 — 2026-12-24

- Your password and sign-in are only ever sent to the NAS address you entered, even if the server redirects. If your NAS redirects to another name, enter that address.
- After you change your password on the NAS, NAS Guy asks for the new one once, so it no longer risks getting blocked.
- Downloads with names that differ only in capitals no longer overwrite each other.
- An error from the NAS is never saved as if it were your file.
- Folders with thousands of files and long transfer lists are much faster.

## 4.0.0 — 2026-12-19

- Files now works like a Finder window: resizable columns, folders that open in place, and several ways to select items.
- Drag items onto a folder to move them, or hold Option to copy. You can undo moves and renames.
- New for files: Duplicate, Compress, Extract, New Folder with Selection, folder sizes, Go to Folder, and favorites in the sidebar.
- Downloads has a sortable table, and you can set speed limits, the schedule and the folder each task saves to.
- System shows live charts for CPU, memory, network and disk activity.
- A simpler look in light or dark. The 3.0.0 notes said there was a dark look, but it arrives with this version.

## 3.0.0 — 2026-12-19

- A new look on every screen: a soft blue-to-peach background, white cards, and new file and folder icons.
- Files and Downloads have checkboxes on each row, plus one at the top to select everything.
- The download and upload meters are simpler gauges that are easier to read at a glance.
- System shows CPU and memory as two rings next to your free space.
- Settings has a search field that takes you to the option you need.

## 2.9.0 — 2026-11-16

- Double-click a torrent to open it in its own window: every file (choose which to download and their priority), trackers, peers, pieces, the magnet link and info hash, and per-torrent speed limits and seeding goals.
- The speed meters update twice a second and their needles move like a real gauge.
- Files has tabs: press Command-T or choose Open in New Tab on a folder.
- Drag items onto a folder to move them (hold Option to copy), drag files in from Finder to upload, or drag items out to Finder to download them.
- Type a name's first letters to jump to it, and the drag-to-select box no longer hides the icons beneath it.

## 2.8.2 — 2026-11-15

- Adding a download (including a .torrent file) no longer fails with "Nothing was added" when the NAS session has expired; NAS Guy signs in again and finishes the action.
- Other actions, like creating folders or renaming, also finish after an expired session instead of asking you to try again.
- Body text now uses Inter, with Inter Tight for titles, and text sizes are consistent across the app.

## 2.8.1 — 2026-11-15

- Spacing is even throughout the app, and page titles line up with the content below them.
- The download details panel has a close button, a smaller task name, and Pause and Remove buttons of equal width.
- Task names in the Downloads list are smaller, so more rows fit.
- The speed meter needles no longer cover the 0 when nothing is moving.

## 2.8.0 — 2026-11-14

- Downloads now shows two speed meters, one for download and one for upload, that stay on screen all the time.
- A summary beside the meters shows how many tasks are downloading, waiting, seeding, paused or failed, plus the overall share ratio.
- The task list has more room: the cards at the top and the speed bar at the bottom are gone.
- New text font (Inter Tight) with lighter titles.

## 2.7.0 — 2026-11-14

- Downloads shows each task's full name, progress, download and upload speed, and time left.
- New Pause All, Resume All and Remove Completed commands in Downloads.
- The speed dial and task cards appear only while something is transferring.
- Cleaner type with clearer headings and easier-to-read gray text, and rounded rectangles in place of pill shapes.
- The sidebar keeps your NAS at the top while the lists scroll, and lists every shared folder.

## 2.6.0 — 2026-11-14

- A new look throughout, closer to a piece of hardware: dot-matrix readouts, monospaced labels and rounded line icons.
- Files: the sort order sits under the folder name, and Enclosing Folder and Refresh are in the + menu.
- Downloads: drop a .torrent file or a link on the sidebar to add it, and see where each download is saved.
- System: the whole overview fits on one screen, with Restart and Shut Down below it.
- NAS Guy now always uses its light appearance.

## 2.5.2 — 2026-11-14

- The sidebar shows the NAS Guy icon next to your NAS.
- Folder icons have softer, rounded corners.
- The main window now keeps one fixed size.

## 2.5.1 — 2026-11-14

- A new app icon.

## 2.5.0 — 2026-11-14

- New icons throughout the app, with square corners and ends that match the NAS Guy look.
- Icons line up better with the text beside them and scale with your text size.
- Numbers and labels now use the same typeface as the rest of the app.

## 2.4.1 — 2026-11-13

- Downloads and torrents can be selected in the list again.
- A roomier layout, halfway between the original spacing and the compact one.
- Esc closes confirmations, and text fields in dialogs are ready to type in when they open.
- VoiceOver reads list rows and certificate details correctly.
- Fixed overlapping panels on the System page and missing download cards in narrow windows.

## 2.4.0 — 2026-11-13

- A more compact layout: tighter rows, smaller controls and less padding throughout, so more fits on screen.
- The System page now fits on one screen instead of growing with the window.

## 2.3.0 — 2026-11-12

- Dialogs, confirmations and alerts now match the rest of NAS Guy instead of using the standard Mac look.
- Toolbar menus, the account switcher and tooltips have a new design, with keyboard support.
- Switches, text fields, progress indicators and empty screens use the NAS Guy look throughout.
- Settings is redesigned, with categories down the side.

## 2.2.1 — 2026-11-12

- Adding a torrent file now works on DSM 7. It used to fail with a message saying the file was larger than 10 MB.

## 2.2.0 — 2026-11-12

- Files and Downloads have new lists, folder and file icons, and a redesigned details panel, in the new fonts.
- Closing the window keeps you connected. Only Quit disconnects, and Window › NAS Guy (⌘0) brings the window back.
- The window opens smaller, and scroll bars are thin and hide when you stop scrolling.
- Text is easier to read, and corners are less rounded throughout.
- Large folders respond faster when you select files.
- The speed strip in Downloads is gone; the speed dial shows the same thing.

## 2.1.0 — 2026-11-12

- A new look throughout: graphite surfaces, black controls and dot-matrix numbers, in light and dark mode.
- Downloads shows your total speed on a dial, with cards to pause or resume your busiest downloads in one click.
- System puts free space, CPU, memory, temperature and disk health on one page, with sidebar links to each part.
- Download filters now sit in the sidebar, and Files shows each folder's name and item count at the top.
- Thumbnails are now the same size as in Finder.
- A short welcome for new users, which you can reopen from Help › Welcome to NAS Guy.

## 2.0.0 — 2026-11-07

- A redesigned window with a translucent frame and one clean content area, using Mac system colors and fonts.
- Files can now be shown as a list or as thumbnails, with Finder icons for your files and folders.
- Drag across thumbnails to select several items at once.
- Selected files get a floating bar with Download, Share, Rename and more.
- Downloads has clearer filter tabs and a roomier list.
- The sidebar now has quick links to shared folders and shows how full your storage is.

## 1.0.2 — 2026-11-06

- New app icon with a Liquid Glass finish.

## 1.0.1 — 2026-11-04

- Now built for Apple silicon Macs.

## 1.0.0 — 2026-11-02

- First release of NAS Guy, a native Mac app for managing your Synology NAS
- Browse, upload, download and organize files on your NAS without opening DSM
- Add, pause and follow Download Station tasks
- Check storage, health and system status at a glance
- Connects directly or through QuickConnect, with two-step sign-in support
