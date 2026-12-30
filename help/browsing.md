# Browsing and previewing

[Cicero Help](README.md) › Browsing and previewing

## Choose what to show

Click an item in the sidebar, like **All Fonts**, a location or a folder, and the browser shows its families. To see the fonts of several items at once, ⌘-click or ⇧-click them; see [Select several items](organizing.md#select-several-items).

### Names in your language

Many Japanese, Chinese and Korean fonts also have a name in their own language. When a font has a name in your Mac’s first language, Cicero shows and sorts the family by it: Hiragino Sans is ヒラギノ角ゴシック on a Mac in Japanese. Searching finds both names, and the **Family** row in the [Info panel](#see-a-fonts-details) has the family’s own.

## Choose a view

Use the switcher at the left of the toolbar. Every view shows each family in its own fonts and has an on/off switch for it.

### List

One row per family, under column headers:

| Column | Shows |
| --- | --- |
| Status | The family’s on/off switch |
| Name | The family name, the color of its [tag](organizing.md#tags), and a status tag when it isn’t simply on or off (see [Status tags](#status-tags)) |
| Preview | A sample in the font |
| Last Active | When a temporary font was last on (only in **Temporary**) |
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

**Size** in [Preview Options](#change-the-preview-text-and-size) makes the type bigger or smaller, and the tiles grow and shrink with it: up to five in a row with small type, down to one with big type. Every font is drawn at the size you chose, except the widest few, which are a little smaller.

With the Info panel open, all samples get a little smaller, so the tiles keep their places. **Size** then shows the smaller size too. Close the panel, and your size is back.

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

Type in the search field in the toolbar. Cicero searches the current sidebar item for words that begin with what you type, in:

- the family’s name, foundry and [note](organizing.md#notes)
- its styles’ names, PostScript names, designers and vendor IDs

So **am** finds American Typewriter. When no word begins with what you type, Cicero looks inside names too: **vetica** finds Helvetica. From four letters on, you can leave out spaces, hyphens, underscores and dots: **sourcetype** finds Source Type.

As you type, the search field suggests up to eight families, each with “Aa” in its own letters. Choose one to select that family and bring it into view.

You can also search for a kind of family:

| Type | To find |
| --- | --- |
| **variable** | Variable fonts |
| **mono** or **monospaced** | Monospaced fonts |
| **italic** | Families with italics |
| **serif**, **sans**, **script**, **ornamental**, **symbol** or a classification of your own | Families in that classification. **handwriting** finds scripts too, and **dingbats** symbols |
| **slab** | Slab serifs, as their fonts say |
| **display** or **text** | Families made for large or small sizes, by their names (like Headline or Caption) or an optical size axis. **display** finds ornamental families too |
| **condensed**, **compressed**, **narrow**, **compact** or **slim**, and **extended**, **expanded** or **wide** | Families with styles narrower or wider than normal |
| A tag | Families with that tag |
| **otf**, **ttf**, **ttc**, **otc** | Families with fonts in that format, as the **Format** column shows it |

These words don’t search foundries, designers or PostScript names, so **mono** doesn’t find every font from Monotype.

Combine words to narrow the search: **variable sans** shows the variable sans serifs, and **inter variable** shows Inter if it’s variable.

Search for a style, like **italic** or **condensed bold**, and the previews show each family in that style, or the nearest one it has. A font page does too, until you choose a **Style** there. Spell the word out: **it** or **bd** don’t change the previews. A word that’s part of a family’s name counts as its name, as in **avenir next condensed**.

### Filter by rules

Click in the search field, and the rules panel opens under the toolbar with a first rule. Each rule has a field, a comparison and a value, like **Tag is Licensed**. Click **+** to add a rule after it and **−** to remove it. With more than one, choose **All** or **Any**.

You can use every field a [smart folder](organizing.md#smart-folders) has. These also change the previews:

- **Weight** or **Width:** one that’s in your library, or everything lighter, heavier, narrower or wider.
- **Figures:** **Tabular** (all the same width, for columns of numbers), **Proportional** (each as wide as it needs), **Lining** (as tall as capitals) or **Oldstyle** (like lowercase letters, for numbers in text). It also finds families that have them as an OpenType feature.
- **Kind:** **Color**, **Italic**, **Monospaced**, **Optical Size** or **Variable**.

With **All**, one style has to match all of these: **Kind is Italic** and **Weight is Bold** find the families that have a bold italic, and the previews show it.

Sidebar items can be filters too, even hidden ones:

- Type a word of the item’s name, like **lic** for the tag Licensed, and choose it from the suggestions. Type **!lic** for the opposite.
- Or, while the rules panel is open, right-click the item and choose **Add “Licensed” to Search** or **Remove “Licensed” from Search**.

This works for **Active**, **Inactive**, **System Fonts**, locations and the folders inside them, folders, tags, foundries, classifications and coverage sets.

The rules filter the sidebar item you’re in, shown after **In:**. They stay when you click another item. To search your whole library, click **All Fonts**. For example, with **Inactive** selected, **Classification is Serif** and **Tag is Licensed** show the inactive serif families with that tag.

- **Save as Smart Folder** keeps the rules as a smart folder, with the sidebar item as one more rule. It’s dimmed when a smart folder can’t find the same fonts, for example when you typed words or are in **Recents** or **Temporary**.
- **Clear** removes the rules and the search.
- **Esc** in the search field clears the text first, then the rules, then leaves the field.

The rules also filter a list of similar fonts or of a document’s fonts, but you can’t save them there.

## Find similar fonts

Right-click a family and choose **Show Similar Fonts**, or select it and choose it from the **Fonts** menu. The browser shows the family and the 12 in your library that look most like it, the closest first. Search works within them. To go back, click **Done** in the bar above them, or choose a sidebar item.

To find fonts like one style, like a condensed or an italic, right-click the style on the font page and choose **Show Similar Fonts**. It finds families with a style of the same kind and shows them in it. The same happens while a search shows a style of each family, like **Italic**.

How Cicero compares fonts:

- It measures the letters of each family’s regular style: proportions, weight, contrast, width, spacing, slant, serifs, the shapes of a and g, and more.
- A small model that has learned from thousands of freely licensed fonts also looks at the letters, so scripts, stencils and other unusual families find their own kind.
- Rounded families list rounded ones first, italic-only families list only italics, and text and display families list their own kind first.
- Several versions of one design, like a trial and a variable font, are listed once. The family’s own versions aren’t listed.

All of this happens on your Mac: a few seconds for a thousand families the first time, then only for new and changed files.

**Show Similar Fonts** is dimmed for families without the Latin letters Cicero measures, like symbol fonts and most fonts for other scripts. Fonts you’ve hidden from your lists aren’t among the similar ones.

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

Double-click a family, or select it and press ↩, ⌘O or ⌘↓ (**Fonts → Open**). To go back, press Esc or ⌘← (**View → Back**), or click the back button in the toolbar.

At the top are the family’s name, its foundry, and how many styles it has and how many of them are active. On the right are **Activate** and **Deactivate**. When Cicero can’t turn a family off, **Deactivate** is dimmed; hold the pointer over it to see why. A family from [Adobe Fonts](activating.md#adobe-fonts) has **Manage in Adobe Fonts** or **Manage in Creative Cloud** instead.

Right-click the header, the text or a style to give the family a tag or a rating, add it to a folder or change its classification.

### The sample text

Click the text and type. Cicero remembers it. Delete it all, and “Sphinx of black quartz, judge my vow.” is back. The bar above the text has:

- **Style:** the regular style until you choose another. A variable font starts at its default. Once you’ve moved an axis, it says **Custom**.
- **Size** (12 to 240 pt), **Tracking** (−10 to 40 % of the em), **Leading** (80 to 200 %, 120 % at first) and the alignment.
- **Features:** see [Try OpenType features](#try-opentype-features).
- **Axes,** for a variable font: see [Try variable axes](#try-variable-axes).

To try your text in several styles at once, choose **Add Sample** at the end of the **Style** menu. Each sample has its own text and style menu, and a button to remove it. Size, tracking, leading, alignment and case apply to all of them. Cicero keeps a family’s samples for the next time you open its page.

For a random text, right-click the text and choose **Pangram**, or **Wikipedia** and a language. Click the line under a Wikipedia text to open its article.

### Styles

When a family has more than one style, each is listed in its own letters, with its weight, its status and a switch for just that style. When the styles of a variable family differ on two or more axes, their places on them show too.

Right-click a style to activate or deactivate it, turn it on just for now, reveal its file, copy its PostScript name or move it to the Trash.

### Glyphs

Below the styles is every glyph of the style you chose, grouped the way a type designer would list them:

| Section | Groups |
| --- | --- |
| Latin | Uppercase and lowercase letters, accents, **Small Caps**, **IPA**, **Ligatures** and **Localized Forms** |
| Stylistic Sets, Character Variants, Stylistic Alternates, Swashes | One group for each feature, with the name the font gives it |
| Figures | **Proportional Figures** and **Tabular Figures**, **Fractions**, **Superscript**, **Subscript**, **Numerators**, **Denominators**, **Ordinals**, **Circled Figures** and **Roman Numerals** |
| Symbols | **Punctuation and Symbols**, **Currency**, **Mathematical Operators**, **Letterlike Symbols**, **Arrows** and **Case-Sensitive Forms** |
| Forms | Letters drawn for the start, middle or end of a word, or for a letter alone |
| Other scripts, like Greek or Arabic | A section for each, with its own letters, figures, punctuation and marks |
| Graphical | Pictures like emoji, stars and dingbats, then a foundry’s own logos and icons |
| Marks | **Diacritical Marks** and **Combining Marks** |

A font without Latin letters starts with its own scripts. Spaces and empty glyphs aren’t listed, so the number at the top, the font’s total, can be higher than what you see.

**Alternates**, like a slashed zero, follow the character they’re for, with a dot in your accent color. Click one to see which feature draws it.

- **Find a glyph:** type a character, part of its Unicode name or a code like U+00E9 into the filter field. “f” finds ff, fi and ffl too.
- **Zoom:** choose **View → Zoom In** or **Zoom Out** (⌘+ and ⌘−). Cicero keeps the size for every font page.
- **Details:** click a glyph to see it large, with its name, Unicode code and HTML entities.
- **Select several:** ⌘-click or ⇧-click glyphs, or press ⌘A for all the filter shows. The popover then shows them on top of each other on the baseline. Esc clears the selection.

### Copy a glyph

Click a glyph, or right-click it, and choose:

- **Copy Character** to copy it as text. An alternate copies the character it stands for. Pasted into the text on the family’s font page, it shows as the alternate you copied.
- **Copy as Vector** to copy its outline, in the style and at the axes you chose. Paste it into Illustrator, InDesign or another design app as a shape you can edit, or as SVG code into an app like Figma.
- **Copy Unicode** or **Copy HTML Entity**, in the right-click menu.

With several glyphs selected, **Copy Characters** puts a space between them, and **Copy as Vectors** makes one SVG file for each.

You can also drag a glyph out of the page: into a design app as a shape, or into the Finder as an SVG file, like “Inter Regular a.ss01.svg”. Outlines are black, 1000 units to the em in an SVG file, and glyphs of one font line up on the baseline.

## See a font’s ligatures

Ligatures are single glyphs that stand for several characters, like ﬁ for “fi”. On the font page, the **Ligatures** group under **Glyphs** lists them by the feature that makes them: **Standard Ligatures**, which apps use unless you turn them off, then **Discretionary**, **Historical**, **Contextual** and **Required Ligatures**. Ligatures of other scripts, like Arabic’s, are under that script.

Hold the pointer over a ligature to see its characters, or click it to see it large. **Copy Characters** copies the characters; pasted into the text on the font page, they show as the ligature. **Copy as Vector** copies the outline, and you can drag it out, as with any glyph.

Not listed are ligatures of alternates, ligatures that need another feature, and those of old Apple fonts (AAT). To try discretionary ligatures in the text, turn them on in [Features](#try-opentype-features).

## See a font’s details

Click **Info** in the toolbar, or choose **Fonts → Show Info** (⌘I). The Info panel stays open while you browse and when you open a font page. Select a single family to see its regular style, or a single style in the expanded list to see that one.

With [Sync across Macs](activating.md#sync-across-macs) on, a tag says whether the family is **Synced**, **Partly Synced** or **Local**. The panel shows:

- **Note**: your [note](organizing.md#notes) on the family, at the top. Click it to write one.
- **Status**, and the font’s names: family, style, full name and PostScript name
- **Tags**: the family’s tags, or **None**. **Change** gives it more or takes them off.
- **Rating**: five stars to click to give the family a [rating](organizing.md#ratings). Click the one it has again to take the rating away.
- **Classification**: click **Change** to choose another. When Cicero recognized it by itself, a note says how.
- version, designer, manufacturer, and the vendor ID: the four letters a foundry registers, like ADBE for Adobe
- the weight range of a variable font
- number of glyphs, format, embedding and copyright. **Format** says how the font draws its glyphs, whatever the file’s name ends with: **OpenType TrueType** or **OpenType PostScript**, or **OpenType PostScript (CFF2)** for a variable font with PostScript outlines, and **Font Collection** for a file that holds more fonts. **Embedding** is what the font’s license lets a document do with it, as the font says: **Installable**, **Editable** (the document can be edited with the font in it), **Preview & Print** (viewed and printed, not edited) or **Restricted** (not embedded at all)
- **Languages** the font supports, like “213 languages, including English, German, …”. **Show All** lists them by script, with a search field; a green checkmark marks full support, a gray one support without some less common characters, and a key under the list says so. Click a language with a gray checkmark to see the rare characters it lacks. A search also finds the languages the font doesn’t support; click one to see the characters it lacks, and **Copy Characters** to copy them. See [Languages](character-sets.md#how-cicero-decides-a-font-supports-a-language).
- **Coverage**: the largest set of each kind the font has, like “Latin S, Adobe Latin 3, GF Latin Core”, and how close it is to the next Latin size, like “Latin M needs 12 more characters”. **Show Missing** opens a list of character sets, each with how many characters the font lacks; click one to see those characters with their names and codes, and **Copy Characters** there puts them on the clipboard, to paste into your font editor.
- **Unicode Blocks** it covers completely, and how many more it covers in part. **Show All** lists every block with a count, with an arrow next to each block that isn’t complete.
- **Location**, the file’s path, with **Reveal in Finder**
- **Other copies** of the same font elsewhere on your Mac. Click one to reveal it.

## Try OpenType features

Many fonts have optional features, like small caps, oldstyle figures or stylistic alternates. To try them:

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

Unlike features, the axes apply wherever Cicero previews the family, in the list, grid, Quick Look, Compare and its font page, text and glyphs alike, until Cicero quits. Choosing a style on the font page puts them back.

## Change the preview text and size

Click **Preview Options** in the toolbar:

- **Preview Text:** type your own, or pick one from **Presets**. Leave it empty to show each family’s name (“Aa Gg 123” in the grid).
  - **Pangram** and **Wikipedia,** under **Random,** give you a random text.
  - **Family Name** and **Style Name,** under **Variables,** put `{family}` or `{style}` where the cursor is, and each font shows its own name there. You can also type `{name}` for the full name, and `{FAMILY}`, `{STYLE}` or `{NAME}` for capitals.
  - **Save as Preset** keeps your text in **Presets**, and **Remove Preset** takes it out again.
- **Case:** capitals, title case or small letters.
- **Size and Leading:** the list’s Preview column, the Preview Pane and the grid each have their own.

| View | Settings |
| --- | --- |
| List, **Preview Column** | **Size** (12 to 96 pt, 17 pt at first) |
| List, **Preview Pane** | **Single Line**, **Size** (24 to 200 pt), and **Leading** (80 to 200 %) with **Single Line** off |
| Grid | **Size** (24 to 200 pt) and **Leading** (80 to 200 %) |

⌘+ and ⌘− (**View → Zoom In** and **Zoom Out**) change the size of the Preview column and the grid too.

A font with none of your text’s letters, like an Arabic font for Latin text, shows text in its own script instead.

The preview text also applies to Quick Look. The Compare window has its own text and size, and font pages have their own text, size, leading, tracking and alignment.

## Compare fonts

1. Select two or more families.
2. Choose **Fonts → Compare** (⌥⌘C), or right-click them and choose **Compare**.

Or open the window by itself with **Window → Compare** and add fonts there. Closing the window empties it.

Choose a layout in the toolbar:

- **Stacked:** one row per font, with the name and style under each.
- **Overlay:** the fonts drawn over each other on a shared baseline, each in its own color, lined up on the first stem of their first letter. Where they overlap, the colors mix. To change a color, click the dot next to the font’s name.

In the window you can:

- **Add fonts:** click **+** in the toolbar and type a name, drag families in from the main window, or right-click one there and choose **Add to Compare**. The list has every family in your library; click one with a checkmark to take it out again. Compare holds up to 12 styles.
- **Remove a font:** click its remove button.
- **Compare another style:** click the style next to the font’s name. **Add Sample** in that menu adds the family again in another style, like Regular over Bold.
- **Change the order:** drag a row in Stacked, or a name in Overlay.
- **Change the text and size:** use the window’s own **Preview Options**. The size goes from 24 to 720 pt; ⌘+ and ⌘− step it. The previews in the main window stay as they are.

Choosing **Compare** with several families selected starts over with them.
