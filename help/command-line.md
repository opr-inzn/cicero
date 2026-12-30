# The Cicero CLI

[Cicero Help](README.md) › The Cicero CLI

The Cicero CLI (`cicero`) finds, checks and changes the fonts in your library from Terminal, scripts and AI agents like Claude, ChatGPT or Codex. It uses the same search, classifications, foundries, tags and folders as Cicero’s window, and works while Cicero is closed too. Only `trash`, `import` and `show` open Cicero.

## Install the CLI

1. Open **Preferences → CLI & MCP** and click **Install**. Cicero must be in your Applications folder.
2. Enter your administrator password if macOS asks. Cicero links `cicero` into `/usr/local/bin` and its Tab completion for zsh, bash and fish into `/usr/local/share`.
3. Open Terminal and run `cicero --help`.

The CLI lives inside Cicero (`Cicero.app/Contents/Helpers/cicero`), so it updates with the app. To uninstall it, click **Remove** in **Preferences → CLI & MCP**. If the tab says **Installed from another copy of Cicero**, click **Use This Copy** to switch.

If you installed the CLI in an earlier version and **Install** shows again, click it once more to install Tab completion.

### Tab completion

Press Tab in Terminal to complete commands (`cicero fi` → `cicero find`), options, and names from your library: families, styles, tags, folders, locations, foundries, classifications, coverage sets and languages. Press Tab twice to list every choice.

- **zsh** (the default macOS shell): macOS has zsh completion off by default. Click **Turn On** next to **Tab completion** in **Preferences → CLI & MCP** to add `autoload -Uz compinit && compinit -i` to `~/.zshrc`, then open a new Terminal window. Remove that line from `~/.zshrc` to turn it off.
- **fish:** works as soon as the CLI is installed; open a new window.
- **bash:** install bash and bash-completion with Homebrew (`brew install bash bash-completion@2`) and enable it as Homebrew instructs.

<a id="use-it-in-claude-and-codex"></a>

## Use it in AI agents

AI agents connect to Cicero through its MCP server (`cicero mcp`), which gives them every `cicero` command as a tool (subcommands use underscores, like `tag_add` and `folder_add`). The agent gets the same structured answers as `--json`, and can view the pictures `compare` draws. Apps without a terminal, like Claude Desktop, work this way too.

1. Open **Preferences → CLI & MCP**, click **Copy Setup** and choose your agent app. (This works even without the CLI installed.)
2. Paste it where the text next to the button says: Terminal for most apps, the config file opened by **Settings → Developer → Edit Config** for Claude Desktop, or `~/.cursor/mcp.json` for Grok Build (Cursor). If a JSON file already has other servers, add only the `cicero` entry inside `mcpServers`.

If your app isn’t listed, or Terminal says “command not found”, choose **Other Agent** and paste the prompt into a chat with your agent so it can configure itself. Web-only agents, like ChatGPT in a browser, can’t reach Cicero on your Mac.

**Allow AI agents to use Cicero** in the same tab is on at first. Turn it off, and Cicero’s tools refuse every call, also from agents that are running. An agent app that has been open since before you updated from Cicero 0.14.0 or earlier needs to be quit and opened again first. The dot under it is green when the server is ready, gray when it’s off, and red when it can’t start. An agent that can type in Terminal can still use the `cicero` command when the CLI is installed.

Once connected, try asking: “Which of my serif fonts have all of Adobe Latin 3? Show me three of them side by side.”

### What agents can and can’t do

- **Confirmations:** tools tell the agent which actions only read and which make destructive changes. When Cicero requires confirmation (more than 100 families, online-only downloads, or replacing an export or picture), the tool returns the question and changes nothing until the agent asks you and calls again.
- **Read-only mode:** use `cicero mcp --read-only` instead of `cicero mcp` to expose only commands that find and check.
- **Cicero never sends font files:** the agent gets facts about your fonts, metadata (such as license text), file names and `compare` pictures, never the font files themselves. `export` copies files straight to the folder you name. If that folder or your library syncs, its service copies the files between devices. Where `--json` includes a font file’s path, MCP tools return only its file name (paths of locations and exports are still included). An agent that can read files on your Mac could still look for font files itself: Cicero asks it not to, but can’t stop it.
- **Moving fonts to the Trash:** `trash` opens Cicero and asks you in the app. The agent can’t confirm for you.
- **Pictures:** `compare` writes to the temporary folder (or where `png` says, but not with `--read-only`) and returns the image to the agent up to 8000 pixels per side; larger pictures return only their path.
- The agent app starts and stops `cicero mcp` itself. Each call reads your current library, and only `trash`, `import` and `show` open Cicero.

