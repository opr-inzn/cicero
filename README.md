# Cicero

![Cicero’s window: All Fonts as a grid of tiles, each family previewed in itself, with the sidebar on the left](docs/screenshot.png)

**[Download the latest version](https://github.com/opr-inzn/cicero/releases/latest/download/Cicero.dmg)** · [Try the nightly](#try-new-features-first) · [Help](help/README.md) · [Version history](help/version-history.md) · [Roadmap](docs/ROADMAP.md) · [Contributing](CONTRIBUTING.md) · Requires macOS 15 or later on Apple silicon.

A font manager for macOS. Browse every font on your Mac and in your font folders, try them out, and turn them on only when you need them.

## What it does

### Browse and compare

- **[List or grid](help/browsing.md#choose-a-view).** Every family is previewed in its own letters, with your text at the size you like.
- **[Font pages](help/browsing.md#open-a-font-page).** Type a sample, see every style and glyph, and try OpenType features and variable axes.
- **[Search](help/browsing.md#search).** Find fonts by name, foundry, designer or kind: “variable sans” finds the variable sans serifs.
- **[Compare](help/browsing.md#compare-fonts).** Put fonts on a shared baseline or draw them over each other.
- **[Similar fonts](help/browsing.md#find-similar-fonts).** See which fonts in your library look most like the one you picked.
- **[Languages and characters](help/character-sets.md).** Find the fonts that support a language, a character set or any text you paste.

### Turn fonts on and off

- **[One switch](help/activating.md#how-activation-works).** Turn on a style, a family or a whole folder, for good or [until Cicero quits](help/activating.md#turn-a-font-on-just-for-now).
- **[Fonts in a document](help/activating.md#turn-on-the-fonts-a-document-uses).** Drop a PDF, InDesign, Illustrator or Photoshop file on the window to see its fonts and turn on the ones that are off.
- **[Adobe apps](help/activating.md#fonts-documents-open-in-adobe-apps-use).** Cicero can turn on the fonts a document needs when you open it, without a plugin.
- **[App folders](help/activating.md#turn-fonts-on-with-an-app).** Keep a folder’s fonts on only while a certain app is open.

### Organize

- **[Locations](help/organizing.md#locations).** Add the folders your fonts are in, on your Mac, a disk or a server. The files stay where they are.
- **[Folders and smart folders](help/organizing.md#folders).** Group fonts by hand, or with rules that keep a folder current.
- **[Tags](help/organizing.md#tags), [ratings](help/organizing.md#ratings) and [notes](help/organizing.md#notes).** Mark favorites, clients or licenses, and find them again.
- **[Conflicts](help/problems.md).** Find and fix duplicates and missing or damaged files.

### Move and share

- **[Import](help/getting-started.md#coming-from-fontexplorer-x-fontbase-or-font-book).** Bring your setup over from FontExplorer X, FontBase or Font Book.
- **[Sync across Macs](help/activating.md#sync-across-macs).** Use the same fonts, folders, tags, ratings and notes on all your Macs, through a shared folder you choose.
- **[Export and backup](help/export-and-backup.md).** Copy fonts into a folder or ZIP archive, or save your whole setup in one file.
- **[Terminal and AI agents](help/command-line.md).** Find, check and activate fonts with the `cicero` command or its MCP server.

The [user guide](help/README.md) explains everything in detail.

## Try new features first

Nightly versions have the newest features and fixes before the next stable version, with a new one most days. They’re less tested, so expect a rough edge now and then.

In Cicero, open **Preferences → General** and set **Update track** to **Nightly**. You can switch back to **Stable** anytime. If you don’t have Cicero yet, download the newest nightly from the [releases page](https://github.com/opr-inzn/cicero/releases).

If something breaks or feels wrong, [open an issue](https://github.com/opr-inzn/cicero/issues/new/choose). Reports from nightly users help fix problems before they reach everyone.

## Help wanted: fonts beyond Latin

Cicero has mostly been tried with Latin fonts, and a lot of it still assumes them. Family names in your Mac’s language, the Cyrillic and Greek coverage sets and the 780 languages of the Character Toolbox reach further. But the samples the previews start with are Latin, and the classifications Cicero reads from the shapes of letters only measure Latin ones. Cicero doesn’t support vertical writing yet: text is always set horizontally, so the Features panel leaves out vertical features, like the vertical forms of Japanese and Chinese fonts.

If you work with Arabic, Hebrew, Devanagari, Thai, Chinese, Japanese, Korean or any other script, your help would be very welcome. Try Cicero with your fonts and [open an issue](https://github.com/opr-inzn/cicero/issues/new) for anything that looks wrong or is missing: a preview that shows the wrong script, text that runs the wrong way, glyphs grouped in a way that makes no sense for your script, or a coverage set you’d need. Sample fonts, sample texts and pull requests are welcome too: see [Contributing](CONTRIBUTING.md).

## Help wanted: translations

Do you speak German, French, Spanish or Italian? [Review Cicero’s translations](https://cicero.maximilianinzinger.com/translations/) in your browser: approve the texts that read well, correct the ones that don’t, and click **Submit review**. You don’t need an account, and even one correction helps. To help with another language, [open an issue](https://github.com/opr-inzn/cicero/issues/new).

## Contributing

Bug reports, sample fonts, sample texts, ideas and pull requests are all welcome. [CONTRIBUTING.md](CONTRIBUTING.md) says how: open an issue before a larger change, open pull requests against `main`, and say how you tested.

## Roadmap

Coming next: a **shared library for teams**. After that, **vertical text** for East Asian fonts, and a **Vault** for your font licenses. How they could work and what’s still open is in the [roadmap](docs/ROADMAP.md).

## Privacy

Cicero has no accounts or ads. It goes online by itself for two things, and you can turn off both in **Preferences → General**:

- **Usage statistics.** Cicero sends [TelemetryDeck](https://telemetrydeck.com) a few facts, like its version, your macOS version and your Mac’s languages, when it opens, and a short note after a crash or freeze. It never sends your name, your files or which fonts you have.
- **Updates.** Cicero checks GitHub for new versions.

If you turn on [Sync across Macs](help/activating.md#sync-across-macs), your fonts and sync files go in a shared folder you choose, and anyone with access to that folder can read them.

[Privacy](help/privacy.md) lists everything Cicero sends and when.

## Credits

- Language data: [Hyperglot](https://github.com/rosettatype/hyperglot) by Rosetta, Apache License 2.0.
- Character sets: [Latin S–XL](https://github.com/koeberlin/Latin-Character-Sets) by Christoph Koeberlin (MIT), [Adobe Latin](https://github.com/adobe-type-tools/adobe-latin-charsets) by Adobe (MIT), the [Google Fonts glyph sets](https://github.com/googlefonts/glyphsets) (Apache License 2.0), and Unicode block data from the [Unicode Character Database](https://www.unicode.org/ucd/) (Unicode License V3).
- Order of Latin, Greek and Cyrillic letters: the glyph names, categories and scripts of [GlyphsInfo](https://github.com/schriftgestalt/GlyphsInfo) by Georg Seifert, BSD 3-Clause License.
- Updates: [Sparkle](https://sparkle-project.org).
- Typefaces: [Mischief](https://www.lucasportron.com) by Lucas Portron and [ABC Areal](https://abcdinamo.com/typefaces/areal) by Dinamo.

Cicero is released under the [MIT License](LICENSE). The bundled data keeps its own licenses, included in the app: Hyperglot’s in [Languages-LICENSE.txt](Resources/Languages-LICENSE.txt), and the character set sources’ (MIT, Apache License 2.0 and Unicode License V3) in [CharacterSets-LICENSES.txt](Resources/CharacterSets-LICENSES.txt), and GlyphsInfo’s in [GlyphsInfo-LICENSE.txt](Resources/GlyphsInfo-LICENSE.txt). Sparkle comes with its own license.
