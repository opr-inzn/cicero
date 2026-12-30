# Activating fonts

[Cicero Help](README.md) › Activating fonts

## How activation works

Apps only offer fonts that macOS has turned on, or *activated*. Cicero lists every font in your library, on or off, and turns them on and off for you.

A font counts as activated once macOS says it is. So when the message at the bottom says a font is activated, like “Inter activated”, it’s in every app’s font menu. Most apps show it right away; if one doesn’t, see [An app doesn’t see a font](troubleshooting.md#an-app-doesnt-see-a-font). Microsoft Office needs more; see [Fonts in Microsoft Office](#fonts-in-microsoft-office).

A switch moves the moment you click it and stays there while Cicero works. If something goes wrong, it moves back and a message says what happened. While a switch is moving, clicking it again does nothing.

Turned on or off the wrong fonts? Click **Undo** in the message at the bottom of the window, within a few seconds, and Cicero turns them back.

## Turn a font on

Any of these work:

- Click the family’s switch in the list or grid. With several families selected, clicking the switch of one of them turns them all on.
- Select one or more families and choose **Fonts → Activate** (⌘↩).
- Right-click a family and choose **Activate**. If some of its styles are on already, the item says **Activate Remaining Styles**.
- On a font page, click **Activate**.

To turn on a single style, open the font page and use the style’s switch in **Styles**, or right-click the style and choose **Activate Style**.

Every app lists the fonts that are on in its font menu, so hundreds at once can make apps slower to open. When you turn on more than 100 families at once, Cicero asks first. Check **Don’t ask again** there, or turn off **Ask before activating more than 100 families at once** in **Preferences → General**, to go ahead without asking. App folders and imports never ask.

### Turn on a whole folder

Right-click a folder or smart folder in the sidebar and choose **Activate** to turn on every font in it. **Activate Temporarily** there turns them on until Cicero quits, and **Deactivate** turns them off again. Like any activation, they go on where their files are; see [Copy or use in place](#copy-or-use-in-place).

### Turn on a location’s fonts

Right-click a location in the sidebar and choose **Activate** to turn on every font in it, **Activate Temporarily** to turn them on until Cicero quits, or **Deactivate** to turn them off. They stay where they are, whatever you chose next to **When you add font files**.

To have the fonts of every location you add go on by themselves, choose **Activate Fonts** next to **When you add a location** in **Preferences → Locations**. Fonts you put in a location later then go on by themselves too, and a font you turn off stays off, also when the folder is on a disk you unplug and connect again, or a cloud service takes the font off your Mac and brings it back. Fonts already in a location keep their state when you change this. Removing a location always turns off the fonts Cicero turned on in it, unless another location, Cicero’s Library or Added Fonts still holds them. Fonts on until Cicero quits stay on until then.

## Copy or use in place

**Install fonts into Cicero’s Library** in **Preferences → General** decides where new fonts go: into Cicero’s Library when it’s on, into your Fonts folder (`~/Library/Fonts`) when it’s off. This applies to files you add and imports from other apps. Changing it leaves existing fonts where they are, on or off as before. Replacing a file keeps it in its own folder.

When you add font files, you can also leave them where they are. Fonts in your [locations](organizing.md#locations) and under [Added Fonts](organizing.md#added-fonts) turn on where they are.

| | Install a copy | Leave files where they are |
| --- | --- | --- |
| What happens | Cicero copies the files into the folder you chose. Originals stay where they are. | Cicero tells macOS to use the files from where they are. Nothing is copied. |
| Good for | Fonts you always need, or fonts on a disk you unplug | Large libraries you keep in one place |
| Watch out | Takes disk space | The fonts stop working if their files move or their disk is unplugged, and Microsoft Office can use them only while [that’s on for their location](#fonts-in-microsoft-office) |

Choose which one in **Preferences → General**, next to **When you add font files**:

- **Ask Each Time** lets you choose whether to copy the files, move them or leave them where they are. Check **Remember this choice** to stop being asked.
- **Copy to ~/Library/Fonts** is the initial setting, or **Copy to Cicero’s Library** when new fonts go there. Cicero copies the files and turns them on. When you [add files to a location](organizing.md#add-font-files), the copies go into that folder instead.
- **Move to Cicero’s Library** or **Move to ~/Library/Fonts** moves the files and turns them on. Their old folder stays, even when it’s empty. When you add files to a location, they move into that folder instead.
- **Leave Files in Place** lists the files under [Added Fonts](organizing.md#added-fonts) without turning them on. Turn them on when you need them.

A few things happen either way:

- Fonts from a folder an app loads by itself, like Adobe’s, are always used where they are, never copied. See [Fonts in Adobe apps’ folders](#fonts-in-adobe-apps-folders).
- When a copy has the same name as a file already where it goes, Cicero gives it a new name, like “Name 2.otf”. If the file there has the same contents, Cicero uses it instead.
- A font an earlier version of Cicero copied into your Fonts folder as you turned it on goes on as that copy again, so it stays usable in Microsoft Office. Once its file has changed, like a new version from the foundry, the file goes on where it is instead, and the old copy stays off. **Activate Temporarily** turns on the new version too.
- A font in your Fonts folder that’s turned off in macOS is turned back on where it is.

### Fonts in Microsoft Office

Microsoft Office apps such as Word and PowerPoint look for fonts in a Fonts folder. When you turn on a font in Cicero’s Library, Cicero puts a copy in `~/Library/Fonts`. Turning it off removes that copy and leaves the Library file in place.

If you already had Library fonts turned on before the update, they stay on as before. In **Preferences → General**, click **Make Available** next to **Active fonts in Microsoft Office** to give those fonts copies too. **Cancel** keeps completed copies. You can finish the rest later.

The button appears only when Office is installed and there are fonts Cicero can copy. Download online-only files first. Cicero skips collections with some styles turned off, since copying the file would turn them all on. Temporary fonts and fonts in an app’s folders don’t get Office copies. If a copy fails, the font stays on and you can try again.

Fonts in your own folders get copies too. **Preferences → Locations** has a switch for each [location](organizing.md#locations) under **Use active fonts in Microsoft Office**, when a Microsoft Office app is installed. It’s on for locations you add from now on, and off for the ones you had before the update and for a folder around one of them. Turn it on, and the location’s fonts that are on get copies right away, others when you turn them on. Your files stay where they are.

- When you save a font there, Cicero renews its copy. That works only while Cicero is open, and until then every app uses the old version. So turn the switch off for a folder where you draw fonts.
- Unplug a drive and its fonts stay on. One you turn off meanwhile can go on again only once the drive is back.
- Rename or move a font within your locations and it stays on. Delete its file and the font goes off a moment later. Its copy moves to **Recovered Fonts**.
- **Cancel** while Cicero makes the copies turns the switch off again. Turn it off and the fonts stay on, without copies. If their drive isn’t connected, the copies go once it is.
- Copies of fonts on another disk take space on this Mac. Cicero makes none that would leave less than 5 GB free.
- Folders on a server don’t have the switch. Copy or move those fonts to [Cicero’s Library](#ciceros-library) to use them in Office.

Office shows a new font the second time you open it. After **Make Available**, quit the Office app, open it, quit it again and open it once more. Office also takes two launches to stop showing a font you turned off.

Other apps, like Pages and Adobe’s, use fonts from anywhere.

## Cicero’s Library

Cicero’s Library is a folder of its own for your fonts, initially `~/Cicero/Library`. Turn on **Install fonts into Cicero’s Library** in **Preferences → General** to use it. With sync on, imports always go there. Turn sync off and your previous choice applies again. Each family has a folder, such as `~/Cicero/Library/Inter`. Find the path in **Preferences → General**, or in **Sync** when sync is on.

- **Adding font files** with **Copy to Cicero’s Library** or **Move to Cicero’s Library** puts each file into its family’s folder and turns it on. A collection with several families goes into the first family’s folder. Cicero reuses identical files. Imports from FontExplorer X and FontBase follow **Install fonts into Cicero’s Library** too.
- **Turning a font off** leaves its file in the Library, ready to turn on again. **Move to Trash** removes the file and its family folder if the folder is then empty.
- **Its fonts are in your library** like the ones in your Fonts folder: under **All Fonts**, and **Active** or **Inactive**. Cicero’s Library itself isn’t in the sidebar.
- **To move a font from your Fonts folder** into the Library, right-click it and choose **Move to Cicero’s Library**. With sync on, this shares it with your other Macs, where it’s off at first.
- **A font from one of your locations** that an earlier version of Cicero copied into the library has two files: the one in its folder and the library’s copy. That’s not a duplicate: Conflicts leaves it alone, and **Use Copy From** counts the copy as being where its original is.
- **Updating** leaves your files and their activation states alone. If you previously installed into your Fonts folder, new imports still go there. To use your former Library again, turn on **Install fonts into Cicero’s Library**, then click **Change** and choose its folder.
- **Removing Cicero** leaves active copies in your Fonts folder so your apps can still use them. The original files, including inactive fonts, remain in Cicero’s Library. Files you left in place stay in their own folders.
- See [Fonts in Microsoft Office](#fonts-in-microsoft-office) for active fonts from earlier versions.

With sync off, click **Change** next to **Cicero’s Library** in **Preferences → General** to choose a new folder. With sync on, open **Preferences → Sync** and choose **Another Folder** from the menu next to **Cicero’s Library**. Choose **Move for All Macs** and select the new folder on your other Macs, or **Leave Sync on This Mac** to make a local copy and stop syncing here. An empty folder becomes the library; in a folder with other things in it, such as Downloads, Cicero makes a new folder named **Cicero Library**. A few places can’t work, and Cicero says why before the window closes, so you can choose another: your Fonts folder or the one for all users (macOS would turn on everything in it), Cicero’s own folders, and a folder in one of your locations. A folder managed by a cloud service gets a warning first, since the service can take files off your Mac to make room, and fonts it takes can stop working in your apps; click **Use Anyway** to keep the library there. When some of its fonts are online only, **All Fonts** and **Preferences → General** say how many; click **Download** to bring them down. To keep its fonts on your Mac, right-click the library in the Finder and use your cloud service’s option to keep it downloaded. Your Desktop and Documents folders may also sync through a cloud service. On an external disk, the library’s fonts are off while the disk isn’t connected. In your Documents, Desktop or Downloads folder, macOS asks the first time whether Cicero may use the folder; see [Privacy](privacy.md#when-macos-asks-for-permission).

## Sync across Macs

### Turn on sync

1. If you use a cloud service, sign in to the same account on both Macs. If you use a network drive, connect both Macs to it. Anyone with access to the shared folder can read your fonts and notes.
2. On the Mac with your fonts, open **Preferences → Sync**. In the menu next to **Cicero’s Library**, choose your cloud service. To use a network drive or another synced folder, choose **Another Folder** and select the folder.
3. Turn on **Sync across Macs**. If you have fonts in your Fonts folder, Cicero asks whether to share them too. Fonts in your locations stay here.
   - **Sync Them Too** (or **Sync It Too** for one font) moves them into the shared library. Active fonts stay active on this Mac and inactive fonts stay off.
   - **Keep on This Mac** leaves them in your Fonts folder.
   - **Cancel** leaves sync off.
4. If you use a cloud service, wait for it to upload the library before you add another Mac.

### Add another Mac

1. On the other Mac, open **Preferences → Sync**. In the menu next to **Cicero’s Library**, choose the shared library if it’s listed. For a network drive, choose **Another Folder** and select the same folder you chose on the first Mac. You can also use **Another Folder** if your cloud library isn’t listed. Turn on **Sync across Macs**.
2. If asked, clear the checkbox to keep this Mac’s own fonts here. To share them later, open **Preferences → Sync** and click **Details** next to the fonts only on this Mac.
3. Cicero backs up this Mac’s setup and keeps what only one Mac has. If anything differs, click **Use** next to the version you want to keep for each difference, or use the button above the list to choose one Mac for all of them. Then click **Join**. Unless you choose otherwise, the shared library’s version is kept.

### What changes on your other Macs

Cicero shares the files in its Library, folders and the apps linked to them, smart folders, tags, ratings, notes, coverage sets and the names you give foundries and classifications. Your locations, preferences and files left in your own folders stay on this Mac. A smart folder that uses a location may give different results elsewhere.

Joining leaves activation as it is. With **Sync activation** on, your Macs follow permanent changes to which shared fonts are on. Temporary activation and activation by app folders stay local. Turning a font off can wait until you close an app using it.

If another Mac turns on more than 100 families and the warning is enabled, look for **New active fonts** in the sidebar. Open **Preferences → Sync** and click **Turn On** to use them here.

In [**Conflicts → Different Versions**](problems.md#different-versions), click **Use** beside the version you want on all your Macs, or **Keep Both**. If you choose one, the other stays under **Unused Versions** until you remove it. For **Waiting to Update**, close the apps shown.

### Remove a font or a Mac

- **Move to Trash** removes a shared file on every Mac. Removing the last copy of a shared family also removes its tags, notes, rating and places in folders. To keep the font but stop using it, turn it off.
- **Keep on This Mac Only** moves the font out of the shared library into this Mac’s Fonts folder. Your other Macs lose the font. Its tags and notes stay on all Macs.
- To stop syncing on this Mac, turn off **Sync across Macs** in **Preferences → Sync**. Cicero copies the library here first. Choose a folder if asked. If Cicero can’t reach the shared folder, click **Cancel**, reconnect and try again. Otherwise Cicero keeps using the shared folder without copying it. Moving or deleting files there still affects your other Macs.
- **Remove** next to a Mac under **Macs** disconnects it when it next syncs. It starts with an empty local library and keeps its folders, tags, ratings and notes. Permanently active fonts it can read stay in its Fonts folder. Inactive fonts stay in the shared library. To revoke access, stop sharing the folder through your service. To sync again, [add that Mac again](#add-another-mac).

### When you’re waiting for fonts

The bottom of the sidebar shows how sync is going, like **Syncing…** or **Synced**. When it says **Check Sync**, click it to see what’s wrong in **Preferences → Sync**, for example which fonts your cloud service couldn’t upload.

**Waiting for …** with the name of your cloud service means the service hasn’t finished uploading changes. On a Mac you’re adding, Cicero may be waiting for the library to arrive. Check that the service is running and signed in to the same account. You can close Preferences.

**Fonts not downloaded** (or **Online only** in the library) means Finder shows the files but their contents haven’t downloaded. Click **Download** in **Preferences → Sync** to bring down the fonts. Cicero requests the files in the hidden **Cicero Sync** folder automatically. Check that your cloud service is running.

If the folder is missing, reconnect the network drive or external disk, or open your cloud service. If you moved it, click **Choose Folder** and choose your shared library folder. If the library is there but its sync files are missing or damaged, **Start Fresh** lets you start over. Your other Macs will need to join again.

## Use another copy of a font

When the same font is in more than one place, like a copy from each client, **Use Copy From** in the family’s right-click menu chooses which copy is on. It lists the folders the copies are in, named where their paths part (“Acme” and “Globex” for `Clients/Acme` and `Clients/Globex`), with each one’s version and how many styles it has when it hasn’t them all. The one in use is checked.

Picking a folder:

- turns on its copies where they are,
- turns off the other copies of those styles that Cicero turned on, so they don’t clash: a copy Cicero installed in your Fonts folder goes to the Trash when its original is still in your library, and
- leaves styles that folder doesn’t have as they are.

Copies Cicero didn’t turn on, like macOS’s, an app’s, or one you put in your Fonts folder yourself, stay on, and so do copies an [app folder](#turn-fonts-on-with-an-app) has on; the message says so, and [Conflicts](problems.md#extra-copies) shows them as extra copies. When a file that goes off also holds other styles, as a font collection can, Cicero names them and asks first. If a new copy can’t be turned on, the old one comes back on.

To choose for one style, open the font page and right-click the style.

Cicero remembers which copy was on. When you turn the font off and on again, also after a restart, the same copy goes on, not just the first one. In one of your [locations](organizing.md#locations), Cicero chooses only among the copies there. Trying another copy until Cicero quits doesn’t change what it remembers. When the file has changed or isn’t there, the usual copy goes on. Each Mac remembers its own.

Selecting a location (or a folder inside one), **Proofing**, **Adobe Fonts** or **Added Fonts** in the sidebar shows whether the files in that place are on or off, not copies of the same font elsewhere. An older copy Cicero installed from one of those files still counts as being there while it’s on. When another copy of the font is already active somewhere else, turning it on in a location asks first before turning the other copy off and this copy on (a copy in your Fonts folder is turned off where it is, without deleting the file, and **Undo** turns it back). When macOS, all users, another app, an app’s font folder or Adobe Fonts keeps the other copy on, or when you choose **Activate Temporarily**, Cicero leaves this copy off and tells you where the active copy is. Turning a font off in a location turns off only that location’s copy, leaving copies elsewhere as they are. **All Fonts**, **Active**, **Inactive** and your **Folders** still show each family’s state across your whole library.

## Turn a font on just for now

To try a font without installing it, turn it on until Cicero quits:

- Choose **Fonts → Activate Temporarily** (⌥⌘↩).
- Or right-click a family and choose **Activate Temporarily**, or right-click a style on its font page and choose **Activate Style Temporarily**.
- Or right-click a location, folder or smart folder in the sidebar and choose **Activate Temporarily**, for every font in it.

When the fonts are already on, for good or until Cicero quits, these items are dimmed or left out.

Nothing is copied. The family gets a blue **Temporary** tag with a clock, also when only some of its styles are on this way. In the list, each of these styles has the tag too, and on the font page they say “Active until Cicero quits”. When you quit Cicero, it turns the fonts off again. If Cicero quits unexpectedly, it turns them off the next time it opens.

Fonts for Adobe apps can be turned on temporarily too: they’re on in every app until Cicero quits, then back to how they were.

To keep a temporary font, right-click it and choose **Activate Permanently**.

To always turn fonts on this way, set **Default activation** to **Temporary** in **Preferences → General**. Switches, **Activate** (⌘↩) and **Activate All** then turn fonts on until Cicero quits, and the menus have **Activate Permanently** (⌥⌘↩) in place of **Activate Temporarily**. Fonts that are already on don’t change. Font files you add, app folders, locations whose fonts go on by themselves, and the `cicero` command work as before. **Use Copy From** turns the copy you pick on until Cicero quits too, unless it replaces one that’s on for good.

While fonts are on until Cicero quits, the sidebar has **Temporary**, under **Inactive**, with the families they’re in. Right-click it and choose **Activate Permanently** to keep them all, or **Deactivate** to turn them all off. Only the styles that are on until Cicero quits change; the families’ other styles stay as they are.

To find temporary fonts again after they turn off, click **Temporary**. **Last 7 Days** shows the styles you had on, the latest first. Click a switch to turn one on until Cicero quits again, or **Activate Last Session** to turn on everything that was still on when Cicero last quit. In the list, **Last Active** says when each font was on. Cicero never turns them on by itself. When no temporary fonts are on and none were in the last 7 days, **Temporary** goes away.

## Turn fonts off

Any of these work:

- Click the family’s switch. With several families selected, clicking the switch of one that’s on turns them all off.
- Select families and press ⌫, or choose **Fonts → Deactivate**.
- Right-click a family and choose **Deactivate**, or a style and choose **Deactivate Style**.
- Right-click a folder or smart folder in the sidebar and choose **Deactivate**.
- On a font page, click **Deactivate**.

Turning a font off never deletes your only copy of it. What happens to the file depends on how the font was on:

| The font was | When you turn it off |
| --- | --- |
| Used where it is, or on temporarily | macOS stops using it. The file stays where it is. |
| In [Cicero’s Library](#ciceros-library) | Cicero removes its active copy, if any. The original stays in the Library. |
| In your Fonts folder, apart from the active copies of Library fonts | macOS turns it off there, as with Font Book. The file stays in your Fonts folder, ready to turn on again. |
| In a folder an app loads by itself, like Adobe’s | The file moves to the [Inactive folder](#the-inactive-folder), so the app stops loading it too. See [Fonts in Adobe apps’ folders](#fonts-in-adobe-apps-folders). |

Apps let go of a font as soon as it’s off. Another copy of the same font, in your Fonts folder or elsewhere, stays as it is. macOS remembers which fonts in your Fonts folder are off, and Font Book shows them as off too. If you move or rename a file that’s off there, or change it, macOS turns it on again.

## The Inactive folder

Cicero keeps fonts it moves out of an app’s font folder in `~/Cicero/Inactive`. Older versions used `~/Library/Application Support/Cicero/Inactive` or `Deactivated` in the same place. Opening Cicero leaves those files where they are.

- Turn an app’s font on again and its file goes back to the app’s folder.
- Earlier versions also moved fonts here from your Fonts folder. Turn one on again and it moves into [Cicero’s Library](#ciceros-library) if the Library is already set up and new fonts go there. Otherwise it moves back into your Fonts folder.
- Inactive fonts appear under **Inactive** in the sidebar. The folder itself isn’t in the sidebar.
- To see a font’s file, right-click the font and choose **Reveal in Finder**.

## Fonts Cicero can’t turn off

Some fonts belong to macOS or another app. Their switch is dimmed, and holding the pointer over **Deactivate** on the font page says why:

- **Installed with macOS:** macOS needs them.
- **Installed for all users,** in `/Library/Fonts`: an administrator has to remove them.
- **Comes with an app:** the app manages them.
- **Adobe Fonts:** Creative Cloud manages them. See [Adobe Fonts](#adobe-fonts).

## Adobe Fonts

The fonts you turn on in Adobe Fonts, in Creative Cloud, are on in every app. Cicero lists them, with a purple **Adobe Fonts** tag, and together as **Adobe Fonts** under **Locations**. To keep them out of your lists, turn off **Show fonts from Creative Cloud** in **Preferences → General**.

Adobe apps can also turn on Adobe Fonts by themselves, for instance for a document that uses them. Those are on in Adobe apps only: their switch sits halfway, and their styles say **Active in Adobe Apps**, like the fonts in Adobe’s folders.

Creative Cloud turns these fonts on and off, so their switches don’t move. To change them, click **Manage in Adobe Fonts** on the font page, or choose it from the family’s right-click menu. It opens the family’s page on the Adobe Fonts website, where you turn its styles on and off. Creative Cloud then adds them to your Mac or takes them away, and Cicero’s lists follow. Cicero finds the page in the list Creative Cloud keeps of your fonts. When it can’t, the button says **Manage in Creative Cloud** and opens the Creative Cloud app. For all of them at once, right-click **Adobe Fonts** under **Locations** and choose **Manage in Creative Cloud**.

A font you also have yourself is listed as your copy, which you turn on and off as usual. A copy from Adobe Fonts never makes yours a spare one, which [Conflicts](problems.md) would offer to remove: Creative Cloud takes its copy away when the font is turned off there. While both are on, [Extra Copies](problems.md#extra-copies) lists them. To end it, click **Manage in Adobe Fonts** or **Manage in Creative Cloud** there and turn the font off.

## Fonts in Adobe apps’ folders

Adobe apps load the fonts in folders of their own, without the fonts being installed:

- `/Library/Application Support/Adobe/Fonts` and `~/Library/Application Support/Adobe/Fonts`, for all Adobe apps
- the Fonts folder next to an Adobe app, like `/Applications/Adobe InDesign 2026/Fonts`, for that app only

Type designers export fonts there to test them: an Adobe app picks up a new version straight away, with no font cache in the way. Glyphs explains how in [Testing your fonts in Adobe apps](https://glyphsapp.com/learn/testing-your-fonts-in-adobe-apps).

These folders have nothing to do with Adobe Fonts, the fonts you turn on in Creative Cloud (see [Adobe Fonts](#adobe-fonts)).

Cicero lists the fonts in all of them together as **Proofing** under **Locations**, while there are any. They show as active in those apps, with a red tag, **Proofing**, or the app’s name for its own folder, like **InDesign**, instead of as inactive. To hide them, turn off **Show fonts installed for proofing in Adobe apps** under **Library** in **Preferences → General**. Adobe Fonts have a switch of their own, **Show fonts from Creative Cloud**.

### The three-position switch

A family whose files are all in one app’s folder has a switch with three positions:

| Position | Means | Clicking it |
| --- | --- | --- |
| Halfway, lightly tinted | On in that app only | Turns it on in every app |
| On | On in every app | Turns it off everywhere, that app included |
| Off | Off everywhere | Turns it back on in that app only |

The family’s right-click menu has the same choices: **Activate in All Apps**, **Activate Temporarily in All Apps**, **Activate in Adobe Apps Only**, **Deactivate in All Apps** and **Deactivate in Adobe Apps**. For a single app’s folder, they name the app, like **Activate in InDesign Only**. The switches in a font page’s **Styles** work the same way, one style at a time.

- **On in every app** uses the file where it is. Nothing is copied.
- **Off everywhere** moves the file into Cicero’s [Inactive folder](#the-inactive-folder) and remembers where it was, because the app would load it otherwise. Turning it on again, or **Activate in Adobe Apps Only**, puts it back first.
- When the folder syncs with iCloud Drive, Dropbox, Google Drive, OneDrive or another cloud service, or is on a server, Cicero never moves a file out of it, because that would take the file away for everyone who shares the folder. Turning such a font off turns it off in every other app, and leaves it on in Adobe apps.
- Some app folders, like InDesign’s, are owned by the system, and Cicero can’t move files out of them. Their fonts can’t be turned off everywhere.

## Turn on the fonts a document uses

To see which fonts a document needs, and turn on the ones you have:

1. Choose **File → Find Fonts in Document** and pick the document, or drag it from the Finder onto Cicero’s window.
2. Cicero lists every font the document uses, missing ones first:
   - **Active** (a green check): apps have it. The status says how, like “Active” or “Installed with macOS”.
   - **Active in Adobe Apps** (a red check): it’s in a folder Adobe apps load fonts from by themselves, so only they have it, like the fonts you [proof in Adobe apps](#fonts-in-adobe-apps-folders). Click **Activate in All Apps** to turn it on everywhere.
   - **Inactive** (a dashed circle): it’s in your library but inactive. Click **Activate**.
   - **Online only** (a cloud): its family is in your library, but the cloud service keeps its files off your Mac. Click **Download** to bring them down; the font then shows as active or inactive.
   - **Missing** (an orange triangle): it isn’t in your library. To add it, find its file and [add it](organizing.md#add-font-files) as any font file; the font then shows as active or inactive.
3. **Activate All** turns on every font of the document that’s in your library. **Show in Library** shows those fonts in the main window, with everything you can do there as with any list; **Done** in the bar above them takes you back.

Cicero reads PDFs, IDML files, InDesign documents (`.indd`, `.indt`), Illustrator files (`.ai`) and Photoshop files (`.psd`, `.psb`), without opening them in the app that made them. Cicero reads the document on this Mac and doesn’t put it in the shared library. It finds a font by its PostScript name, or by its family and style.

- **PDFs** list the fonts their pages use. An **Embedded** tag marks the ones the PDF carries itself, so it shows as it should even where the font is missing.
- **IDML files** list every style of each family they use; Cicero shows the styles the document’s text and styles apply, which can now and then include one it doesn’t use.
- **InDesign and Illustrator files** keep a list of their fonts, which Cicero reads.
- **Photoshop files** keep the fonts of each text layer with its text. Text in smart objects, which are documents of their own placed in the file, isn’t read.

### Fonts documents open in Adobe apps use

You don’t have to look up a document before you open it. Turn on **Auto-activate fonts in Adobe apps** in **Preferences → General**, and when a document you open in InDesign, Illustrator or Photoshop uses fonts from your library that are off, Cicero turns them on, and turns them off again when the app quits, as an [app folder](#turn-fonts-on-with-an-app) does, with the same graphite **App Folder** tag.

- Cicero asks the app in front, twice a second, which fonts its open documents use. The first time, macOS asks whether Cicero may control InDesign, Illustrator or Photoshop; click **Allow**. To change your answer, go to **System Settings → Privacy & Security → Automation**.
- The app’s Missing Fonts dialog still comes up as the document opens, since Cicero can only ask about a document once it’s open. Close it (**Skip** in InDesign, **Close** in Illustrator), and the text sets in the fonts. Photoshop shows none: its text layers look as they did when saved, and use the fonts once you edit them. Either way, the app can take a few seconds to take up the fonts.
- Illustrator and Photoshop say which files their documents are, and Cicero reads their fonts from the file as last saved, so a document you haven’t saved yet isn’t covered, nor text in a Photoshop smart object.
- If you turn one of those fonts off while the app is open, Cicero leaves it off until the app quits.

## Turn fonts on with an app

An *app folder* is a folder with one or more apps. While one of its apps is open, Cicero turns on the folder’s fonts that are off, and turns them off again when the app quits.

To make one:

1. Click **+** next to **Folders** in the sidebar and choose **New App Folder**, or choose **File → New App Folder**. Name it and click **Create**.
2. Click **+** under the list and choose one or more apps.
3. Click **Done**, then drag the fonts you need onto the folder.

To give apps to a folder or a location you already have, right-click it and choose **Activate with Apps** (**Edit Linked Apps** once it has some). In that window, “Open” marks apps that are running. To take apps out, select them and click **−**. When you add apps and some of the fonts are online only in a cloud folder, Cicero asks to download them, so the apps can use them. When one of the apps opens and some of the fonts are still online only, Cicero doesn’t download them: a message says how many weren’t turned on. To use them, download them in the Finder.

A few rules:

- Fonts that are on for any other reason are never touched. Fonts you turned on yourself stay on.
- Fonts an app folder turned on get a graphite **App Folder** tag with the symbol of an app, on the family and on each of these styles in the list. On the font page, the styles say “Active while its app is open”.
- If you turn one of those fonts off, or on for good, while its app is open, Cicero leaves it that way until the app quits.
- Cicero has to be open for this to work, and in your Applications folder. So it can [open when you log in](#open-cicero-at-login).
- If you quit Cicero while an app is open, its fonts stay on until Cicero opens again or you log out.

## Open Cicero at login

Turn on **Open at login** in **Preferences → General**, or check **Open Cicero at login** in an app folder’s apps window.

- If macOS needs your approval, allow Cicero in **System Settings → General → Login Items**.
- Cicero has to be in your Applications folder for this. If it isn’t, it offers to move there.

## Remove fonts from your Mac

To delete fonts, not just turn them off:

1. Select families and press ⌘⌫ (**Fonts → Move to Trash**), or right-click a family and choose **Move to Trash**. For one style, right-click it on the font page and choose **Move Style to Trash**
2. Read the alert and click **Move to Trash**.

Cicero turns the fonts off in every app and moves their files to the Trash, copies in other folders included. If a file also holds other families, as a font collection can, the alert names them. The family’s online-only styles are included too. If Cicero needs to check a shared file first, it asks you to download it. See [Sync across Macs](#sync-across-macs) before removing a shared font. If a file is on a network drive that has no Trash, the alert says so: the file is deleted from the drive for everyone who uses it, and a copy goes to this Mac’s Trash. The families also leave the folders you put them in. When you move one style and the family has others left, also online only ones, the family keeps its folders, tags, rating and note.

Files that come with macOS or an app always stay where they are.

Changed your mind? Click **Undo** in the message at the bottom of the window, within a few seconds. Cicero puts the files back where they were, turns on again the fonts that were on, and gives the families back their folders, tags, rating and note. A file that’s no longer in the Trash, or whose place another file has taken since, stays where it is, and the message says so. Later, you can still put files back from the Trash in the Finder, but Cicero won’t turn them on or give back what it knew about them. For a file from a drive without a Trash, drag the copy from the Trash back to the drive.

## Find a font’s files

To show a family’s files in the Finder, select it and choose **Fonts → Reveal in Finder** (⇧⌘R), or right-click it and choose **Reveal in Finder**. Cicero selects every file, other copies and files that are online only included. For a single style, use its right-click menu on the font page, or **Reveal in Finder** in the Info panel.
