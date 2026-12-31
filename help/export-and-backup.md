# Export, backup and restore

[Cicero Help](README.md) › Export, backup and restore

## Export fonts

Export copies font files into a folder or a ZIP archive, for sending them to someone or to a printer.

### Export the fonts you choose

1. Select the families in the browser.
2. Choose **File → Export Fonts** (⇧⌘E), or right-click them and choose **Export Fonts**
3. Pick a place and a name. Next to **Format**, choose **Folder** or **ZIP Archive**.
4. Click **Export**. Cicero shows the result in the Finder.

With no family selected, **File → Export Fonts** exports every family in the browser: everything the sidebar item and search show.

### Export a folder, location or other sidebar item

Right-click a folder, smart folder, tag, location, foundry, classification or set under Coverage in the sidebar and choose **Export Fonts**. The export is named after it.

For **All Fonts**, **Active**, **Inactive**, **Temporary**, **Recents** or **System Fonts**, select the item, make sure no family is selected, and choose **File → Export Fonts**

### What’s in an export

- A folder for each family, with its files. When you export one family, its files go straight into the folder.
- When you export a folder that has folders inside it, they come along as folders too. A family in two of them is in both. When you export several folders at once, each gets its own folder.
- Each file once, even when it holds several styles or families. Only the file each style is using, not its other copies.
- No fonts that come with macOS or an app, and no Adobe Fonts. The message afterwards says how many were left out.

If the place you pick already has something with that name and you choose to replace it, Cicero moves the old one to the Trash once the export is complete; if the export fails or you cancel, the old one stays. On a drive without a Trash, like many network drives, an old ZIP archive is deleted for good, and a folder with anything in it isn’t replaced. It never writes over files, and it won’t replace a folder that holds fonts Cicero uses, like your Fonts folder or one of your locations: choose another name or place.

Before you send fonts to someone, check that their licenses allow it.

## Back up your library

A backup is one `.cicerobackup` file with everything you set up in Cicero, and your font files if you like. Use it to keep your setup safe, or to move it to another Mac.

1. Choose **File → Back Up Library**, or click **Back Up** next to **Library**, under **Maintenance** in **Preferences → General**.
2. **Include font files**, checked at first, puts your fonts in the backup too; uncheck it for a backup of your setup alone. Cicero shows how many files that is and how much space they take, like “3,812 files, 2.4 GB”.
3. Click **Back Up**, pick a place, and click **Back Up**. The name is like “Cicero Backup 2026-10-13” at first.

If you replace an older backup, it goes to the Trash once the new one is complete. On a drive without a Trash, like many network drives, it’s deleted for good. To keep it, give the new backup another name.

A bar shows how it’s going, and **Cancel** stops it. When it’s done, Cicero shows the file in the Finder.

### What a backup holds

- your folders (with the apps of app folders), smart folders and coverage sets
- your tags, their colors, and which families have them
- your ratings and notes, and how many times each family was activated and when last
- your locations, with their apps, and what you chose next to **When you add a location**
- the font files you added one at a time, as **Added Fonts**
- foundry and classification names you changed, classifications of your own, and the families you moved to another foundry or classification
- the sidebar: what’s hidden, the order, and which sections are open
- the settings for adding and activating fonts, like **When you add font files** and **Default activation**, and for showing system fonts, fonts from Creative Cloud and fonts installed for proofing in Adobe apps
- which fonts Cicero turned on, and how
- with **Include font files**: every font file in your library, other copies included, except the ones that come with macOS or an app, and Adobe Fonts

A backup doesn’t hold settings that belong to one Mac: the appearance, **Classify fonts automatically**, **Open at login**, **Dock and menu bar**, the update setting, **Share usage statistics**, the preview options and the list’s columns.

## Restore a backup

1. Choose **File → Restore Library**, or click **Restore** next to **Library**, under **Maintenance** in **Preferences → General**.
2. Choose a `.cicerobackup` file.
3. Cicero asks “Restore the Backup from” and the date it was made. Choose what to restore:
   - **Folders, locations and settings** says what’s in the backup, like “4 folders, 2 smart folders, 7 tags, 3 locations and 1 coverage set”. **Replace this Mac’s setup**, which is chosen at first, uses the backup’s instead of what you have, and turns off sync on this Mac. Choose **Merge with this Mac’s setup** to add the backup to what you have (see [Merge two Macs](#merge-two-macs)). Cicero saves your current setup first, in `~/Library/Application Support/Cicero/Backups`.
   - **Font files**, when the backup has them, puts each font back where it was, unless a file is already there. Fonts that were in [Cicero’s Library](activating.md#ciceros-library) go into the backup’s library when you replace this Mac’s setup. If that library is in a cloud folder, like iCloud Drive, and Cicero can’t tell whether your Macs share that folder, it puts missing fonts in **~/Cicero/Restored**. This can happen while the folder is still downloading. When you merge, or restore only the font files, they go into this Mac’s. If your Macs share that library, Cicero asks first: **Share** puts the fonts there, **Keep on This Mac** puts them in **~/Cicero/Restored**.
4. Click **Restore**, or **Merge**. You can click **Cancel** until Cicero starts to change your setup, and sync stays on then. Font files it has copied by then stay.

When it’s done, a message says what came back, like “Restored 4 folders and 3,790 font files; 22 were already there”.

### Merge two Macs

To bring the setups of two Macs together, back up the first, then restore that backup on the second and choose **Merge with this Mac’s setup**. Then back up the second and merge it on the first the same way.

- Folders, smart folders, tags, ratings, notes, coverage sets, and foundry and classification names this Mac doesn’t have are added. A folder both Macs have gets the fonts of both.
- Two folders are the same when one came from the other in a backup, or when they have the same name in the same place.
- Where both differ, like a rating or a note, this Mac’s version stays.
- Something you deleted on this Mac comes back when the backup still has it.
- Settings, the sidebar and the fonts that are active stay as they are on this Mac. Only font files the merge puts back are turned on, when they were on in the backup.
- Locations and added fonts come over only when this Mac has them in the same place.

Merging the same backup again adds nothing new. To keep two Macs the same all the time, use [Sync across Macs](activating.md#sync-across-macs) instead.

### How fonts go back

- Nothing is written over. A file that’s already in its place stays as it is.
- Cicero puts only font files back, and only into font folders. Folders that are missing are made.
- Paths in your home folder move with you, so a backup works on another Mac or under another user name.
- A file that can’t go back where it was, for example because the folder belongs to an app that isn’t installed, like `/Applications/Adobe InDesign 2025/Fonts`, goes into **~/Cicero/Restored**, under the same path. Cicero adds that folder to your library as a location.
- Font files you added one at a time aren’t in a font folder, so when they aren’t in their place already, they go into **~/Cicero/Restored** too.
- Fonts that were used where they are get turned on again. One that a cloud service keeps online only goes on when you download it. Copies Cicero installed count again when both the copy and the original are back. Fonts that were on only temporarily stay off.

### Going back to an earlier version of Cicero

Some changes in a later version, such as setting **Default activation** to **Temporary**, save your library in a newer format. Cicero 0.14.0 can open that library, but can’t change it. So a later version keeps one copy of your earlier setup, made before it first turns a font on or off or first saves the library in a newer format, whichever comes first. The copy is in `~/Library/Application Support/Cicero/Backups`, with a name that starts with “Before Update”. That’s a setup file (`.json`), not a backup, so **Restore Library** can’t open it.
