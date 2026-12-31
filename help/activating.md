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

Right-click a location in the sidebar and choose **Activate**, **Activate Temporarily** or **Deactivate**. The files stay where they are, whatever you chose next to **When you add font files**.

To have the fonts of every location you add go on by themselves, choose **Activate Fonts** next to **When you add a location** in **Preferences → Locations**:

- Fonts you put in any of your locations later go on too, except in one set to **Activate with Apps**.
- A font you turn off stays off, also after its disk was unplugged or a cloud service brought the file back.
- Fonts already in a location keep their state when you change the setting.

Removing a location turns off the fonts Cicero turned on in it, unless another location, Cicero’s Library or Added Fonts still holds them. Temporary fonts stay on until Cicero quits.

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

Microsoft Office only uses fonts that are in a Fonts folder. So when you turn on a font in Cicero’s Library, Cicero also puts a copy in `~/Library/Fonts`, and removes it when you turn the font off. If the Library is on a drive macOS gives no unique ID, like many network drives, the copy is turned off but stays in `~/Library/Fonts`. Other apps, like Pages and Adobe’s, use fonts from anywhere.

**Office shows a new font the second time you open it.** It also takes two launches to stop showing one you turned off.

**Library fonts you turned on in Cicero 0.14.0 or earlier** stay on as they were, without copies. To give them copies too, click **Make Available** next to **Active fonts in Microsoft Office** in **Preferences → General**. The button shows only when Office is installed and there are fonts to copy. **Cancel** keeps the copies made so far. Then quit the Office app if it’s open, open it, quit it and open it again.

These fonts get no copy:

- fonts that are online only, until you download them
- collections with some styles turned off, since copying the file would turn them all on
- temporary fonts and fonts in an app’s folders

**Fonts in your own locations** have a switch for each location, under **Use active fonts in Microsoft Office** in **Preferences → Locations**, when an Office app is installed. It starts on for locations you add, and off for the ones you had in Cicero 0.14.0 or earlier and for a folder around one of them. Turn it off, and the fonts stay on, without copies. If the drive isn’t connected, the copies go once it is. Good to know:

- When you save a font there, Cicero renews its copy, but only while Cicero is open. Until then, every app uses the old version. So turn the switch off for a folder where you draw fonts.
- When you unplug the drive, its fonts stay on. One you turn off meanwhile can go on again only once the drive is back.
- When you rename or move a font within your locations, it stays on. When you delete its file, it goes off a moment later, and its copy moves to **Recovered Fonts**.
- Copies of fonts on another disk take space on this Mac. Cicero makes none that would leave less than 5 GB free.
- Folders on a server don’t have the switch. Copy or move those fonts to [Cicero’s Library](#ciceros-library) instead.

## Cicero’s Library

Cicero’s Library is a folder for your fonts, `~/Cicero/Library` at first, with a folder for each family. To use it, turn on **Install fonts into Cicero’s Library** in **Preferences → General**. With sync on, new fonts always go there.

- **Adding font files** puts each file into its family’s folder and turns it on. A collection with several families goes into the first family’s folder. A file that’s there already isn’t copied twice.
- **Turning a font off** leaves its file in the Library. **Move to Trash** removes it.
- **To move a font from your Fonts folder** into the Library, turn on that setting or sync, then right-click it and choose **Move to Cicero’s Library**. With sync on, your other Macs get it too, where it’s off at first.
- **In the sidebar,** its fonts are under **All Fonts**, **Active** and **Inactive**. The Library has no item of its own.
- **Updating Cicero** leaves your files, and where new fonts go, as they were. To use a former Library again, turn on **Install fonts into Cicero’s Library**, click **Change** and choose its folder.
- **If you remove Cicero,** active fonts keep a copy in your Fonts folder, so your apps can still use them. The original files stay in the Library.

### Choose another folder

- **With sync off,** click **Change** next to **Cicero’s Library** in **Preferences → General**.
- **With sync on,** open **Preferences → Sync** and choose **Another Folder** from the menu next to **Cicero’s Library**. **Move for All Macs** moves the library; then select the new folder on your other Macs. **Leave Sync on This Mac** makes a local copy and stops syncing here.

An empty folder becomes the library. In a folder with other things in it, Cicero makes a new folder named **Cicero Library**. Some places need care:

- **Not possible:** a Fonts folder, Cicero’s own folders, and a folder in one of your locations.
- **In a cloud folder,** the service can take files off your Mac to make room, and those fonts can stop working. Cicero warns you first; click **Use Anyway** to go on. Your Desktop and Documents folders may sync too. To keep the fonts on your Mac, right-click the library in the Finder and choose your cloud service’s option to keep it downloaded. If some are online only, click **Download** in **All Fonts** or **Preferences → General**.
- **On an external disk,** the fonts are off while the disk isn’t connected.
- **When you move the library between two disks** and macOS gives one of them no unique ID, as with many network drives, Cicero copies the library and leaves the old folder where it is. A message tells you where the old folder is. Files that aren’t fonts are only in the old folder, so look through it before you delete it. With sync on, **Move for All Macs** can’t make such a move. If turning on sync copies the library to a drive without a unique ID, the fonts in your Fonts folder stay on this Mac, because Cicero can’t move them there at the same time. When you move fonts between your Fonts folder and a library on such a drive, Cicero keeps the originals on this Mac: click **Show Recovered Fonts in Finder** in **Preferences → General**.
- **In Documents, Desktop or Downloads,** macOS asks once whether Cicero may use the folder. See [Privacy](privacy.md#when-macos-asks-for-permission).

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

When the same font is in more than one place, like a copy from each client, right-click the family and choose **Use Copy from** to choose which copy is on. For one style, right-click the style on the font page.

The menu lists the folders the copies are in, with each one’s version. The one in use is checked. When you pick another:

- Its copies go on where they are.
- The other copies of those styles that Cicero turned on go off. A copy Cicero installed in your Fonts folder goes to the Trash if its original is still in your library.
- Styles that folder doesn’t have stay as they are.
- Copies Cicero didn’t turn on, like macOS’s, an app’s, or one you put in your Fonts folder yourself, stay on, and so do copies an [app folder](#turn-fonts-on-with-an-app) has on. [Conflicts](problems.md#extra-copies) shows them as extra copies.
- When a file that goes off also holds other styles, Cicero asks first. If the new copy can’t be turned on, the old one comes back.

Cicero remembers which copy was on and turns the same one on again next time. Each Mac remembers its own. A copy you only try until Cicero quits doesn’t change that.

### Copies in a location

Select a location, a folder inside one, **Proofing**, **Adobe Fonts** or **Added Fonts**, and the switches show whether the files *in that place* are on. **All Fonts**, **Active**, **Inactive** and your **Folders** show each family across your whole library.

- Turning a font on in a location while another copy is on asks first, then turns the other copy off. A copy in your Fonts folder is turned off where it is, not deleted.
- When Cicero can’t turn the other copy off, because it belongs to macOS, all users, another app, an app’s font folder or Adobe Fonts, this copy stays off, and a message says where the active one is.
- **Activate Temporarily** leaves this copy off whenever another copy is on.
- Turning a font off in a location leaves copies elsewhere as they are.

## Turn a font on just for now

To try a font, turn it on until Cicero quits:

- Choose **Fonts → Activate Temporarily** (⌥⌘↩), or right-click a family and choose it there.
- Right-click a style on the font page and choose **Activate Style Temporarily**.
- Right-click a location, folder or smart folder and choose **Activate Temporarily**, for every font in it.

Nothing is copied. The family gets a blue **Temporary** tag with a clock, also when only some of its styles are on this way. If Cicero quits unexpectedly, it turns the fonts off the next time it opens. To keep a temporary font on, right-click it and choose **Activate Permanently**.

**See your temporary fonts:** click **Temporary** in the sidebar. It’s there while any are on or were on in the last 7 days. Right-click it to keep them all (**Activate Permanently**) or turn them all off (**Deactivate**). Styles that are on for good don’t change.

**Find them again later:** **Temporary** also has **Last 7 Days**, with the styles you had on, the latest first. Click a switch to turn one on until Cicero quits again, or **Activate Last Session** for everything that was still on when Cicero last quit. Cicero never turns them on by itself.

**Always turn fonts on this way:** set **Default activation** to **Temporary** in **Preferences → General**. Switches, **Activate** and **Activate All** then turn fonts on until Cicero quits, and the menus have **Activate Permanently** (⌥⌘↩) in place of **Activate Temporarily**. **Use Copy from** follows the setting too, unless the copy it replaces is on for good. The setting doesn’t change fonts that are already on, font files you add, app folders, locations whose fonts go on by themselves, or the `cicero` command.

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
| In [Cicero’s Library](#ciceros-library) | Cicero removes its active copy, if any. If the Library is on a drive [without a unique ID](#fonts-in-microsoft-office), the copy is turned off and stays in your Fonts folder. The original stays in the Library. |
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

The fonts you turn on in Adobe Fonts are on in every app. Cicero lists them with a purple **Adobe Fonts** tag, and together as **Adobe Fonts** under **Locations**. To hide them, turn off **Show fonts from Creative Cloud** in **Preferences → General**.

Adobe apps can also turn on Adobe Fonts by themselves, for instance for a document. Those are on in Adobe apps only: their switch sits halfway, and their styles say **Active in Adobe apps**.

Only Creative Cloud can turn these fonts on and off, so their switches don’t move. Click **Manage in Adobe Fonts** on the font page, or choose it from the right-click menu, to open the family’s page on the Adobe Fonts website. When Cicero can’t find that page, the button says **Manage in Creative Cloud** and opens the Creative Cloud app. Cicero’s lists follow what you change there.

A font you also have yourself is listed as your copy, which you turn on and off as usual. While both copies are on, [Extra Copies](problems.md#extra-copies) lists them. Cicero doesn’t select yours, since Creative Cloud can take its copy away. If you select your copy anyway, Cicero warns you before it goes to the Trash. To end the conflict, turn the font off in Adobe Fonts.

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
   - **Active in Adobe apps** (a red check): it’s in a folder Adobe apps load fonts from by themselves, so only they have it, like the fonts you [proof in Adobe apps](#fonts-in-adobe-apps-folders). Click **Activate in All Apps** to turn it on everywhere.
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

Turn on **Auto-activate fonts in Adobe apps** in **Preferences → General**. When a document you open in InDesign, Illustrator or Photoshop uses fonts from your library that are off, Cicero turns them on, and off again when the app quits. They get the graphite **App Folder** tag, like fonts from an [app folder](#turn-fonts-on-with-an-app).

- **Permission:** the first time, macOS asks whether Cicero may control the app; click **Allow**. Cicero only asks the app in front which fonts its documents use. To change your answer, go to **System Settings → Privacy & Security → Automation**.
- **The Missing Fonts dialog still comes up,** since Cicero can only ask about a document once it’s open. Close it (**Skip** in InDesign, **Close** in Illustrator), and the fonts show after a few seconds. Photoshop shows no dialog and uses the fonts once you edit the text.
- **Not covered:** in Illustrator and Photoshop, documents you haven’t saved yet, and text in Photoshop smart objects. Cicero reads those apps’ documents as last saved.
- If you turn one of these fonts off while the app is open, it stays off until the app quits.

## Turn fonts on with an app

An *app folder* turns its fonts on while one of its apps is open, and off again when the app quits.

1. Click **+** next to **Folders** in the sidebar and choose **New App Folder**, or choose **File → New App Folder**. Name it and click **Create**.
2. Click **+** under the list and choose one or more apps.
3. Click **Done**, then drag the fonts you need onto the folder.

To link apps to a folder or location you already have, right-click it and choose **Activate with Apps** (**Edit Linked Apps** once it has some). To take an app out, select it in that window and click **−**.

- Cicero has to be open and in your Applications folder, so consider [opening it at login](#open-cicero-at-login).
- Fonts that are on for another reason, like ones you turned on yourself, stay on.
- Fonts an app folder turned on have a graphite **App Folder** tag.
- If you turn one of them off, or on for good, while the app is open, it stays that way until the app quits.
- If you quit Cicero while an app is open, the fonts stay on until Cicero opens again or you log out.
- When you add an app and some fonts are online only, Cicero offers to download them. When an app opens and some still are, Cicero doesn’t download them, and a message says how many weren’t turned on.

## Open Cicero at login

Turn on **Open at login** in **Preferences → General**, or check **Open Cicero at login** in an app folder’s apps window.

- If macOS needs your approval, allow Cicero in **System Settings → General → Login Items & Extensions**.
- Cicero has to be in your Applications folder for this. If it isn’t, it offers to move there.

## Remove fonts from your Mac

1. Select families and press ⌘⌫ (**Fonts → Move to Trash**), or right-click a family and choose **Move to Trash**. For one style, right-click it on the font page and choose **Move Style to Trash**.
2. Read the alert and click **Move to Trash**.

Cicero turns the fonts off and moves all their files to the Trash, copies in other folders and online-only files included. If a file also holds other families, the alert names them. The families leave your folders too, unless they have other styles left. Files that come with macOS or an app stay where they are.

If a file is on a network drive without a Trash, the alert says so: the file is deleted from the drive for everyone who uses it, and a copy goes to this Mac’s Trash. To put it back later, drag that copy to the drive.

With sync on, this removes the fonts on all your Macs. See [Remove a font or a Mac](#remove-a-font-or-a-mac) first.

Changed your mind? Click **Undo** in the message at the bottom of the window, within a few seconds. The files go back, and so do their folders, tags, ratings and notes, and the fonts that were on go on again. A file that’s no longer in the Trash, or whose place is taken, can’t go back, and the message says so. Later, you can still put files back from the Trash in the Finder, but Cicero won’t restore the rest.

## Find a font’s files

To show a family’s files in the Finder, select it and choose **Fonts → Reveal in Finder** (⇧⌘R), or right-click it and choose **Reveal in Finder**. Cicero selects every file, other copies and files that are online only included. For a single style, use its right-click menu on the font page, or **Reveal in Finder** in the Info panel.
