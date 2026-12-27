# Roadmap

Features that could come next, roughly in the order they'd come, with how each could work and what's still open.
Nothing here is promised; the order changes as Cicero does. What's done is in the [changelog](../CHANGELOG.md).

## Next

### A shared library for teams

**What.** Sync is made for one person with several Macs: everyone who joins a library shares all of it, also tags, notes,
the Trash and which fonts are on. A studio needs one place for its fonts, while everybody keeps their own setup.

**How.** Start with a library that most people can only read. One person looks after the fonts, everyone else gets
them. The cloud service or file server already decides who may write to the folder, so Cicero needs no accounts and no
server of its own. Then, in this order:
- Which fonts are on stays with each person. A set of fonts for a project can be offered to everyone, and each person
  turns it on.
- Tags, ratings, notes and folders come in two kinds: the team's, and your own that nobody else sees.
- Rights: who may add, replace and delete fonts. Without them, Move to Trash takes a font out for yourself only.
- People, not only Macs: who added, changed or deleted a font, and when.
- One person decides between two versions of a font. The others see which one was chosen.
- A history of deleted and replaced fonts, so someone else's deletion can be taken back.
- Licenses: how many people may use a font and who does, together with the Vault.

**Open.**
- Your own library and the team's side by side: Cicero has one Library today.
- Whether a read-only Mac can write its own sync file, or needs a place outside the shared folder for it.
- What happens to fonts that are on when someone leaves the team or loses access to the folder.
- How many Macs one library can hold before reading everyone's sync files gets slow.

### Copy a location to Cicero's Library

**What.** Locations stay on each Mac and don't sync, only the fonts in Cicero's Library do. Bringing a whole location
over means adding its files by hand today.

**How.** "Copy to Cicero's Library" in a location's right-click menu. It works like adding the files: Cicero shows how
many fonts and how much space it takes, asks about fonts the library already has, and shows the progress. The originals
stay where they are, and fonts that are on stay on.

**Open.**
- Which copy is on afterwards when a font was on in the location: the library's copy, or the original as before.
- Whether the location stays in the sidebar, or Cicero offers to take it out so its fonts aren't listed twice.
- Whether its subfolders become folders in Cicero.

### Sync fonts from your own folders

**What.** Include selected fonts from a location without having to manage a separate Library copy by hand.

**Open.**
- Should each location be included separately, and should Cicero follow edits to the original?
- If a disk goes away, how long should the other Macs keep a copy? How should a real deletion be distinguished
  from an unavailable folder?

### Sync: choose row by row when joining

**What.** When a Mac joins a synced library and ratings, notes or other items differ, Cicero lists the differences and
asks once which version wins for all of them. Choosing for each row would let you keep one Mac's rating and the other
Mac's note.

**How.** Give each row the same choices as the columns, This Mac and Other Mac (or Other Macs).
Keep the column choices so a long list needs no extra clicks.

**Open.**
- Which version is chosen for each row at first.
- Whether it is worth it: the question normally comes once per Mac, and single ratings and notes can be changed later.

### Fonts from your own folders in Microsoft Office

**What.** Fonts in Cicero's Library get a copy in the Fonts folder while they're on, so Microsoft Office sees them. Fonts
in a folder you added as a location are turned on where they are, and Office doesn't find them there.

**How.** A location's fonts that are on for good get the same kind of copy, for each location you choose. This is off at
first. The font in its folder stays the original.

**Open.**
- Someone who works on a font in such a folder sees each change right away today. A copy has to follow the original at
  once, or stay out of the way there.
- Folders on a server or another disk: copying takes time and space, and the copy may outlive the folder.

### Preview the version that will turn on

**What.** When a font with several versions is off, Cicero shows the first one, but turns on the one that was last on.
The list, the grid, the font page and `cicero status` should show that one too.

**Open.**
- How to do this without slowing down the list in a large library.

### Cases to check

- Importing a single face from a collection can select the entire file. Decide how to represent that choice.
- Preserve unknown fields when reading and saving version 4 user data.
- Undoing an addition can remove an item edited outside the undo stack. Check for newer edits first.