### Add Cicero by hand

Use `/usr/local/bin/cicero` if you installed the CLI, or `/Applications/Cicero.app/Contents/Helpers/cicero` otherwise.

**Claude Code:**

```
claude mcp add --scope user cicero -- /usr/local/bin/cicero mcp
```

**ChatGPT and Codex** (they share their MCP servers):

```
codex mcp add cicero -- /usr/local/bin/cicero mcp
```

Or add to `~/.codex/config.toml`:

```toml
[mcp_servers.cicero]
command = "/usr/local/bin/cicero"
args = ["mcp"]
```

In the ChatGPT app, you can also open **Settings → MCP servers → Add server**, choose **STDIO**, enter `/Applications/Cicero.app/Contents/Helpers/cicero` with argument `mcp`, then click **Save** and **Restart**.

**Claude Desktop:** add `cicero` to `mcpServers` in `~/Library/Application Support/Claude/claude_desktop_config.json` (**Settings → Developer → Edit Config**), then quit and reopen Claude Desktop:

```json
{
  "mcpServers": {
    "cicero": { "command": "/usr/local/bin/cicero", "args": ["mcp"] }
  }
}
```

**Grok Build (Cursor):** add the same JSON block to `~/.cursor/mcp.json`.

**Antigravity, Gemini CLI, Pi and Visual Studio Code:**

```
agy mcp add cicero /usr/local/bin/cicero mcp
gemini mcp add --scope user cicero /usr/local/bin/cicero mcp
pi mcp add cicero -- /usr/local/bin/cicero mcp
code --add-mcp '{ "name": "cicero", "type": "stdio", "command": "/usr/local/bin/cicero", "args": ["mcp"] }'
```

Visual Studio Code needs **Shell Command: Install ‘code’ command in PATH** from its Command Palette first.

## What it can do

Names aren’t case-sensitive (`cicero status inter` works). If a name isn’t found, `cicero` suggests close matches.

### Inspect and search

