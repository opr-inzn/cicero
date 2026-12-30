# Browsing and previewing

[Cicero Help](README.md) › Browsing and previewing

## Choose what to show

Click an item in the sidebar, like **All Fonts**, a location or a folder, and the browser shows its families. To see the fonts of several items at once, ⌘-click or ⇧-click them; see [Select several items](organizing.md#select-several-items).

### Names in your language

A font can name its family in other languages too, as many Japanese, Chinese and Korean fonts do. When it has a name in your Mac’s language, the first in **System Settings → General → Language & Region**, Cicero shows the family by that name and sorts it by it: Hiragino Sans is ヒラギノ角ゴシック on a Mac in Japanese. With English first, families show by their own names. The **Family** row in the [Info panel](#see-a-fonts-details) has the family’s own name, and searching finds either.

## Choose a view

Use the switcher at the left of the toolbar. Every view shows each family in its own fonts and has an on/off switch for it.

### List

One row per family, under column headers:

| Column | Shows |
| --- | --- |
| Status | The family’s on/off switch |
| Name | The family name, the color of its [tag](organizing.md#tags), and a status tag when it isn’t simply on or off (see [Status tags](#status-tags)) |
| Preview | A sample in the font |
| Styles | How many styles the family has |
| Classification | Serif, Sans Serif, Script and so on, from what the font says, the shapes of its letters, or its name (see [Classifications](organizing.md#classifications)) |
| Foundry | Who made it |
| Location | The locations in the sidebar that hold the family (hidden at first) |
| Designer | Who designed it, as its files credit |
| Version | The version number of its fonts |
| Year | When it came out, as near as its files say: the earliest year in its copyright notice, like 2014 for “© 2014–2021”, else the year its files were made (hidden at first) |
| Rating | The stars you gave the family (see [Ratings](organizing.md#ratings); hidden at first) |
| Latin S–XL | The largest of Latin S, M, L and XL the family has every character of |
| Adobe Latin | The largest Adobe Latin set it has, like “AL 3” |
| GF Latin, GF Cyrillic, GF Greek | The largest Google Fonts set of that script it has, like “Plus” (hidden at first) |
| A single character set | Any other set: a Unicode block, GF Latin African or one of your own. A checkmark when the family has all of it, “12 missing” when it lacks a few, nothing when it has none of it (hidden at first) |
| Date Added | When the font arrived on your Mac (hidden at first) |
| Format | OTF for PostScript outlines, TTF for TrueType outlines (OTC and TTC in a font collection), read from the font, whatever the file’s name ends with (hidden at first) |

- **Sort:** click a column header. Click it again to reverse the order. A character set column sorts by the largest set a family has, or by how many of the set’s characters it has. In the grid too, **Sort** in the toolbar and **View → Sort By** sort by name, date added, foundry, year, rating, status, number of styles or format.
- **Show or hide columns:** right-click the headers. The character set columns are under **Coverage** in that menu: Latin S–XL, Adobe Latin, the GF sets and the Unicode blocks, then your own sets. Status and Name always show.
- **Show the styles:** click the arrow next to a family to list its styles under it. To show the styles of every family, choose **View → Expand All** (⌥⌘→) or ⌥-click an arrow. **View → Collapse All** (⌥⌘←) hides them again.
- **Select several styles:** ⌘-click or ⇧-click styles, also from different families, to activate, compare, add to a folder or move them to the Trash together.
- **Preview Pane:** choose **View → Show Preview Pane** (⇧⌘P), or turn on **Preview Pane** in the right-click menu of the headers, to see the selected fonts big under the list: every style of a selected family, or only the styles you selected. The pane has its own **Size** in [Preview Options](#change-the-preview-text-and-size), and shows the preview text from there. Each sample keeps to one line at first. To show long samples on more lines, turn off **Single Line** there. Drag the line above the pane to change its height. It snaps lightly at half the window, and dragging it to the bottom closes the pane. You can also drag a font to the bottom of the list to show it in the pane.
- **Move a column:** drag its header. Status and Name stay first.
- **Resize a column:** drag the line to the right of its header. Double-click the line to make the column as wide as its contents. **View → Fit Columns to Window** (⌘0) makes all columns fit.

Cicero remembers the columns you show and their widths. When the window gets narrow, for example with the Info panel open, the preview gives way first, then the other columns. When they can’t get any narrower, scroll sideways.

### Grid

One tile per family, with a large sample (“Aa Gg 123”, or your own preview text), the name, with the family’s stars at the right if you’ve [rated](organizing.md#ratings) it and a note symbol if it has a [note](organizing.md#notes), what the family’s styles span, like “9 Weights · 3 Widths” or “8 Weights · 16 Styles”, and, at the bottom right, what kind of fonts it has, like “OTF” or “TTF”, read from the font, as in the Format column. A variable family has a small symbol of sliders next to it (see [Status tags](#status-tags)). Hold the pointer over the caption to read all of it.

The tiles fit the type: **Size** in [Preview Options](#change-the-preview-text-and-size) makes it bigger or smaller, and the tiles grow and shrink around it. Every font is at the size you chose: the tiles are as wide as the fonts in your library need, monospaced and wide fonts included, and they keep that width in every list and search, so the rows don’t change as you click from one to the next. Only the widest few, like fonts with long swashes or very extended ones, are drawn a little smaller, and they still grow and shrink with the rest. With the Info panel open, every sample is a little smaller, all alike, so the tiles keep their places, and **Size** in Preview Options says how big they are then, like 37 pt for 48; closing the panel brings back your size. Small type gives low tiles, up to five in a row; bigger type gives fewer, bigger tiles, down to one in a row, as wide as your preview text needs. The letters sit on one line across all the tiles, centred in them. However many tiles are in a row, they fill the window’s width, and wider tiles are taller. Opening the Info panel makes them narrower, not fewer.

The grid is the view Cicero starts with.

### Status tags

Small capsules next to a family’s name tell you more about its state:

| Tag | Means |
| --- | --- |
| System | Installed with macOS |
| Partly Active | Some of its styles are on, others aren’t |
| Proofing (or an app’s name) | On only in Adobe apps (or that app), from a folder they load by themselves, where type designers put fonts to test them. See [Fonts in Adobe apps’ folders](activating.md#fonts-in-adobe-apps-folders) |
| Adobe Fonts | From Adobe Fonts, managed in Creative Cloud: on in every app, or in Adobe apps only when its switch sits halfway. See [Adobe Fonts](activating.md#adobe-fonts) |
| Temporary (with a clock) | On until Cicero quits, all of the family or some of its styles. Expand the family in the list to see which. See [Turn a font on just for now](activating.md#turn-a-font-on-just-for-now) |
| App Folder (with an app) | On while its app is open, all of the family or some of its styles. See [Turn fonts on with an app](activating.md#turn-fonts-on-with-an-app) |

A small gray symbol of sliders marks a variable family: next to the format at the bottom right of a tile, and in the **Format** column of the list, which is hidden at first. Hold the pointer over it to see its axes, like “Variable: Weight, Width, Optical Size”, and move them with [Axes](#try-variable-axes) on its font page.

## Search

Type in the search field in the toolbar. Cicero shows the families in the current sidebar item whose name, foundry or [note](organizing.md#notes) has a word that begins with what you type, or the name, PostScript name, designer or vendor ID of one of its styles. So **am** finds American Typewriter, but not every family from a foundry with “am” inside its name. When no word begins with what you type, Cicero looks inside the words of names too, so **vetica** still finds Helvetica. Spaces, hyphens, underscores and dots in names don’t have to be typed: **sourcetype** finds Source Type, from four letters on.

As you type, the search field suggests up to eight families whose names begin with it, or have a word that does, each with “Aa” in its own letters. Choose one to search for its whole name: that family is selected and brought into view.

You can also search for what kind of family it is, whatever it’s called:

| Type | To find |
| --- | --- |
| **variable** | Variable fonts |
| **mono** or **monospaced** | Monospaced fonts |
| **italic** | Families with italics |
| **serif**, **sans**, **script**, **ornamental**, **symbol** or a classification of your own | Families in that classification. **handwriting** finds scripts too, and **dingbats** symbols |
| **slab** | Slab serifs, as their fonts say |
| **display** or **text** | Families made for large or small sizes: their names say so, like Display, Headline or Poster and Text, Caption or Micro, or they’re variable fonts with an optical size axis. **display** finds ornamental families too |
| **condensed**, **compressed**, **narrow**, **compact** or **slim**, and **extended**, **expanded** or **wide** | Families with styles narrower or wider than normal |
| A tag | Families with that tag |
| **otf**, **ttf**, **ttc**, **otc** | Families with fonts in that format, as the **Format** column shows it |

Words find the families that match each of them, so **variable sans** shows the variable sans serifs, and **inter variable** shows Inter if it’s variable. A word like these finds a family by what it is, by its name and its styles’ names, and by your note, but not by its foundry, designer or PostScript names: **mono** shows monospaced fonts and fonts with Mono in their names, not every font from Monotype.

Search for a style, like **italic**, **bold**, **light** or **condensed bold**, and the previews show it: each family in its italic, bold, light or condensed bold style, or the nearest one it has. A font page shows it too, until you choose a **Style** there. A word that’s part of a family’s name stays its name: **avenir next condensed** shows Avenir Next Condensed as usual. Spell the word out: **it** or **bd** don’t change the previews.

### Filter by style and figures

Click in the search field, and the rules panel opens under the toolbar with a first rule row ready to use. Change its field to filter by style or figures: **Weight** (the weights in your library, also lighter or heavier than a weight), **Width** (the widths in your library, also narrower or wider than a width), **Figures** (**are** / **aren’t** **Tabular**, **Proportional**, **Lining** or **Oldstyle**), and **Kind** (**Color**, **Italic**, **Monospaced**, **Optical Size** or **Variable**). With **All** of the rules, the style rules hold for one style together: **Italic** and **Bold** show the families that have a bold italic, in their bold italic, and **Variable** and **Italic** those with a variable italic.

Tabular figures are all the same width, for columns of numbers; proportional figures take only the width each digit needs; lining figures sit at capital height; oldstyle figures sit like lowercase letters, for numbers in text. A family has them when its figures are made like that, or when one of its features turns them on. With the rule, the previews show them.

### Filter by rules

Most items in the sidebar can be a filter too: **Active**, **Inactive**, **System Fonts**, a location or a folder inside it, a folder, a tag, a foundry, a classification or a coverage set, also one you hid from the sidebar, like the foundries. **All Fonts**, **Recents**, **Temporary**, **Conflicts** and smart folders can’t; click them in the sidebar instead. Type a word of its name, like **lic** for the tag Licensed, and choose it from the suggestions, under the name of its section. Type **!** first, like **!lic**, for the opposite. Or, while the rules panel is open, right-click the item in the sidebar and choose **Add “Licensed” to Search** or **Remove “Licensed” from Search**.

The rules panel closes when you leave the search field with nothing filtered. Press Esc in the search field to clear the text, then the rules, then to leave it. Each filter is a rule row, as in the Finder: a field, a comparison and a value, like **Tag is Licensed**, with **−** to remove it and **+** to add a rule after it. Change any part of a rule there, or pick any field a [smart folder](organizing.md#smart-folders) has, like **Rating**, **Designer**, **Format** or **Date Added**. With more than one rule, choose **All** or **Any** of them.

The rules filter the sidebar item you’re in, shown after **In:**, and stay while you click other sidebar items; click **All Fonts** in the sidebar to look in your whole library. So with **Inactive** selected, **Classification is Serif**, **Folder isn’t in Client A** and **Tag is Licensed** show the inactive serif families with the tag Licensed that aren’t in the folder Client A. Select several sidebar items to start from the fonts in any of them.

Click **Clear** to remove the rules and the search, or **Save as Smart Folder** to keep them as a smart folder, with the sidebar item as one more rule (several sidebar items as a group of **Any**). The button is dimmed when a smart folder can’t keep the same fonts: for typed words, **Recents**, **Temporary**, a smart folder with no rules, **Any** of rules that hold a group (in the panel, or in a smart folder you’re in), or among several sidebar items one that needs more than one rule, like a smart folder with several rules. The rules also filter a list of similar fonts or of a document’s fonts; there, the panel has no **In:** and can’t be saved.

## Find similar fonts

Right-click a family and choose **Show Similar Fonts**, or select it and choose **Fonts → Show Similar Fonts**. The browser shows the family and the 12 families in your library that look most like it, the closest first, in the view you’re using. A bar above them says whose they are. To go back to what you were looking at, a font page too, click **Done** in the bar, or choose an item in the sidebar. Search works within them, and in the list they stay closest first until you click a column’s title to sort by it.

To find fonts like one style, like a condensed or an italic, right-click the style in the **Styles** of the family’s page and choose **Show Similar Fonts**. The browser shows the families that have a style of the same kind, the closest first, each in that style: a condensed style finds condensed styles, and an italic italics. While a search shows a style of each family, like **Condensed** or **Italic**, **Show Similar Fonts** finds fonts like the style you see too.

Cicero compares the letters of each family’s regular style: how tall its lowercase is against its capitals, how far its ascenders and descenders reach, how heavy its stems are, how much its strokes change from thick to thin and at what angle, how wide its letters are and how much room it leaves around them, how far it leans, whether it has serifs and how long and thick they are, how open its c and e are, how square its o is, whether its a and g have one story or two, whether it’s monospaced, and whether the ends of its strokes are rounded. It also looks at them with a model that has learned from thousands of freely licensed fonts what letters of a kind look like, so scripts, stencils and other unusual families find their own kind too. Families of different classifications count as further apart. A family with rounded letters, or Rounded in its name, lists rounded families first, and its own version that isn’t rounded, like Diatype for Diatype Rounded, among them. A family that has only italics, like a script or a family whose italics come as a family of their own, lists only italics: the italics of other families, compared with their italic style, and families whose letters lean. Of families whose names say what size they’re for, like Text and Caption or Display and Headline, a text one lists text ones first and a display one display ones, then its own sibling for the other size. Copies of one design, as their names say, like a trial, a variable font, a family for each weight, one for Cyrillic or the small capitals, expert set or alternates older families come with, are listed once, the closest of them, and the family’s own copies not at all. It measures the letters on your Mac, once Cicero has checked your fonts’ characters: a few seconds for a thousand families the first time, then only new and changed files.

A family without the Latin letters Cicero measures, like most fonts for other scripts and symbol fonts, has no similar fonts: **Show Similar Fonts** is dimmed. Fonts you’ve hidden from your lists, like the ones that come with macOS while **Show system fonts** is off, aren’t among the similar ones.

## Select fonts

| To | Do this |
| --- | --- |
| Select a family | Click it |
| Add or remove one | ⌘-click it |
| Select a range | Click one, then ⇧-click another. Families you ⌘-clicked before stay selected |
| Select all | ⌘A |
| Deselect the only selected family | Click it again |
| Select none | Esc, or **Edit → Deselect All** (⇧⌘A) |
| Jump to a family | Type the start of its name |
| Move the selection | ↑ or ↓; in the grid, ← and → move it a tile and ↑ and ↓ a row |
| Extend the selection | Hold ⇧ with an arrow key |

Right-click a family for its menu: activate or deactivate it, add it to a folder, give it a tag or a classification, reveal its files, export it, [show similar fonts](#find-similar-fonts), compare it, remove a font you [added](organizing.md#added-fonts) from the library, or move it to the Trash. When you right-click one of several selected families, the menu acts on all of them. On a family’s page, right-click anywhere but a glyph or a style for the same menu.

You can drag families onto a folder, a tag, a foundry or a classification in the sidebar, or into the Compare window. When you drag one of several selected families, all of them go.

## Take a quick look

Press Space, or choose **Fonts → Quick Look** (⌘Y), to see the selected family in a floating preview: a large sample, its styles, and its foundry, format and status.

- Use the arrow keys to move the selection in the browser. The preview follows.
- With several families selected, use **‹** and **›** to step through them, or ← and → in the list. The preview shows where you are, like “2 of 5”.
- Press ↩ to open the family’s font page.
- Press Space or Esc to close the preview.

## Open a font page

Double-click a family, or select it and press ↩, ⌘O or ⌘↓ (**Fonts → Open**). The font page opens over the browser. To go back, press Esc or ⌘← (**View → Back**), or click the back button in the toolbar.

From top to bottom, a font page has:

- **The header:** the family name in its own regular style, then its foundry, “Variable” for a variable font, and how many styles it has and how many of them are active, partly active (on in Adobe apps only) and inactive. On the right, **Activate** and **Deactivate**. When Cicero can’t turn a family off, **Deactivate** is dimmed; hold the pointer over it to see why. A family from [Adobe Fonts](activating.md#adobe-fonts) has **Manage in Adobe Fonts** instead, which opens its page on the Adobe Fonts website (or **Manage in Creative Cloud**, which opens the Creative Cloud app, when Cicero can’t find the page).
- **The text:** a large sample you can type into. Choose a **Style** (until you do, it’s the regular style, or the style you search for, like **italic**; a variable font is otherwise at its default, the origin its styles are drawn from), set the **Size** from 12 to 240 pt, and align the text left, center or right. **Tracking** adds space between the letters, from −10 to 40 % of the em, on top of the font’s kerning; it’s for font pages only, as the other views show every font with its own spacing. **Leading** sets the space between its lines, from 80 to 200 % of the size; 120 % at first. Cicero remembers your text. Delete it all and click somewhere else, and “Sphinx of black quartz, judge my vow.” is back. For a random text, right-click it and choose **Pangram**, or **Wikipedia** and a language for a text from a random article (your Mac’s languages first, the others in **Other Languages**); a line under a Wikipedia text names its article, and a click on it opens the article. To try your text in more styles at once, choose **Add Sample** at the end of the **Style** menu: each sample has its own text, and its own style menu above it with a button to remove it, and the size, tracking, leading, alignment and case apply to all of them. Cicero keeps a family’s samples for the next time you open its page. Right-click it, or the header, for the family’s menu, as in the browser: give it tags or a rating, add it to a folder or change its classification, among others. The text’s menu starts with **Cut**, **Copy** and **Paste**. **Features** turns the style’s [OpenType features](#try-opentype-features) on or off. For a variable style, **Axes** shows its [axes](#try-variable-axes) in a panel under the button. Once you’ve moved an axis there, the Style menu says **Custom**: choosing a style, or **Reset All** with the axes, goes back.
- **Styles,** when the family has more than one: each style set in itself, with its name, its weight and its place on the axes the styles differ on, like **Weight** and **Slant** (shown when they differ on two or more of them), and a switch to turn just that style on or off. Its status says how it’s on, like “Active until Cicero quits”. Right-click a style for its menu: activate or deactivate it, turn it on just for now, reveal its file, copy its PostScript name, or move it to the Trash. Under the family’s name, it has the family’s **Add to Folder**, **Tags**, **Rating** and **Classification** too.
- **Glyphs:** every character in the style the text is set in, the one chosen in the **Style** menu, at its axes as you’ve moved them, grouped by kind in the order a type designer would list them, under a bar for each kind, like the column headings in the Finder: **Latin**, **Stylistic Sets**, **Character Variants**, **Stylistic Alternates**, **Swashes**, **Figures**, **Symbols**, **Forms**, each other script, **Graphical** and **Marks**. While you scroll, the bar and the heading of the group you’re in stay at the top of the window, on a white background, and the next group’s heading takes their place when it reaches them. Under **Latin**: **Uppercase** and **Lowercase** from A to Z, then **Uppercase Accents** and **Lowercase Accents** (with the other Latin letters, like Æ, Þ and ß, and ə, ɛ and ɔ, which languages are written with), **Small Caps** (Latin’s, with the figures and signs), **IPA** (the International Phonetic Alphabet, the letters linguists write sounds with, like ᴀ, ʘ, ɐ and ʔ, then in a row of their own the raised ones, like ʰ and ʷ), **Ligatures** and **Localized Forms** (the letters a font draws differently for a language, like Turkish or Catalan, in a row for each language, named above it; another script’s, like Bulgarian’s, are under that script). Under **Stylistic Sets**, **Character Variants**, **Stylistic Alternates** and **Swashes**: a group for each stylistic set, character variant, stylistic alternates feature and swash feature that draws any of the font’s characters anew, named as the font names it, like ABC Repro’s **Smallsize Centered**, with the set it is after the name, like (Stylistic Set 15) (even one that draws only one character, like a single-storey a; a glyph that several of them draw is in the first group only; capitals first, each followed by its accented ones, like D, Ď and Đ, then lowercase letters the same way, then figures and signs; the set’s subscripts, tabular, case-sensitive, old-style and other forms are in its group too, each after the set’s own glyph). Under **Figures**: **Proportional Figures** and **Tabular Figures**, **Fractions**, **Superscript**, **Subscript**, **Numerators**, **Denominators**, **Ordinals**, **Circled Figures** (like ①, ㉑ and ❶, and the Chinese ㊀ and ㈠, a row for each kind, from ⓪ up) and **Roman Numerals** (capitals like Ⅻ, then small ones like ⅻ). Under **Symbols**: **Punctuation and Symbols** (with signs like Ω for ohms and µ for micro), **Currency** (with the florin ƒ; old-style signs, like an old-style $, in a row of their own), **Mathematical Operators**, **Letterlike Symbols** (the letters mathematics uses, like ℍ, ℝ, ℵ and 𝐀, a row for each style: bold, italic, script, blackletter, double-struck and so on, capitals first), **Arrows** (with harpoons, like ⇌) and **Case-Sensitive Forms**. Under **Forms**: **Initial Forms**, **Medial Forms**, **Final Forms** and **Isolated Forms** (the letters a font draws for the start, middle and end of a word and for a letter alone, like the Latin ones of fonts like ABC Repro; another script’s, like Arabic’s or Greek’s, are under a **Forms** bar of their own right after that script; capitals first, then lowercase letters, accented ones, figures and signs, then other scripts’ letters, each followed by its own alternates with a dot in your accent color). Then each other script: a script with capitals and small letters, like Greek, Cyrillic or Armenian, has Latin’s groups under its bar, like **Greek**: **Uppercase** (Α to Ω), **Lowercase** (α to ω), **Uppercase Accents** and **Lowercase Accents** (the other letters, like Ά, ς, Ё and Ђ), **Small Caps**, **Localized Forms** (like Bulgarian’s and Serbian’s Cyrillic letters), **Figures**, **Punctuation and Symbols**, **Case-Sensitive Forms**, then **Marks**. A script without capitals, like Hebrew, Arabic or Thai, or of which the font has only a few, has **Letters** instead of the four letter groups, like **Arabic**: **Letters** (each with the letters built on it, like آ أ إ after ا), **Presentation Forms** (like שׁ, or Arabic’s letters as they look at the start, middle or end of a word), **Initial Forms**, **Medial Forms**, **Final Forms** and **Isolated Forms** (those of its letters that have no presentation form of their own), **Figures** (like ١٢٣), **Punctuation and Symbols** (like ، and ؟) and **Marks** (like the vowel marks and Hebrew’s cantillation marks). A script of which the font has only one kind, like a Latin font’s Δ and Ω, is one group, its bar alone, like **Greek**. A sign or mark several scripts share, like the danda or Arabic’s comma, goes with the script the font is for; Greek’s and Cyrillic’s letters go by alphabet, Ά after Α, Ё after Е. Then **Graphical** for pictures, like emoji, hearts, stars, check marks and dingbats, then the glyphs a font keeps in private use, like its foundry’s logos and icons (those named after a character, like the shifted tone marks of a Thai font, go right after that character, and an older font’s small capitals, superiors and ligatures kept there, like a.sc, h.superior or f_i, go with the **Small Caps**, **Superscript** or **Ligatures**), and last, under **Marks**, **Diacritical Marks** and **Combining Marks**. The number of glyphs at the top is the font’s total, the same as in **Info**, so it can be higher than the number of glyphs listed. A font without Latin letters, like an Arabic or a Syriac font, starts with its scripts, the one it has the most characters of first, and its ligatures follow them. Within a group, characters are in Unicode order, but **Superscript**, **Subscript**, **Numerators** and **Denominators** start with their figures from 0 to 9, then their signs, brackets first, like ⁽ ⁾ ⁺, then their letters, like ⁱ and ⁿ, and the glyphs the font’s features draw, like a.sups, start a row of their own in the same order, **Fractions** starts with the fraction slash, then goes from ⅒ to ⅞, and **Uppercase Accents** and **Lowercase Accents** are in the order the font editor Glyphs lists them, alphabetically by glyph name: á, ă, â, ä, à, ā, ą, å, ã, then æ and ǽ, then the c’s, with ɛ among the e’s, ø after ō and ß after the s’s. **Punctuation and Symbols** and **Mathematical Operators** are in a type designer’s order too: . , : ; first, then dashes, brackets in pairs, quotes, and symbols like @ & ¶ §; the operators start with + − × ÷ = and end with % and ‰, which Glyphs counts as operators, like ^. The `` ` `` is with the **Diacritical Marks**. Case-sensitive forms are in the same order. Glyphs that draw nothing, like the empty ones a trial font keeps for the characters it leaves out, aren’t listed, nor are spaces. The glyphs the style’s features draw in place of characters are in their groups too, like its small capitals (smcp and c2sc), tabular figures (tnum), superscripts (sups) and case-sensitive forms (case); click one to see which feature draws it. Small capitals are in the same order, from a, á, ă and the other a’s to z (Greek’s and Cyrillic’s in groups of their own, after their letters), a capital’s right after its lowercase letter’s, then figures and signs, each followed by its own alternates with a dot in your accent color, like the Turkish one with a dot on the i. The glyphs in the other groups are followed by their alternates too, like a tabular slashed zero after the tabular zero, or a Bulgarian letter’s alternate after the Bulgarian letter. Glyphs that mix forms you can’t use together, like a subscript numerator or a numerator of ½, aren’t listed, and **Numerators** and **Denominators** only list figures, the ones fractions are made of. Nor are tabular or case-sensitive numerators, denominators, superscripts and subscripts, which look like the plain ones. An older font’s small capitals that it also keeps at private-use codes are listed there too, rather than with the letters. The alternates its other features offer, like a slashed zero, titling capitals or historical forms, follow the characters they’re for, each with a dot in your accent color, and so do those several features draw together, like a titling slashed zero; click one to see which features offer it, by the names the font gives them. Every glyph is listed, however many a font has. Figures are listed by style instead, each style starting a row: lining figures, then old-style ones, which are a set of figures of their own, so without a dot. A font with more styles has a row for each, like STIX Two Text: its own figures, proportional lining ones (pnum), old-style ones (onum), then proportional old-style ones (onum and pnum). Currency signs are listed by style too. Each figure is followed by its own alternates in that style, like a slashed zero after the 0, or an old-style slashed zero after the old-style 0. Under **Tabular Figures** the signs that go with them come last, like a tabular dollar. The ligatures the style makes are in the Ligatures group, in a section per feature, like **Standard Ligatures** (see [See a font’s ligatures](#see-a-fonts-ligatures)). To make the glyphs bigger or smaller, choose **View → Zoom In** or **Zoom Out** (⌘+ and ⌘−): the cells grow or shrink in five steps, and the glyph at the top stays there. Cicero keeps the size for every font page. To find characters, type into the filter field: a character, part of its Unicode name, or a code like U+00E9. Ligatures made of what you type show too: “f” finds ff, fi and ffl. Click a character to see it large, with its name, its Unicode code and its HTML entities (the named one when HTML has one, like `&eacute;`, and the numeric one, like `&#xE9;`, which works for any character). **Copy Character** there puts it on the clipboard and closes the popover, and the bottom of the window says what was copied. Esc, a click outside the popover, or a click on the open character closes it. Right-click a character for **Copy Character**, **Copy Unicode** and **Copy HTML Entity**. To select several glyphs, ⌘-click them, or ⇧-click to select every glyph between two; ⌘A selects every glyph the filter shows, and Esc clears the selection. The popover then shows them on top of each other on the baseline, the glyph you clicked last solid and the others see-through behind it: **Copy Characters** copies their characters with a space between them, and **Copy as Vectors** one SVG file for each glyph. Drag them to the Finder or another app for one SVG file each, or right-click one and choose **Copy 3 Glyphs as Vectors**, with the number you selected. A glyph a feature draws copies the character it stands for, which looks like the glyph where the feature is on. Pasted into the text at the top of the page, it shows as the glyph you copied, an alternate as that alternate, in whichever of the family’s styles the text is set in; other fonts’ pages show the plain character. A glyph copied with **Copy as Vector** pastes there the same way. **Copy as Vector**, there and in the right-click menu, copies the glyph’s own outline, as the page shows it, in the style chosen and at its axes as you’ve moved them: paste it into Illustrator, InDesign or another design app as a shape you can edit, or as SVG code into an app that takes it, like Figma, or a text editor. Pasted into Messages, Mail or the Finder, it’s an SVG file named after the style and the glyph, as when you drag it out. It’s how you take out the shape of an alternate, or of a glyph a feature draws. To make a file of it, drag the glyph out of the page into the Finder: it becomes an SVG file named after the style and the glyph, like “Inter Regular a.ss01.svg”. Dragged into a design app, it’s a shape there too. The outline is black, at 100 points to the em (1000 in an SVG file or SVG code, so the font editor Glyphs shows it sharp), in a frame from the font’s descender to its ascender and across the glyph’s width, so glyphs from one font line up on a baseline; a glyph that reaches further gets a bigger frame, so nothing of it is cut off.

## See a font’s ligatures

Under **Glyphs**, in the **Ligatures** group, a font page lists the ligatures the style makes: single glyphs that stand for several characters, like ﬁ for “fi”. Most fonts give ﬁ and ﬂ a character of their own too; they’re listed once, under their ligature feature, and clicking one shows its character’s code, like U+FB01. They’re grouped by the OpenType feature that makes them: **Standard Ligatures**, which apps use unless you turn them off, then **Discretionary**, **Historical**, **Contextual** and **Required Ligatures**. Ligatures of another script’s letters, like Arabic’s or Hebrew’s, are under that script. Each shows the ligature’s glyph in a cell like a character’s; hold the pointer over it to see the characters it stands for. Click one to see it large, with its characters and its feature, and its own code when it has one, like U+FB04 for ﬄ. **Copy Characters** there, or in its right-click menu, puts the characters on the clipboard, and **Copy Unicode** in the menu that code, when it has one. Pasted into the text at the top of the page, the characters show as the ligature, even one you’d otherwise have to turn on. **Copy as Vector**, in both, copies the ligature’s outline, and you can drag it out of the page, as with any glyph.

Cicero lists the ligatures of characters you can type. Ligatures of alternates, or of forms only other features make, are left out, and so are fonts that make ligatures the Apple way (AAT) rather than the OpenType way. To try discretionary ligatures in the text on the font page, turn them on with [Features](#try-opentype-features) on the font page.

## See a font’s details

Click **Info** in the toolbar, or choose **Fonts → Show Info** (⌘I). The Info panel stays open while you browse and when you open a font page. Select a single family to fill it.

The panel describes the family’s regular style. It shows:

- **Note**: your [note](organizing.md#notes) on the family, at the top. Click it to write one.
- **Status**, and the font’s names: family, style, full name and PostScript name
- **Tags**: the family’s tags, or **None**. **Change** gives it more or takes them off.
- **Rating**: five stars to click to give the family a [rating](organizing.md#ratings). Click the one it has again to take the rating away.
- version, designer, manufacturer, and the vendor ID: the four letters a foundry registers, like ADBE for Adobe
- the weight range of a variable font
- number of glyphs, format, embedding and copyright. **Format** says how the font draws its glyphs, whatever the file’s name ends with: **OpenType TrueType** or **OpenType PostScript**, or **OpenType PostScript (CFF2)** for a variable font with PostScript outlines, and **Font Collection** for a file that holds more fonts. **Embedding** is what the font’s license lets a document do with it, as the font says: **Installable**, **Editable** (the document can be edited with the font in it), **Preview & Print** (viewed and printed, not edited) or **Restricted** (not embedded at all)
- **Languages** the font supports, like “213 languages, including English, German, …”. **Show All** lists them by script, with a search field; a green checkmark marks full support, a grey one support without some less common characters, and a key under the list says so. Click a language with a grey checkmark to see the rare characters it lacks. A search also finds the languages the font doesn’t support; click one to see the characters it lacks, and **Copy Characters** to copy them. See [Languages](character-sets.md#how-cicero-decides-a-font-supports-a-language).
- **Coverage**: the largest set of each kind the font has, like “Latin S, Adobe Latin 3, GF Latin Core”, and how close it is to the next Latin size, like “Latin M needs 12 more characters”. **Show Missing** opens a list of character sets, each with how many characters the font lacks; click one to see those characters with their names and codes, and **Copy Characters** there puts them on the clipboard, to paste into your font editor.
- **Unicode Blocks** it covers completely, and how many more it covers in part. **Show All** lists every block with a count, with an arrow next to each block that isn’t complete.
- **Location**, the file’s path, with **Reveal in Finder**
- **Other copies** of the same font elsewhere on your Mac. Click one to reveal it.

## Try OpenType features

Many fonts have optional features, like small caps, old-style figures or stylistic alternates. To try them:

1. Open the family’s font page.
2. Click **Features** in the bar above the text. For a font without features, the button isn’t shown.
3. Turn features on or off with their checkboxes, or choose one in a menu.

To see what a feature does, hold the pointer over its checkbox. A window next to the list shows the feature off and on, with the one in use marked **Current**:

- **Preview:** letters or figures the feature changes. Click **Off** or **On** to turn the feature off or on. **Overlay** draws both on top of each other, off in blue and on in red. **Sample Text** tries the feature on the text of the font page.
- **Glyphs:** every glyph the feature replaces and what replaces it. To find one, type a character, a code like U+00E9 or part of a glyph name. Click one to see it large in **Preview**.
- **Rules:** the feature as code, in the format font editors use, rebuilt from the rules in the font. **Copy** puts it on the clipboard.

The window closes when you move the pointer away. To keep it open, click the pin or drag the window somewhere else. It then stays where it is and shows the feature you point at next. Features of old Apple fonts have only the preview.

To close the features, click **Features** again, press Esc or click somewhere else.

The features are in groups, in this order:

- **Stylistic Sets**, with the names the font gives them.
- **Figures:** **Lining** or **Oldstyle**, **Tabular** or **Proportional**, **Position** (superiors, inferiors, scientific inferiors and ordinals), **Fractions** and **Slashed Zero**. Choices with an off setting appear as checkboxes with sample previews, and other choice sets as menus. Scientific inferiors that look exactly like a font’s inferiors aren’t listed.
- **Case:** small caps and case-sensitive forms.
- **Ligatures:** **Standard**, **Discretionary**, **Required** and more.
- **Alternates:** **Contextual**, **Stylistic**, **Swash** and more, like **Cursive Connections** in Arabic fonts.
- **Spacing:** the widths of Japanese, Chinese and Korean fonts, like **Half Width**.
- **East Asian Forms:** **Character Shape** (like JIS 1978 forms), ruby and kana alternates.
- **Localized Forms:** letters drawn differently for a language, like Turkish or Bulgarian.
- **Character Variants**, with the names the font gives them.

Cicero sets text horizontally only, so features for vertical text aren’t listed.

Most features show their OpenType tag, like `liga`. In a menu, each option shows its tag. A menu’s first option, like **Default**, is the font’s own setting. Figures’ **Tabular** and **Proportional**, and **Lining** and **Oldstyle**, are pairs: turning one on turns the other off. The font’s own setting is marked as the default, or has a **Default** checkbox. **Reset All**, next to the name of the first group, turns every feature back to the font’s default. Kerning has no switch: fonts are made to be kerned.

The features you choose change the text on that family’s font page, until Cicero quits; everywhere else, like the list, grid and the page’s list of styles, its styles show as they are. Every alternate a feature offers is under **Glyphs** too, whether the feature is on or not: after the character it’s for, with a dot in your accent color, or in a group of its own, like **Small Caps**. They don’t change the font file.

## Try variable axes

A variable font is drawn from its design axes, like **Weight**, **Width**, **Optical Size** or **Slant**, or the designer’s own, like Roboto Flex’s **Grade**. Cicero shows it at its default on each, the origin its styles are drawn from, Optical Size included. To move it along them:

1. Open the variable family’s font page.
2. Click **Axes** in the bar above the text. The axes show in a panel under the button.
3. Drag a slider, or type a value next to it. Delete the value and press Return to go to the value the empty field shows: 0, or the axis’s lowest value when it doesn’t reach 0.

To close the axes, click **Axes** again, press Esc or click somewhere else.

Each axis shows its name and its four-letter tag, like `wdth`, in the order the font gives them. **Reset All** puts them all back. **Optical Size** stays at the font’s own, like every other axis, rather than following the size of the text, until you move it. The axes the font asks apps not to show, like Roboto Flex’s parametric ones or SF Pro’s Width, come last.

Like features, the axes apply to that family wherever Cicero previews it, in the list, grid, Quick Look and its font page, text and glyphs alike, until Cicero quits. Choosing a style on the font page puts them back.

## Change the preview text and size

Click **Preview Options** in the toolbar:

- **Preview Text:** type your own text, or pick one from **Presets**. Under **Random** in **Presets**, **Pangram** gives a random pangram, and **Wikipedia** the start of a random article in the language you choose. Under **Variables**, **Family Name** and **Style Name** put the family name or the style name into the text where the cursor is, as `{family}` or `{style}`: each font then shows its own name there, like “Räg” – Avenir Next Bold for `“Räg” – {family} {style}`. Type `{name}` for the font’s full name, and `{FAMILY}`, `{STYLE}` or `{NAME}` for the name in capitals. **Save as Preset** adds the text you typed to **Presets**, and **Remove Preset** takes it out again. Leave it empty to show each family’s name (the grid then shows “Aa Gg 123”). A font with none of the text’s letters, like an Arabic or a Thai font for Latin text, shows text in its own script instead: the names of languages written in it, in their own letters, like العربية, or its first letters. Otherwise macOS would set the text in another font, and you wouldn’t see the font’s own letters, weights or axes.
- **Case:** set the text in capitals, title case or small letters.
- **Size and Leading:** in the list, **Preview Column** sets the column’s **Size** (12 to 96 pt, 17 pt at first, while the Preview column is shown) and, while the **Preview Pane** is open, **Preview Pane** has **Single Line**, **Size** (24 to 200 pt) and **Leading** (80 to 200 %, when **Single Line** is off). In the grid, **Size** (24 to 200 pt) and **Leading** (80 to 200 %) set the tiles’ samples. In both the list (with the Preview column shown) and the grid, **View → Zoom In** (⌘+) and **Zoom Out** (⌘−) step the size too.

The preview text applies to every view and to font pages; the Compare window has its own text and size, and font pages have their own size, leading, tracking and alignment (see [Open a font page](#open-a-font-page)). Samples in the list, grid, Quick Look and Compare keep each font’s own spacing and line up on the left. Cicero remembers them.

## Compare fonts

1. Select two or more families.
2. Choose **Fonts → Compare** (⌥⌘C), or right-click them and choose **Compare**.

You can also open the Compare window by itself, with **Window → Compare**, or **Fonts → Compare** with no families selected, and pick the fonts there: click **+** in its toolbar (or **Add Families**, while it’s empty), type a name, and click a family or press Return to add it. ↑ and ↓ move to the next family found. Families already there have a checkmark; click one again to take it out. The list has every family in your library, wherever it is and whatever the main window shows, so families far apart are as easy to put together as neighbors. Closing the Compare window empties it.

The Compare window shows them in a text of its own, “Hamburgefonstiv” until you type another in its own **Preview Options**. Typing it there leaves the previews in the main window as they are. Choose a layout in the toolbar:

- **Stacked:** one row per font, each starting at the same place, with the name and style under each. A row is as tall as its font needs, so the rows above stay where they are as you add or take out fonts.
- **Overlay:** every font drawn over the others in its own color, on a shared baseline, with their names below. The fonts line up on the first stem of their first letter, so you can compare their stems, serifs and spacing from the same starting point. Where they overlap, the colors mix like inks on paper (or like lights, in Dark Mode), so each font shows through the others. To change a font’s color, click the dot next to its name and choose one.

The Compare window has a size of its own, from 24 to 720 pt, 72 pt at first, so you can look at the fonts up close without changing the previews in the main window. Set it with **Size** in the Compare window’s **Preview Options**, or choose **View → Zoom Out** or **Zoom In** (⌘− and ⌘+) to go to the next smaller or bigger common size, like 96, 120 or 144 pt.

Each font is in its regular style at first. To compare another, click the style next to its name and choose one. **Add Sample** in the same menu adds the family again in a style that isn’t there yet, so you can set a family’s styles against each other, like Regular over Bold.

To change the order, drag a row in Stacked or a name in Overlay. Both layouts keep the same order.

Compare holds up to 12 styles, one for each color. Once it’s full, take one out to add another.

To add fonts, drag families from the main window into the Compare window, or select one family and choose **Fonts → Compare**, or right-click it and choose **Add to Compare**: it joins the fonts already there. To take one out, click its remove button. Choosing **Compare** with several families selected starts over with them.
