# Conflicts

[Cicero Help](README.md) › Conflicts

Click **Conflicts** in the sidebar to see what Cicero found wrong with your fonts. When there’s nothing to fix, it says “No Conflicts”.

Conflicts are in groups. Each group starts with a short explanation, then a table of its files, with buttons to fix them. The list updates automatically, including for changes made outside Cicero.

Type in the search field to show only the conflicts whose family name, file name or folder has what you type.

## How files are shown

- Each file has its own row. In Extra Copies, each family has a heading over its files.
- To move files to the Trash, select them with the checkbox next to their names. The bar at the bottom says how many files will go, and **Move to Trash** asks first. You can put the files back from the Trash. For files on a network drive without a Trash, see [Remove fonts from your Mac](activating.md#remove-fonts-from-your-mac).
- Right-click a file and choose **Reveal in Finder** to see it in the Finder.
- Drag the line to the left of a column header to widen a column across every group, and hold the pointer over cut-off text to read all of it.

Cicero never moves files that come with macOS or an app to the Trash, and never lets you select the last copy of a style. One exception: when the only other copy is from [Adobe Fonts](activating.md#adobe-fonts), you can select yours. Cicero warns you first, because Creative Cloud can remove its copy at any time.

## Different Versions

With [Sync across Macs](activating.md#sync-across-macs) on, conflicts in the shared library come first, marked **Sync**. The others are marked **This Mac**.

Your Macs brought different versions of a font into the shared library. Until you choose one, each Mac keeps its own. **From** says which Mac a version came from, and a green **Newest** tag marks the newest.

- Click **Use** next to the version you want on all your Macs.
- **Use Newest for All** picks the newest version for every font in the group whose versions can be compared.
- **Keep Both**, where offered, leaves both versions in the library.

### Waiting to Update

Another Mac has a new version, but an open app here may be using the font. It updates when you close the app. Click **Update** to update it right away (text in open documents can move). If an update failed, close the apps shown and click **Retry**.

### Unused Versions

Versions you didn’t choose stay in the shared library until you click **Move All to Trash**, which removes them on all your Macs. To switch to one after all, click **Use** next to it. **Move All to Trash** shows while the search field is empty and is dimmed until your choice finishes uploading.

## Extra Copies

The same font is in more than one file. When more than one copy is active, macOS uses only one, so apps may get an older version.

Extra copies are grouped in this order:

1. **Active in more than one file.** Extra copies start selected, keeping the highest version.
2. **Identical inactive copies in the same place** (for example, twice in one client’s folder). Extra copies start selected, keeping the file Cicero installed a copy from, or else the highest version.
3. **A copy in a location alongside an unrelated copy** in your Fonts folder, Cicero’s Library or macOS. These start unselected so you can choose which copy to trash.

Good to know:

- **Deselect All** clears every checkbox, and **Select Extra Copies** restores the default selection.
- Each style always keeps at least one copy: selecting the copy that would stay deselects another.
- A green **Newest** tag marks the highest version when older copies are present.
- A copy from [Adobe Fonts](activating.md#adobe-fonts) can’t be selected; click **Manage in Adobe Fonts** or **Manage in Creative Cloud** to turn it off there. If you select your own copy instead, Cicero warns you before trashing it.

Copies in separate places, like one in `Clients/Acme` and another in `Clients/Globex`, aren’t extra copies. Switch between them with [Use Copy from](activating.md#use-another-copy-of-a-font).

## Missing Files

Cicero remembers these files or families, but they can’t be found. They may have been moved or deleted.

- **A font installed from its own folder** (“Installed from its own folder, now missing”): its file moved or was deleted, so the font no longer works. If you moved it on purpose, add its new folder as a location and activate it again. **Forget** tells macOS to stop looking for it, and clears Cicero’s record of it. A file on a disk that isn’t connected, or in one of your locations that can’t be found, is under [Unavailable Fonts](#unavailable-fonts) instead.
- **A copy Cicero installed** (“Copy missing from ~/Library/Fonts” or “Copy missing from Cicero’s Library”): the copy is gone from your Fonts folder or Cicero’s Library. **Forget** clears Cicero’s record of it.
- **A family in one of your folders whose fonts are missing** (“Listed in “Favs”, now missing”): **Forget Family** takes the whole family out of the folder. Families that are only away for now, on a disk that isn’t connected or online only in a cloud folder, aren’t listed.

With more than one missing item, **Forget All** at the top forgets them all at once, families missing from folders too.

## Damaged or Unreadable Files

Cicero couldn’t read these files. They may be damaged or not valid font files. Select any you want to move to the Trash. None are selected at first.

## Fonts Without a Name

These font files have no name inside, only a period for example, so macOS hides them and apps can’t use them. That’s why they aren’t in your library. They’re often early or trial versions, and a newer version from the foundry may have a name. Select any you want to move to the Trash. None are selected at first.

## Unavailable Fonts

These fonts are installed from their own folder on a disk or location that isn’t available now, so they’re inactive. A disk that isn’t connected says “Disk “Server” isn’t connected”. A location that can’t be found or read says ““Client Fonts” can’t be found” or “No access to “Client Fonts””.

Connect the disk, or make the location available again, and the fonts work again. If it’s gone for good, **Forget** tells macOS to stop looking for the font and clears Cicero’s record of it.

Fonts used from a disk that is connected aren’t listed: they work as long as the disk stays connected.

## Shared Style Names

A minor note, at the bottom. It doesn’t count toward the number of conflicts at the top of the window.

Every font has its own main PostScript name, but variable fonts also give each named style a PostScript name, and some use just “Bold” or “Light”. When active fonts share one of these names, macOS assigns it to only one of them, and a document set in the other may open in the wrong font.

Each heading lists the families that share names and which names they share, with one row per file under it. A blue **Preferred** tag marks a file that macOS gives all of its shared names to; hold the pointer over it to see them. A file that gets only some of them says which, like “Preferred for Light Oblique and Bold Oblique”.

Usually there’s nothing to do. If a document opens in the wrong font, **Deactivate** the font you don’t need, or get an updated version of it.
