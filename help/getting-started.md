# Getting started

[Cicero Help](README.md) › Getting started

## What you need

A Mac with Apple silicon and macOS 15 or later. Recognizing classifications from fonts’ names with Apple Intelligence needs macOS 26.

## Install Cicero

1. Download [Cicero.dmg](https://github.com/opr-inzn/cicero/releases/latest/download/Cicero.dmg), the latest version.
2. Open the disk image and drag **Cicero** onto the **Applications** folder next to it.
3. Open Cicero from your Applications folder.

## Move Cicero to Applications

If you open Cicero right from the disk image or from your Downloads folder, it offers to move itself to the Applications folder. Let it: [app folders](activating.md#turn-fonts-on-with-an-app), [Open at login](activating.md#open-cicero-at-login) and [updates](#keep-cicero-up-to-date) only work when Cicero is in Applications.

If you say no and later turn on **Open at login**, Cicero offers again. You can also quit Cicero and drag it into Applications yourself in the Finder.

## The first launch

Cicero looks for fonts in these places:

- the fonts that come with macOS, and every font macOS has turned on
- your Fonts folder, `~/Library/Fonts`, and the one for all users, `/Library/Fonts`
- Adobe Fonts that Adobe apps turned on by themselves
- the folders Adobe apps load fonts from (see [Fonts in Adobe apps’ folders](activating.md#fonts-in-adobe-apps-folders))

Looking changes nothing: no font is turned on, off, copied or moved until you ask. A small capsule at the bottom right shows how far Cicero is. Later scans are quick, because Cicero remembers what it read.

Afterwards, Cicero checks in the background which characters each font has. Until it’s done, lists that depend on it, like a [character set](character-sets.md), say “checking characters”.

**Classify Fonts,** at the top of **Classifications** in the sidebar, asks whether Cicero may sort fonts whose files don’t say what they are, by the shapes of their letters or their names, on your Mac. You can change your answer with **Classify fonts automatically** in **Preferences → General** (see [Classifications](organizing.md#classifications)).

## Find your way around

The main window has three parts:

- **The sidebar** on the left chooses what to show: **All Fonts**, **Active**, **Inactive**, **Recents**, **System Fonts** and **Conflicts**, then your **Locations**, **Folders**, **Tags**, **Foundries**, **Classifications** and **Coverage**. See [Organizing your library](organizing.md).
- **The browser** in the middle shows the families of what you chose, as a list or a grid. The title is the sidebar item’s name, and the subtitle counts the families and how many are active, like “1,298 families · 716 active”. See [Browsing and previewing](browsing.md).
- **The Info panel** on the right, shown with the **Info** button in the toolbar or **Fonts → Show Info** (⌘I), describes the selected font.

Double-click a family to open its **font page**, with a large text to type into, its styles, and its characters and ligatures.

The toolbar has, from left to right, the view switcher (List, Grid), **Sort**, **Preview Options**, **Info** and the search field.

Short messages at the bottom of the window confirm what Cicero did, like “Inter activated” or “Moved to the Trash”.

## Add your fonts

**A folder of fonts:** choose **File → Add Location** (⇧⌘O), or click **+** next to **Locations** in the sidebar, and pick one or more folders. Their fonts show up in your library, off until you turn them on. The files stay where they are. See [Locations](organizing.md#locations).

**Single font files:** drag them from the Finder onto Cicero’s window, or choose **File → Add Fonts** (⌘O). Cicero copies them and turns them on. See [Added Fonts](organizing.md#added-fonts) for other ways to add files.

The copies go into your Fonts folder (`~/Library/Fonts`), or into [Cicero’s Library](activating.md#ciceros-library) with **Install fonts into Cicero’s Library** on in **Preferences → General** or with sync on. To move files instead, leave them where they are or be asked each time, choose next to **When you add font files** in the same place.

If your library already has a font you add, Cicero asks whether to skip it, add it as a copy or replace yours. See [Fonts already in your library](organizing.md#fonts-already-in-your-library).

## Coming from FontExplorer X, FontBase or Font Book

Cicero can bring over what you set up in FontExplorer X Pro, FontBase or Font Book, so you don’t have to start again.

### FontExplorer X

1. Quit FontExplorer X, as it turns its fonts on and off itself.
2. Choose **File → Import from FontExplorer X**. Cicero finds its library on this Mac by itself. If it isn’t here, pick the database (FontExplorer X.fexdb) or a backup made with **File → Local Backup** in FontExplorer X (`.fexconfig` or `.fexbackup`). To import another one, click **Choose Another Library**.
3. Uncheck what you don’t want, and click **Import**.

What comes over:

| In FontExplorer X | In Cicero |
| --- | --- |
| Fonts | Copied into your Fonts folder or Cicero’s Library, inactive. A file that’s there already isn’t copied twice |
| Fonts that were active | Activated again once they’re copied |
| Sets and folders | Folders, inside each other as they were. A set with only some styles of a family brings just those |
| Application sets | App folders, with their apps. The **Autodeactivate** part stays behind |
| Smart sets | Smart folders, when Cicero has a rule for every one of their rules. The others are listed but stay behind |
| Labels | Tags in the same colors, named after them, like Red |
| Classifications | Classifications. A family goes where most of its styles were |
| Ratings | Ratings. A family gets the stars of its best-rated style |
| Comments | Notes |
| Activations | How often and when each family was last turned on, for smart folders |

Classifications, ratings and notes you already have in Cicero stay as they are.

What stays behind: PostScript Type 1 fonts, font suitcases and web fonts (WOFF), macOS’s own fonts, and license details. FontExplorer X and its files stay as they are.

- **From another Mac:** the database needs its Font Library where it was, in your home folder or on a connected disk. If it isn’t there, Cicero says where it looked. Put it there and import again. A `.fexbackup` with fonts brings them along.
- **If you imported with Cicero 0.10.13 or earlier,** the Font Library was added as a location. To copy its fonts in, right-click that location and choose **Copy to Cicero’s Library**.

### FontBase

1. Choose **File → Import from FontBase**. Cicero finds its library on this Mac by itself. If it isn’t here, pick a FontBase folder. For one from another Mac, click **Choose Another Folder** and pick its FontBase folder, from Library/Application Support in that Mac’s home folder.
2. If FontBase is open, click **Quit FontBase**. It saves its library as it quits.
3. Uncheck what you don’t want, and click **Import**.

What comes over:

- **Your fonts,** copied into your Fonts folder or Cicero’s Library, inactive. The ones that were active are activated again.
- **Collections** and **Favorites,** as folders.
- **Tags** you gave fonts, given to their families.

What stays behind: FontBase’s own tags (like Sans and Script), Google and FontMarket fonts you haven’t downloaded, licenses, sample texts and settings. FontBase and its folder stay as they are.

FontBase turns a font on by copying it into `~/Library/Fonts/FontBase`. If it left copies there, Cicero offers to move them to the Trash, so those fonts aren’t on twice. If you open FontBase again, it makes the copies again: deactivate the fonts there to stop that.

### Font Book

Choose **File → Import from Font Book**. Each collection you made becomes a folder with its families and styles, leaving out the fonts you took out of it in Font Book. The ones Font Book comes with, like Fun and Web, start unchecked, and smart collections stay behind. To import collections from another Mac, click **Choose Other Collections** and pick their `.collection` files, from Library/FontCollections in that Mac’s home folder.

### Importing many fonts

Cicero copies the files into your Fonts folder, or into [Cicero’s Library](activating.md#ciceros-library) with **Install fonts into Cicero’s Library** on. In the Library, only active fonts need a second copy in your Fonts folder. You can see where the files went after the import and in **Preferences → General**.

### Importing again

An import only adds, so importing twice changes nothing. A folder you already have gets the fonts it’s missing, and a smart folder you already have stays as it is. Cicero saves your setup first, in `~/Library/Application Support/Cicero/Backups`.

## Turn a font on

Click the switch next to a family. It’s on in every app as soon as the switch settles and the message says so, like “Inter activated”. To learn how Cicero turns fonts on, and the choices you have, see [Activating fonts](activating.md).

## Choose light or dark

Cicero follows macOS. To choose for Cicero alone, open **Cicero → Preferences** (⌘,), click **General** and pick **System**, **Light** or **Dark** next to **Appearance**.

## Close Cicero’s windows

Closing Cicero’s windows doesn’t quit it, so app folders keep working. Click Cicero in the Dock to open its window again.

You can keep Cicero out of the Dock: open **Preferences → General** and set **Dock and menu bar** to **Hide Dock Icon**. Cicero then has an icon in the menu bar, and is in the Dock and the app switcher only while one of its windows is open. To see its window again, click that icon, or open Cicero from the Applications folder or with Spotlight.

To have Cicero in the Dock and in the menu bar at the same time, choose **Show Both**.

## Keep Cicero up to date

Cicero checks for new versions each time it opens and every 4 hours while it stays open. It downloads a new version in the background and installs it when you quit Cicero, or when you click **Restart to Update** at the bottom of the sidebar.

- To check now, choose **Cicero → Check for Updates** or click **Check Now** in **Preferences → General** under **Updates**
- To try upcoming changes early, open **Preferences → General** and switch **Update track** from **Stable** to **Nightly**. Switch back to **Stable** anytime. The track you choose stays when Cicero updates itself. A different version you download with your browser sets it again: **Nightly** for a nightly, **Stable** for a stable version. Cicero recognizes it by the mark macOS puts on downloads, so a copy without the mark keeps your track
- To stop checking by itself, turn off **Check for updates automatically** in the same place. It’s on at first. With it off, Cicero only checks when you choose **Check for Updates**
- To choose each time whether to install a new version, turn off **Install updates automatically** in the same place. It’s on at first.

Updates come from Cicero’s [releases page on GitHub](https://github.com/opr-inzn/cicero/releases). Choose **Help → What’s New in Cicero** to see what changed in the current version, or **Help → Version History** for [what changed in each version](version-history.md).

## Get help

- **Help → Cicero Help** opens this guide.
- **Help → Report an Issue on GitHub** opens a new issue on GitHub, and **Help → Report an Issue by Email** a new email.
- To see which version you have, choose **Cicero → About Cicero**.