### Vertical text and vertical OpenType features

**What.** Let people view and edit East Asian sample text top-to-bottom (right-to-left columns), and turn on vertical OpenType and AAT features (`vert`, `vrt2`, `vkna`, `vhal`, `vpal`, `valt`, `vkrn`, `vrtr`, `vchw`, vertical kana alternates, and vertical Roman placement) that Cicero hides today because samples are horizontal only.

**How.**
- Add a writing-direction toggle (horizontal or vertical) on the font page's sample bar, shown when a font has vertical metrics (`vhea`/`vmtx`) or vertical features.
- Lay out the sample editor vertically when vertical mode is on (`NSTextView` vertical layout orientation, `kCTVerticalFormsAttributeName`, and right-to-left column flow), and adjust line height, tracking, alignment, and height sizing for columns instead of horizontal lines.
- Unhide the vertical feature tags and AAT types in `FontFeatures` when vertical mode is active (or show them under a Vertical section in the Features panel).
- Render vertical feature previews in `FeatureSamples` with vertical glyph forms so each vertical checkbox can show its before/after sample.
- Show vertical advance and vertical origin (`vmtx`/`VORG`) in the glyph popover when a font defines them.

**Open.**
- Whether vertical mode is saved per family, per font page session, or also offered in the browser's grid and list cards.
- Whether vertical features stay hidden while the sample is horizontal, or appear disabled with a note to switch to vertical text.
- How TextKit 2 handles vertical `NSTextView` editing, input methods (IME), and accent marks for changed glyphs, or whether vertical mode needs a dedicated CoreText view or TextKit 1 fallback.

### Vault

**What.** A place for your fonts' licenses and the files that come with them that Cicero can't use: license PDFs,
receipts, web fonts (WOFF and WOFF2) and the ZIP a foundry sends. One family can have several licenses, one for each
client: Söhne for one client with all 12 styles, and for another with only 2 styles of an older version. Dropping a web
font now only says Cicero can't use it, and licenses are kept only as tags and notes.

**How.**
- Vault is an item in the sidebar's Library section, listing licenses grouped by owner. A license has an owner (a name
  you type, with the ones used before suggested), a name, kinds (Desktop, Web, App, Trial, Other), a project or domain,
  a date, an end date, a note, its files and the styles it covers.
- Dropping files or a ZIP on Vault, or Save in Vault on the web font toast, opens a sheet. Cicero copies the files into
  ~/Cicero/Vault/Owner/License (it never moves the originals), unpacks a ZIP, guesses the kinds from the files (OTF
  gives Desktop, WOFF2 gives Web) and links each font file to its style in the library, style by style, not by family.
- A license's page shows its details, the styles it covers with the library's version beside each, and its files, with
  Quick Look and Show in Finder.
- The Info panel lists a family's licenses, each with its owner and how many of the styles it covers, never only
  "Licensed". A license that covers only some styles is marked.
- The Vault's fonts aren't in the library: not scanned, listed or turned on. Conflicts, Replace and Move to Trash never
  touch them. Deleting a license moves it and its files to the Trash, with Undo. Files stay exactly as they came.
- Back Up Library gets "Include the Vault", on by default, with its count and size: the license PDFs are the proof.

**Open.**
- Whether a ZIP is kept too, next to its unpacked files, so everything stays as it came, at twice the space.
- Whether one Vault item is enough, or each owner gets its own sidebar item.
- Whether the font page's styles table shows whom each style is licensed for.
- Whether Cicero can read the names in WOFF and WOFF2 files to link them, or links web fonts through the desktop fonts
  next to them.
- Later, not in the first version: turning on a license's own version of a font for an old job (through Use Copy
  From), and exporting one owner's files for a developer or a printer. Installing fonts from the Vault stays out until
  then, since an old version could replace a newer one.

## Not planned

Buying fonts inside Cicero, font subscription and rental services, and team servers with accounts.
Cicero has no accounts. Sync uses the folder and service you choose.

A version for Windows, and a universal app for Macs with Intel processors: Cicero runs on macOS 15 or later on Apple
silicon only.
