# Troubleshooting

[Cicero Help](README.md) › Troubleshooting

## An app doesn’t see a font

Go through these in order:

1. **Is the font on?** Find it in Cicero and look at its switch. A family tagged **Partly Active** has some styles off; open its font page to see which.
2. **Is it on in every app?** A font tagged **Proofing** or with an app’s name is on in that app only (see [Fonts in Adobe apps’ folders](activating.md#fonts-in-adobe-apps-folders)). Click its switch to turn it on everywhere. One tagged **Adobe Fonts** with its switch halfway is on in Adobe apps only: turn it on in Creative Cloud to use it everywhere (see [Adobe Fonts](activating.md#adobe-fonts)).
3. **Was it on just for a while?** Fonts turned on temporarily go off when Cicero quits. Fonts from an [app folder](activating.md#turn-fonts-on-with-an-app) are only on while one of the folder’s apps is open and Cicero is running.
4. **Is it Microsoft Office?** Office apps, like Word and PowerPoint, only use fonts copied into your Fonts folder, and only from the second time they open after the font went on. See [Fonts in Microsoft Office](activating.md#fonts-in-microsoft-office).
5. **Restart the app.** Most apps see a font as soon as Cicero turns it on, but some only read the font list when they open.
6. **Look in Conflicts.** A font used from a disk that’s unplugged, a file that’s gone, or an older copy of the same font on twice can all keep the right font from showing. See [Conflicts](problems.md).
7. **Clear the font caches**, as below, and restart your Mac.

## Clear the font caches

macOS and some apps keep lists of fonts that can go stale after fonts change. Fonts then don’t show up in apps, show up twice, or look wrong. Clearing the caches makes the lists get rebuilt. You may need to restart your Mac afterwards.

1. Choose **Fonts → Clear Font Caches**, or click **Clear** next to **macOS, Adobe and Office font caches** in **Preferences → General**.
2. Check the caches to clear:
   - **macOS (your account):** removes your account’s font caches and restarts the font service.
   - **macOS (all users):** the same for every account on the Mac. It needs an administrator password.
   - **Adobe apps:** moves the font caches Adobe apps keep to the Trash, and says how big they are. Quit Adobe apps first; while one is open, this says “Quit” and the app’s name, and you can’t check it.
   - **Microsoft Office:** moves Office’s font caches to the Trash. macOS 15 and 26 ask for your permission before Cicero looks inside Office’s folders. macOS 27 doesn’t ask and may refuse; Cicero then says so, and you can manage access in **System Settings → Privacy & Security**. Quit Office apps first.
3. Click **Clear**.

The apps rebuild their caches the next time they open. Clearing the macOS caches makes macOS forget the fonts Cicero uses where they are, so Cicero turns them on again right away, as they were. Afterwards, Cicero rebuilds its own font list. When you cleared the macOS caches, Cicero offers **Restart Now**, because apps that are open keep using the old caches until you restart your Mac.

## Rescan or rebuild the library

Cicero follows changes by itself: it looks again when fonts are turned on or off, by any app, when files come or go in your locations, and when you come back to Cicero after a while. If its list still looks out of date:

- **Fonts → Rescan Library** (⌘R) looks through your fonts again. It’s quick, because Cicero remembers what it read from each file.
- **Fonts → Rebuild Library** forgets what Cicero remembered and reads every font file again. It takes longer. Use it when a font’s details look wrong.

## A font won’t turn off

- Fonts that come with macOS, fonts installed for all users, fonts that come with an app, and Adobe Fonts from Creative Cloud can’t be turned off in Cicero. See [Fonts Cicero can’t turn off](activating.md#fonts-cicero-cant-turn-off).
- Fonts in some app folders, like InDesign’s, stay on in that app, because Cicero can’t move files out of those folders. See [The three-position switch](activating.md#the-three-position-switch).
- If a message says Cicero couldn’t deactivate a font, check that you can change the folder its file is in, then try again.

## Where did my font file go?

Turning a font off leaves a file in your Fonts folder where it is. Files that were in an app’s font folder are in Cicero’s **Inactive** folder, `~/Cicero/Inactive`. To find a font’s file, right-click the family and choose **Reveal in Finder**.

When you choose another copy with **Use Copy from**, a copy Cicero had installed goes to the Trash if the original is still there. The original stays where it was.

See [Turn fonts off](activating.md#turn-fonts-off).

## Questions and answers

### Does Cicero change my font files?

No. Cicero never edits a font file. It can copy or move files into Cicero’s Library or your Fonts folder, depending on **Install fonts into Cicero’s Library** in **Preferences → General**. Active Library fonts have a copy in your Fonts folder. Turning off a font from an app’s own font folder moves the file into Cicero’s Inactive folder.

### What happens to my fonts when I quit Cicero?

Fonts you turned on stay on, whether Cicero copied them or uses them where they are. Fonts you turned on temporarily go off. App folders stop following your apps until Cicero opens again; fonts already on for an open app stay on until then, or until you log out.

### A font in my Fonts folder shows as Inactive

That’s right: its file is still in a Fonts folder, but it’s turned off in macOS, by Cicero or by Font Book. Turn it on in Cicero and Cicero turns it on where it is.

### Which file formats does Cicero read?

OpenType and TrueType fonts (`.otf`, `.ttf`), font collections (`.ttc`, `.otc`) and Mac datafork fonts (`.dfont`).

Web fonts (`.woff`, `.woff2`) are made for websites, and Adobe apps can’t use them, so Cicero leaves them out. One that’s on already stays on, but Cicero doesn’t list it: to turn it off, take it out of the Fonts folder in your Library. Nor does Cicero read PostScript Type 1 fonts, which Adobe apps no longer support either. Use the OpenType or TrueType versions of these fonts instead.

### A folder in iCloud Drive looks empty in Cicero

Files that are kept only in iCloud aren’t on your Mac, and Cicero skips them so it doesn’t download them by reading them. The browser says how many there are: click **Download** to bring them down, and Cicero lists them. See [Folders in the cloud](organizing.md#folders-in-the-cloud-icloud-drive-dropbox-google-drive).

### Where do I find…?

- **Moving to a new Mac:** make a backup with **Include font files** checked and restore it there. See [Export, backup and restore](export-and-backup.md).
- **Where Cicero keeps its data:** see [What Cicero keeps on your Mac](privacy.md#what-cicero-keeps-on-your-mac).
- **Fonts tagged System:** they come with macOS and are always on. See [System Fonts](organizing.md#system-fonts).
- **A language that doesn’t display correctly:** see [How Cicero decides a font supports a language](character-sets.md#how-cicero-decides-a-font-supports-a-language).
- **Reporting a bug or asking a question:** see [Get more help](README.md#get-more-help).

### Cicero quit unexpectedly or stopped responding. What now?

The next time you open Cicero, it asks if you want to send a problem report. Click **Send by Email**, and your mail app opens a new email with the report attached. Read it if you like, say what you did before the problem, and send it. The report goes out only if you send it. Click **Don’t Send**, and Cicero deletes it. While **Share usage statistics** is on, Cicero also sends a short note about the crash or freeze by itself, without the report, your files or your fonts. See [Problem reports](privacy.md#problem-reports).