| Command | What it shows |
|---|---|
| `cicero status` | Family and style counts, last scan time, locations, and [conflicts](problems.md). Add `--rescan` to scan first |
| `cicero status Inter` | One family and its styles, their status and source. Add `--style Bold` (or PostScript name `Inter-Bold`) for one style’s details, or `--all-styles` for every style |
| `cicero find garamond` | Matching families, searching everything Cicero’s search field does plus licenses, descriptions and URLs inside font files (see [Find](#find)) |
| `cicero coverage Inter --set adobe-latin-3` | Whether a family’s regular style has every character of a [coverage set](character-sets.md), or `--text "Grüße, Łódź"`. Says which it lacks, and exits with code 3 when it lacks some |
| `cicero compare Inter "Source Sans 3" --png out.png` | A PNG showing the same text in each family or style (see [Compare](#compare)) |
| `cicero similar Inter` | The 12 closest-looking families in your library. Add `--style Bold` to match that style |
| `cicero features Inter` | OpenType features and tags for the regular style, or `--style Bold` |
| `cicero document Poster.indd` | Fonts used by a PDF, InDesign, Illustrator or Photoshop file, and whether each is active, inactive, online only or missing |
| `cicero list families` | Every family. Also `tags`, `folders`, `locations`, `foundries`, `coverage` (sets and IDs) or `languages` |

### Change

| Command | What it does |
|---|---|
| `cicero activate <families…>` (alias `on`) | Turns on families, or `--folder "Client A"`, `--tag Licensed`, or `--document Poster.indd`. Add `--style Bold` for one style of a family, more than once for more. Add `--until-quit` for temporary activation (while Cicero is open) |
| `cicero deactivate <families…>` (alias `off`) | Turns off families, or takes `--style`, `--folder` or `--tag` |
| `cicero tag create Proofs --color blue` | Creates a tag (omitting `--color` picks the first unused color). Also `tag add <tag> <families…>`, `tag remove`, `tag color <tag> <color>`, `tag rename <tag> <new>`, `tag delete <tags…>` |
| `cicero folder create "Client A"` | Creates a folder, inside another with `--parent` (up to 5 levels; name a folder in a folder by its path, like `"Client A / Job 12"`), or a smart folder with `--rule` (see [Smart folders](#smart-folders)). Also `folder add`, `folder remove`, `folder move` (`--parent` or `--top-level`), `folder rename`, `folder delete` |
| `cicero rate <families…> --stars 5` | Sets a 1–5 star rating; `--stars 0` removes it |
| `cicero note Inter "Licensed for web"` | Replaces a family’s note (`""` clears it). Add `--append` to add the text on a new line |
| `cicero location add ~/Fonts` | Adds a folder of fonts as a location |
| `cicero export Inter --to ~/Desktop` | Copies font files to a folder or ZIP archive (see [Export](#export)) |
| `cicero trash Inter` | Opens Cicero to confirm moving the families to the Trash |
| `cicero import FontExplorer` | Opens Cicero’s import window (`FontExplorer`, `FontBase` or `FontBook`) |
| `cicero show conflicts` | Opens Cicero’s [Conflicts](problems.md) page |

Good to know:

- Activated fonts go on where their files are. Fonts a document needs that aren’t in your library are listed under `failed`.
- `tag create` and `folder create` change nothing when there’s one of that name already (for a folder, in the same place). `tag rename` and `folder rename` stop when the new name is taken.
- `tag delete` takes the tag off every family. `folder delete` also deletes the folders and smart folders inside the folder. The fonts stay in your library, on or off as they are.

### Find

Words are found where a word begins, in every field: each word must be found in one of them. With words, `find` also reads the license, the description, and the license, manufacturer and designer URLs (OpenType name IDs 13, 10, 14, 11 and 12) of every style from its font file, so it takes longer: about a second for 7,000 styles.

Add `--any` to find the families that have any of the words, not all of them. Each word is a search of its own; words in quotes are one search, and must all be found, as without `--any`. For example, foundries call their trial fonts “Trial”, “Unlicensed” or “Test”: `cicero find trial unlicensed test --any` finds them all.

Add any of these to `cicero find`, with or without words:

| Option | Families |
|---|---|
| `--foundry "Klim"` | from this foundry |
| `--class "Sans Serif"` | in this classification |
| `--released 2019`, `--released 2015..2020`, `--released 2015..` | that came out in a year, or between years |
| `--added 2024`, `--added 2024-03..`, `--added ..2024-03-15` | that came to your Mac on a date, or between dates |
| `--text "Ærøskøbing"` | that have every character of the text |
| `--set latin-m` | that have every character of the coverage set |
| `--language Greek` | whose regular style has the characters of the language, by its name or its ISO 639-3 code (`cicero list languages`) |
| `--missing 3` | with `--text` or `--set`: that may lack up to 3 characters |
| `--tag Licensed`, `--folder "Client A"`, `--location Archive` | with the tag, in the folder, in the location (its name or its path) |
| `--active`, `--inactive` | with a style on, with a style off |
| `--filter bold` | with a bold style. Also `italic`, `condensed`, `extended` or another width, `variable`, `opsz`, `color`, a weight (`hairline` … `extrablack`, or `50` … `950`), `tnum`, `pnum`, `lnum` and `onum`. Give it more than once for more |
| `--sort name`, `--sort added`, `--sort released` | from A to Z, or the latest first |
| `--limit 20`, `--offset 20` | 20 at a time (50 at first; `--limit 0` for all), from the 21st |

For example, `cicero find --class serif --filter italic --set adobe-latin-3 --tag Licensed` lists the licensed serif families that have italics and all of Adobe Latin 3.

Coverage is the coverage of each family’s regular style, as everywhere in Cicero.

### Compare

`cicero compare` draws the families you name in one PNG picture, one under the other, each under a small label with its name. An AI agent can look at the picture when it helps you choose fonts, and not only read their data.

| Option | Does |
|---|---|
| `--text "Grüße, Łódź"` | draws this text. Without it, “Sphinx of black quartz, judge my vow.” A line break in the text starts a new line |
| `--sample pangram` | draws a random pangram in place of `--text` |
| `--sample wikipedia --language de` | draws the start of a random Wikipedia article in place of `--text`, from the Wikipedia in that language. Without `--language`, in your Mac’s language. The answer names the article and gives its link |
| `--all-styles` | draws every style of the families, not only the regular style |
| `--size 72` | the letters’ size in pixels, from 6 to 400 (48 at first) |
| `--width 1600` | the picture’s width in pixels, from 200 to 8000 (1200 at first). Long text goes on to the next line. A picture can have at most 36 million pixels (8000 wide: 4500 high) |
| `--png ~/Desktop/fonts.png` | where to put the picture, a `.png` file. When there’s one already, the command asks before it replaces it. Without it, the picture goes in a temporary folder, and the command says where |

Instead of a family, you can name one style: by its PostScript name (`Inter-Bold`), its full name, or the family’s name and the style’s name (`"Inter Bold"`). Up to 50 styles fit in one picture.

Cicero draws each font from its file, on or off. **When a font doesn’t have a character of the text, Cicero draws the font’s own .notdef glyph in its place:** the shape the font shows for a character it lacks, often a box. It never draws the character from another font. When a font’s .notdef is empty, the place stays empty, as wide as the font makes it. The label says in red which characters the font lacks. When Cicero can’t read a font’s file, the label says so and nothing is drawn for that font. When the file is online only in iCloud Drive, Dropbox or Google Drive, the label says that: download the file in the Finder first.

### Fonts Cicero hides

The command shows the fonts Cicero’s window shows. When **Preferences → General** hides fonts that come with macOS, fonts from Creative Cloud or fonts installed for proofing in Adobe apps, the command hides them too. Add these to any command to show them, or `--no-…` to hide them, only for that command:

| Option | Shows |
|---|---|
| `--system-fonts`, `--no-system-fonts` | the fonts that come with macOS |
| `--adobe-fonts`, `--no-adobe-fonts` | Adobe Fonts, from Creative Cloud |
| `--proofing-fonts`, `--no-proofing-fonts` | the fonts installed for proofing in Adobe apps |

For example, `cicero status Helvetica --system-fonts`. The options don’t change Cicero’s settings. When `--proofing-fonts` or `--no-proofing-fonts` asks for the opposite of Cicero’s setting, the command looks through your fonts first, which takes a few seconds more.

### Smart folders

A smart folder shows the families its rules match. Each `--rule` is a field, a comparison and a value. A family has to match every rule, or with `--any` one of them.

| Fields | Comparisons | Values |
|---|---|---|
| `name`, `designer`, `note` | `contains`, `does not contain`, for a name also `begins with` and `is`, for a designer `is` | text |
| `foundry` | `is`, `is not`, `contains` | a foundry |
| `class`, `tag`, `folder`, `location`, `language`, `coverage` | `is`, `is not` | its name, or a coverage set’s id |
| `weight`, `width` | `is`, `is not`, `less than`, `at least`, `greater than`, `at most` | `bold`, `condensed` or another name, or a number |
| `rating`, `styles` | `is`, `greater than`, `less than`, for a rating also `is not` | a number |
| `status`, `kind`, `figures`, `format`, `feature`, `embedding` | `is`, `is not` | the command lists them when a value isn’t right |
| `added` | `in last`, `not in last` | a number of days |

`find --folder`, `export --folder`, `folder rename`, `folder move` and `folder delete` take smart folders too. `activate --folder` and `deactivate --folder` don’t: name the families `find` lists.

### Export

`cicero export` copies font files into a new folder in `--to`, named after the family, folder, tag or document: `cicero export Inter --to ~/Desktop` makes `~/Desktop/Inter`. Give families, `--folder`, `--tag` or `--document`, and `--style` for single styles of one family. `--zip` makes a ZIP archive.

When there’s one of that name already, the command asks before it replaces it, and the old one goes to the Trash. On a drive without a Trash, like many network drives, an old ZIP archive is deleted for good, and a folder with anything in it isn’t replaced. It never exports into a folder Cicero reads fonts from. Fonts that come with macOS or an app aren’t exported.

### Names and questions

Names must be exact, but capitals don’t matter. When a name isn’t right, nothing changes, and the command says which names are near. When you give more names than one, nothing changes if one of them isn’t right.

`tag delete` and `folder delete` don’t ask first, as in Cicero. A smart folder that used a deleted tag or folder loses that rule.

**While Cicero is open,** Cicero makes the change, so you see it in its window at once. Fonts you turn on or off from the command get a message in Cicero’s window with **Undo**. **While Cicero is closed,** the command makes the change itself, and Cicero has it when it opens.

**Questions:** Cicero asks before it turns on more than 100 families at once, before it replaces an export or a picture, and before it downloads fonts that are online only in iCloud Drive, Dropbox or Google Drive. The command asks the same question in Terminal: type `y` to go on. Add `--yes` to answer yes. A script or agent without a terminal gets the question in the answer (exit code 4), and nothing changes until it asks again with `--yes`.

## How up to date it is

- The list of families is the one Cicero saved the last time it looked through your fonts. `cicero status` says when that was. Cicero looks again by itself while it’s open. `cicero status --rescan` looks through your fonts first: while Cicero is open, Cicero does it and saves what it finds; while Cicero is closed, the command does it and saves it, as Cicero would at its next launch. With sync on and Cicero closed, it isn’t saved: only that one answer is new, so open Cicero to update the list.
- Whether a font is on or off is what macOS says at the moment you run the command.
- What you change in Cicero is in the command’s answers a moment later. What you change with the command is in its answers at once.

## For scripts and agents

Add `--json` to any command. Every answer is one JSON object with `"schema": 1` first. Names are in camelCase, a field without a value is left out (never `null`), and an empty list is written as `[]`. Dates are in UTC, like `"2025-04-02T09:14:00Z"`. Later versions may add fields and new values to fields that have a list of values; a script should ignore what it doesn’t know. Renaming or removing a field would come with `"schema": 2`.

In MCP tools, each command’s options become inputs in camelCase without `--`: `--all-styles` is `allStyles`, and `--system-fonts` is `systemFonts` (`false` for `--no-system-fonts`). The names a command takes are `family`, `families`, `names`, `words`, `tag` or `folder`, as in its `--help`.

### A family

`find` and `list families` answer `{ "schema": 1, "families": [...], "total": 120, "limit": 50, "offset": 0 }`, each family with:

| Field | |
|---|---|
| `id` | the family’s name as its fonts give it; every command takes it |
| `name` | the name Cicero shows, maybe in your Mac’s language |
| `foundry` | the foundry Cicero shows it in, with your changes |
| `manufacturer` | the foundry as the font files name it |
| `class` | the classification Cicero shows it in |
| `status` | `active`, `inactive`, `partial` (some styles on), `appOnly` (on in one app only, named in `app`), `system` (comes with macOS) |
| `styleCount`, `onlineOnlyFileCount` (font files of the family that are online only, so not counted in its styles), `tags`, `folders` (`id` and `name`), `rating` (1–5), `added`, `released` (a year) | |
| `version`, `designer`, `vendorID`, `fsType` (`installable`, `editable`, `previewAndPrint`, `restricted`) | `"mixed"` when the styles differ |
| `coverage` | `characterCount`, and `largest`: the largest Latin S–XL (`latin`) and Adobe Latin (`adobeLatin`) set the regular style has, as a list with one id, or none |

`status <family>` adds `note`; `description`, `copyright`, `designerURL`, `manufacturerURL`, `license` and `licenseURL`, read from the font files (`"mixed"` when the styles differ); `coverage.sets`, every coverage set the regular style has completely; and `styles`. Each style has `name`, `postScriptName`, `weight` (1–1000), `italic`, `width` (1–9), `status` (`active`, `inactive`, `appOnly`), `path`, `indexInFile`, `otherCopies` (other files with the same font) and `axes` (for a variable font: `tag`, `name`, `value`, `minimum`, `maximum`, `default`). An active style has `activeFrom`:

| `activeFrom` | The style is on |
|---|---|
| `fontsFolder` | from your Fonts folder |
| `cicero` | from [Cicero’s Library](activating.md#ciceros-library) |
| `inLocation` | where it is, in a location or added file, turned on by Cicero |
| `untilQuit` | until Cicero quits |
| `whileAppOpen` | while an app is open; `apps` names those apps |
| `allUsers` | from `/Library/Fonts`, for every account |
| `macOS` | as part of macOS |
| `adobeFonts` | from Adobe Fonts, through Creative Cloud |
| `other` | turned on by another app |

With `--style` or `--all-styles`, a style also has `version`, `released`, `designer`, `designerURL`, `manufacturer`, `manufacturerURL`, `vendorID`, `description`, `copyright`, `license`, `licenseURL`, `fsType` and, for the regular style, `coverage`.

### A change

Every change answers `{ "schema": 1, "changed": ["Inter"], "unchanged": ["Roboto"], "failed": [] }`: the families (or the tag or folder it made) that changed, those that were as asked already, and each file that couldn’t be turned on or off, as `{ "family", "path", "reason" }`.

For a font a document needs that isn’t in the library, `failed` has only `family` and `reason`.

`trash`, `import` and `show` answer as soon as Cicero shows its question or page: `{ "schema": 1, "openedInCicero": "trash", "families": ["Inter"] }` (`openedInCicero` is `trash`, `import` or `conflicts`; `families` only for `trash`). To see what you decided, ask with `cicero find`.

### Other answers

- `similar`: `family`, `style`, and `families`, the closest first, each as in `find`.
- `features`: `family`, `style`, and `groups`, each with its `name` and `features` (`name`, `tag`; a feature of an old Apple font has no tag).
- `document`: `path`, and `fonts`: `name` (as the document gives it), `family`, `style`, `postScriptName`, `status` (`active`, `inactive`, `onlineOnly` or `missing`) and `embedded` (in a PDF).
- `export`: `path` (the folder or ZIP archive), `families`, `fileCount`, and `failed` (`family`, `reason`).
- `list languages`: `id` (ISO 639-3), `name`, `autonym` (its name in the language), `scripts`, `speakers`.
- `status`: `familyCount`, `styleCount`, `onlineOnlyFileCount` (font files in your locations that are online only), `activeFamilyCount`, `lastScan`, `hidden` (the fonts this answer leaves out: `systemFonts`, `adobeFonts`, `proofingFonts`), `locations` (`id`, `name`, `path`), `problems` (`kind`: `installedTwice`, `missing`, `unreadable`, `external`, `duplicates` or `sharedNames`; `message`; `paths`).
- `coverage`: `family`, `style`, `set` or `text`, `covered`, `missingCount`, `missing` (`character`, `unicode` like `"U+0151"`).
- `compare`: `png` (the picture’s full path), `width` and `height` (in pixels), `text`, `sample` (`pangram` or `wikipedia`, with `--sample`), `article` (with `--sample wikipedia`: its `title`, `url` and `language`), `size`, and `samples`, from the top of the picture: `family`, `style`, `postScriptName`, `path`, `missingCount`, `missing` (as for `coverage`), and `unreadable: true` when Cicero can’t read the font’s file.
- `list tags`: `name`, `color`, `familyCount`, `onlineOnlyFamilyCount` (families whose font files are all online only, not in `familyCount`). `list folders`: `id`, `name`, `parent` (the id of the folder it’s in, left out for a folder at the top), `path` (`"Client A / Job 12"`), `familyCount` (with the folders inside it), `ownFamilyCount` (without), `onlineOnlyFamilyCount`, `smart` (`true` for a smart folder). `list locations`: `id`, `name`, `path`. `list foundries`: `name`, `familyCount`. `list coverage`: `id`, `name`, `group` (`latin`, `adobeLatin`, `google`, `unicode`, `custom`), `characterCount`.

### Errors

An error is `{ "schema": 1, "error": { "code": "notFound", "message": "…", "suggestions": ["Inter"] } }`, and the command exits with the codes below. A question adds `"question": { "kind": "manyFamilies", "title": "Activate 120 Families?", "message": "…" }` (`kind` is `manyFamilies`, `onlineOnly` or `replace`).

| Exit code | `code` | |
|---|---|---|
| 0 | | it worked |
| 1 | `invalidArgument`, `unreadableUserData`, `appNotOpen`, `failed` | something in the command is wrong (an unknown option or a missing name too), Cicero’s data can’t be read, `--until-quit` while Cicero is closed, or something else went wrong (like a `--png` folder that isn’t there) |
| 2 | `notFound`, `ambiguous` | no family, style, tag, folder or set of that name (`suggestions` has near names), or more than one (`suggestions` says which) |
| 4 | `needsConfirmation` | the change asks first; nothing changed. Ask the user, then run it again with `--yes` |
| 5 | `busy` | Cicero is open but didn’t take the change within 5 seconds, or another `cicero` command was making one; nothing changed |

`activate` and `deactivate` exit with 6 when a file couldn’t be turned on or off or a document’s font isn’t in the library, also when others could, and `export` when a font couldn’t be exported. A font in a shared app folder counts too, since it stays on in its app (see [Activating fonts](activating.md)). The answer is the same as with 0: `failed` lists those files and why, `changed` the families that did change.

`coverage` exits with 3 when the family lacks characters. It isn’t an error: the answer is the same as with 0, with `"covered": false`. A script can ask `if cicero coverage Inter --set adobe-latin-3 > /dev/null` without reading the JSON. When the font file is online only, Cicero can’t read its characters: `coverage` fails with `failed` (exit 1) until you download the file.

A family whose files are all online only isn’t in the library until you download them. Commands that name it answer `notFound` and say that it’s online only. `cicero activate` with `--yes` downloads it and turns it on. When some of a family’s styles are online only, `status`, `find` and `list families` say how many font files are, in the text they show.

## Questions

### Why does a command hang?

When a network drive it needs doesn’t answer, a command waits and Control-C can’t stop it. Reconnect the drive to let the command finish, or close the terminal tab or window. macOS may also give up on the drive by itself after a few minutes.

### Does the command change anything?

Only `activate`, `deactivate`, `tag`, `folder`, `location`, `rate` and `note` change things. `trash`, `import` and `show` open Cicero, where you decide. The other commands only read what Cicero saved. `compare` writes only its picture, and `export` only its copies. `--rescan`, while Cicero is closed, updates Cicero’s saved list of fonts, as Cicero would at its next launch. The options for hidden fonts don’t change Cicero’s settings.

### What if the command stops while it turns fonts on or off?

If the command stops in the middle, for example because you press Control-C or the Mac switches off, some fonts can be on or off without Cicero knowing it. The next `cicero` change, or Cicero when it opens, puts this right. It doesn’t turn fonts on or off again. It notes which fonts are on and off now.

### Can the command and Cicero change things at the same time?

No. Only one of them changes Cicero’s data at a time. While Cicero is open, the command asks Cicero to make the change. While Cicero is closed, the command makes it, and a Cicero that opens meanwhile waits until it’s done. If that takes more than a moment, Cicero says what it waits for, and you can quit it.

### Why doesn’t it find a font that comes with macOS?

When **Show system fonts** is off in **Preferences → General**, the command leaves those fonts out too, as Cicero’s window does. It says so when you ask for one by name. Add `--system-fonts` to see them (see [Fonts Cicero hides](#fonts-cicero-hides)).

### How do I remove the command?

Open **Preferences → CLI & MCP** and click **Remove**. Or in Terminal, type `sudo rm /usr/local/bin/cicero /usr/local/share/zsh/site-functions/_cicero /usr/local/share/bash-completion/completions/cicero /usr/local/share/fish/vendor_completions.d/cicero.fish`. Cicero itself stays as it is.

To take Cicero out of your agent app, type `claude mcp remove --scope user cicero`, `codex mcp remove cicero`, `agy mcp remove cicero`, `gemini mcp remove --scope user cicero` or `pi mcp remove cicero`. For the other apps, take `cicero` out of their file: `claude_desktop_config.json` for Claude Desktop, `~/.cursor/mcp.json` for Grok Build (Cursor). In Visual Studio Code, choose **MCP: Open User Configuration** in the Command Palette.
