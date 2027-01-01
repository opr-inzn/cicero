# Roadmap

Features that could come next, roughly in order, with how each could work and what’s still open. Nothing here is promised, and the order changes as Cicero does. What’s already shipped is in the [changelog](../CHANGELOG.md).

## Next

### A shared library for teams

**What.** Sync is built for one person with several Macs: everyone who joins shares everything, including tags, notes, the Trash and which fonts are on. A studio needs one shared place for its fonts while each person keeps their own setup.

**How.** Start with a library that most people can only read – one person manages the fonts and everyone else gets them. The cloud service or file server already controls who can write to the folder, so Cicero needs no accounts and no server of its own. Then, in order:

- Which fonts are on stays per person. A project folder can be offered to everyone, and each person turns it on when needed.
- Tags, ratings, notes and folders come in two kinds: the team’s, and your own private ones.
- Rights: who may add, replace and delete fonts. Without them, Move to Trash removes a font for you only.
- People, not only Macs: who added, changed or deleted a font, and when.
- One person chooses between conflicting versions of a font, and everyone else sees the decision.
- A history of deleted and replaced fonts so someone else’s deletion can be undone.
- Seat tracking – how many people may use a font and who does – together with the Vault.

**Open.**

- Keeping your personal library and a team library side by side (Cicero has one Library today).
- Whether a read-only Mac can write its own sync file, or needs a separate place outside the shared folder.
- What happens to active fonts when someone leaves the team or loses access to the folder.
- How many Macs one shared library can support before reading everyone’s sync files slows down.

### Vertical text and vertical OpenType features

**What.** View and edit East Asian sample text top-to-bottom (right-to-left columns), and turn on the vertical OpenType and AAT features (such as vertical alternates, kana alternates and vertical spacing) that Cicero hides today because samples are horizontal only.

**How.**

- Add a horizontal/vertical toggle to the font page’s sample bar when a font has vertical metrics or vertical features.
- Lay out the sample text in right-to-left vertical columns when vertical mode is on, adapting leading, tracking, alignment and height sizing for columns.
- Show vertical OpenType and AAT features in the **Features** panel when vertical mode is active, with vertical before-and-after previews.
- Show vertical advance and vertical origin in the glyph popover when a font defines them.

**Open.**

- Whether vertical mode is saved per family or per font page session, and whether grid and list cards should offer it too.
- Whether vertical features stay hidden while text is horizontal, or appear disabled with a hint to switch to vertical text.
- Whether macOS’s built-in vertical text editing handles input methods (IME) and changed-glyph accents reliably, or whether vertical mode needs a custom text view.

### Copy or move a location to the Fonts folder?

**What.** A location’s right-click menu has **Copy to Cicero’s Library** and **Move to Cicero’s Library**, but only while **Install fonts into Cicero’s Library** or sync is on. With both off, a location has neither. It would mainly help people who want to keep the fonts but remove the location, like an old download folder or an external drive.

**How.** Keep one pair of commands that follows the setting, as imports do: with both off, they become **Copy to ~/Library/Fonts** and **Move to ~/Library/Fonts**.

**Open.**

- Whether it’s worth it: fonts in a location already work where they are, also in Microsoft Office when that option is on.
- How to keep inactive fonts off: macOS turns on every font that lands in the Fonts folder.
- What to do with equal file names, as the Fonts folder has no folder for each family.

### Vault

**What.** A place for font licenses and the extra files foundries send that Cicero can’t activate: license PDFs, receipts, web fonts (WOFF and WOFF2) and foundry ZIPs. One family can have several licenses, one per client – for instance, all 12 styles for one client and 2 styles of an older version for another. Today, dropping a web font only says Cicero can’t use it, and licenses live in tags and notes.

**How.**

- **Vault** appears in the sidebar’s Library section, listing licenses grouped by owner. Each license records an owner, name, license kinds (Desktop, Web, App, Trial, Other), project or domain, a date, an end date, a note, its files and the styles it covers.
- Dropping files or a ZIP on Vault (or clicking **Save in Vault** on the web-font notice) copies the files into `~/Cicero/Vault/Owner/License` without touching the originals, unpacks ZIPs, guesses kinds from file types (OTF → Desktop, WOFF2 → Web) and links each font file to its style in the library, style by style, not by family.
- A license’s page shows its details, the styles it covers alongside the library’s version of each, and its files with Quick Look and Show in Finder.
- The Info panel lists a family’s licenses with their owners and how many styles each covers, marking partial licenses rather than showing only “Licensed”.
- Vault fonts stay separate from the library: never scanned, activated, or touched by Conflicts, Replace or Move to Trash. Deleting a license moves its files to the Trash, with Undo.
- **Back Up Library** adds **Include the Vault**, on by default, with its file count and size: the license PDFs are the proof.

**Open.**

- Whether to keep a ZIP alongside its unpacked files (preserving everything as received, at twice the disk space).
- Whether one Vault item in the sidebar is enough, or each owner should get its own item.
- Whether the font page’s Styles list should show whom each style is licensed for.
- Whether Cicero should read metadata inside WOFF/WOFF2 files to link them, or link web fonts via the desktop fonts beside them.
- Later, not in the first version: activating a license’s own older font version through **Use Copy from**, and exporting one owner’s files for a developer or printer. Installing fonts from the Vault stays out until then, since an old version could replace a newer one.

## Not planned

- Buying, subscribing to or renting fonts inside Cicero, and hosted team servers with accounts. Cicero has no accounts; sync uses the folder and service you choose.
- A Windows version, or Intel Mac support. Cicero requires macOS 15 or later on Apple silicon.
