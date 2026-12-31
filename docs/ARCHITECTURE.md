# Architecture

How Cicero’s code is organized, and the traps to know before you change it.

- [Packages](#packages)
- [The core](#the-core): fonts, the library, activation
- [Sync across Macs](#sync-across-macs)
- [The cicero command](#the-cicero-command)
- [The app](#the-app)
- [Rules](#rules): safety, speed and SwiftUI traps
- [Building and releasing](#building-and-releasing)

## Packages

| Folder | Holds |
| --- | --- |
| `Sources/CiceroCore` | Fonts, the library, activation, coverage and user data. No UI |
| `Sources/CiceroCommands` | The `cicero` command’s commands, as functions from input to a JSON value |
| `Sources/CiceroTool` | The command itself: arguments, `--json`, text for people, the MCP server |
| `Sources/CommandMain`, `Sources/MCPMain` | Start the command (`cicero-tool`) and its MCP server (`cicero-mcp`) |
| `Sources/Cicero` | The app, in SwiftUI. Everything runs on the main actor by default |

The three programs share their code as one dynamic library, `libCiceroShared.dylib`, from a package of its own (`Sources/Package.swift`), so the app holds it once. The tests stay out of the public repository.

Dependencies: Sparkle for updates (app only), Swift Argument Parser for the command, and the Model Context Protocol Swift SDK for `cicero mcp`.

## The core

Plain Swift and CoreText with Swift 6 strict concurrency.

### Model and library

- **`FontFace`** is what a file says about one face, **`LibraryFace`** its state in the library, and **`Family`** its faces plus everything lists and filters need, computed once. A family’s `name` is the one it shows, in the Mac’s language. Its `id` is the fonts’ own, and user data is keyed by it.
- **`LibraryScanner`** finds font files, reads new and changed ones and builds an immutable `Library` off the main thread. Each file read goes into a cache at once, so neither a replaced scan nor quitting loses it. A `fingerprint` lets the app skip scans that changed nothing.
- **`LibraryCache`** saves the library, and `savedLibrary` restores it at the next launch, so the window opens with the fonts in it.
- **`FolderWatcher`** (FSEvents) says when font files come or go.

### User data

`UserData` is everything the user set up. `UserDataStore` saves it as JSON, off the main thread. Some names differ from the UI:

| In the code | In the UI |
| --- | --- |
| Watched folders | Locations |
| Sets, smart sets | Folders, smart folders |
| Problems | Conflicts |

### Activation

`ActivationEngine` copies, registers, deactivates and trashes fonts. It takes and returns `ActivationRecords`, so the app owns the state. `FontRegistrar` hides CoreText, so tests never touch the system.

- Every change goes through macOS’s font service and waits for it. A file counts only once the service reports it active.
- Files in a Fonts folder are turned off where they are with `CTFontManagerEnableFontDescriptors`, as Font Book does. Others are unregistered, before they move.
- `FontLibrary.swift` handles Cicero’s Library: family folders, checks of the destination, and moves.
- For Microsoft Office, a font that’s on for good from the Library or a location can have a copy in the user’s Fonts folder. `ActivationRecords.office` ties the two together, and the scanner shows them as one font. Verify the copy before removing it, and never remove an unrelated file at the same path.

### Coverage and similarity

- **`CoverageIndex`** works out which characters, languages (`LanguageCatalog`) and character sets (`CharacterSetCatalog`) each family has, in the background, and caches it.
- **`MeasurementIndex`** does the same for similar fonts. `LetterMeasurements` measures letters from their outlines, and `LetterEmbedding` turns pictures of them into 128 numbers with a small Core ML model ([how it’s made](../scripts/embedding/README.md)).
- **`SimilarFonts`** ranks the nearest families by both.

### Rendering and files

- **`FontLoader`** makes fonts straight from files, so inactive ones preview too. It prefetches only the families in and near view.
- **`LigatureGroup`** and `GSUBSubstitutions` read ligatures from the font’s tables. They check every offset, so a damaged table gives fewer ligatures, never a crash.
- **`DocumentFonts`** reads the fonts a PDF, IDML, InDesign, Illustrator or Photoshop file uses, and `FontMatcher` finds them in the library.
- **`FontExporter`** and **`LibraryBackup`** build exports and backups in a private folder on the destination’s disk and move them into place once complete.
- **`LibraryImport`** adds what `FontExplorerImport`, `FontBaseImport` and `FontBookImport` read from the other app. It only ever adds to Cicero, and never changes the other app’s library.
- **`AppLocation`** moves Cicero to the Applications folder.

### Measuring

`Signposts.swift` marks activation, scans and coverage for Instruments. `Measurements.swift` and the app’s `MeasureRun` are only compiled with `MEASURE=1 scripts/build-app.sh`, never into a version for users.

## Sync across Macs

The shared Library folder holds the font files and a hidden `Cicero Sync` folder. The cloud service or network drive moves the bytes; Cicero has no server.

- **Files.** Each Mac writes only its own `<device UUID>.cicerosync`. `SyncFolder` reads everyone’s, and `SyncStore` keeps the local state and the pending write.
- **Merge.** `SyncState+UserData` maps shared fields to keys. For each key, the greatest `SyncStamp` (time, counter, device, step) wins, deletions included. Edits made while disconnected or switched off are recorded too.
- **Stays local:** locations, preferences, registration paths, and temporary and app folder activation. Linked apps are found on each Mac by bundle identifier.
- **Exchange.** A local change starts one after three seconds; a folder watch, switching to Cicero and regular checks do too. `LibrarySync` prepares it off the main actor. `SyncFlow` hands it to `AppModel.receiveSync`, on the same queue as imports, restores and activation.

Rules for changing it:

- **Exchange:** it needs the app lock and writable user data. Check the revision, the root, availability and editing state again in `receiveSync`, and discard stale work. Save the user data before you commit the exchange.
- **Showing isn’t editing:** `SyncSession` compares with the last values shown, so displaying a repaired folder tree doesn’t create an edit.
- **Joining** backs up the local setup, keeps what only one side has and uses one side for each difference. It never replays old switches.
- **Large deletions pause** (`SyncSession.Changes.isLargeDeletion`): ten or more items that are at least a quarter of all items, or a hundred or more memberships that are at least a quarter of all memberships.
- **Trashing a shared font** removes its shared file. The last shared copy of a family takes its tags, notes and folders with it, but a family that’s only on this Mac keeps them.
- **Versions:** keep the active copy while the chosen version is unavailable or an open app prevents the switch. Before cleaning up, check the kept version and its upload. An upload seen as incomplete blocks cleanup until it’s confirmed. Only when the service never said so may no answer count as uploaded, after a delay.
- **Leaving:** turning sync off leaves the shared folder intact and copies the Library to a private folder, when the shared one can be reached. Restoring with Replace stops sync first. For a removed Mac, `LibraryDeparture` saves the private root and `UserData.departure` together, so an interruption can resume.

## The cicero command

- **Commands never print.** Each is a function that takes its options and a `LibraryContext` and returns a `JSON` value or throws a `CommandError`. `CiceroTool` prints it, as JSON or as text.
- **Reading.** `LibraryContext` loads what the app saved and answers with the core’s own filters, as the app does. An unreadable user-data.json stops the command rather than being set aside.
- **Changing.** `WriteDispatcher` checks `app.lock`. While Cicero is open, the command leaves a request in `Requests/`, and the app makes the change. While it’s closed, the command holds the lock and makes the change itself (`ClosedAppWriter`). While another command holds it, the command waits. `trash`, `import` and `show` always open Cicero. Before turning fonts on or off, `ClosedAppWriter` saves what each font should be, so the next holder of the lock can finish an interrupted change.
- **MCP.** `cicero mcp` makes a tool of each command from its Argument Parser definition. It continues as `cicero-mcp`, the same process, so Activity Monitor shows it by that name.
- **Tests** move Cicero’s files with environment variables (`ToolEnvironment`).

In the app, `CommandLineTool` installs the command and `AgentSetup` writes the prompt that lets an agent add Cicero itself.

## The app

Views are grouped by window: `Sidebar/`, `Browser/`, `FontPage/`, `Info/`, `Windows/` and `Settings/`, with shared pieces in `Components/`.

- **`AppModel`** holds the current `Library`, the `UserData` and what the windows show. It runs activations one at a time, so their records never overwrite each other. Switches move when clicked, and the scan after the operation confirms them.
- **`shownLibrary`** is what lists show while a scan reads new files. Everything else uses `library`, the last complete one.
- **Adding files** goes through `AppModel.open`, from the Finder, a drop or Add Fonts. `AddedDuplicates` finds fonts the library already has.
- **`ClassificationGuesser`** asks Apple Intelligence about families nothing in their files classifies. Guesses rank below the user’s choices.
- **`QuickLook`** uses a panel that can’t become key, so the main window keeps the keyboard.
- **`TextEditingKeys`** gives ⌫, ⌘⌫ and ⌘ with arrow keys to a focused text field before the menus can take them.
- **`Updates`** starts Sparkle only from an .app bundle, since a `swift run` binary has no feed.

The app runs on macOS 15. What it uses of macOS 26 is behind `#available`, mostly in `Components/Compatibility.swift`.

## Rules

### Safety

- Fonts Cicero removes go to the Trash. Conflicts only offers spare copies: `SpareCopies` decides, and `moveToTrash` asks it again right before trashing. Only Move to Trash, which the user confirms, takes the last copy.
- A restore never writes over a file. An export or backup never replaces a folder that holds fonts Cicero uses. A replaced export or backup goes to the Trash. On a disk without one, it’s deleted for good, so never a font or a folder with anything in it (`ItemReplacement`).
- Trust nothing in a backup, a document or another app’s library. A restore puts back only font files, and only into font locations.
- Everything that trashes takes the trash as a parameter, so tests never touch the user’s.
- What Cicero sends, and when, is in [Privacy](../help/privacy.md). Keep the two in step.

### Speed

- Anything that walks the whole library or reads files happens in CiceroCore, off the main thread, and only when its inputs change. Views read precomputed values.
- Lists that `AppModel` hands to views are cached by the inputs they depend on.
- Don’t save each keystroke to `UserDefaults`. SwiftUI redraws every view with an `@AppStorage` whenever anything is saved there. `TesterTextStore` saves a second after typing stops.

### Long lists

- Use lazy stacks for families, never `Table` or `List`: AppKit’s tables make every row whenever an accessibility client walks the window, which blocks the main thread for minutes.
- Draw a row as one `Canvas`, not a view for each cell (`RowCanvas`, `GlyphGridRow`). Separate cells dropped fast scrolling from 120 to 30 frames a second. Clicks are told apart by place, and only the row under a resting pointer has real cells. A live control or `onHover` on every row halves the speed again.
- Never put a lazy stack or grid inside another, and only put rows of about one height in one. Otherwise the stack’s guesses of its height swing, and the page lays itself out again and again at full CPU.
- No SwiftUI accessibility elements for each cell. SwiftUI kept hundreds for every row, and one font page grew to 1.4 GB.
- No `GeometryReader` over the rows. On macOS 15 it left rows undrawn. Get a cell’s frame from the row’s AppKit view instead (`CellPopover`).
- A row doesn’t hold the list it’s in, since SwiftUI compares all of it on every update. Rows hold a `FamilyOrder`, equal only to itself.

### Other SwiftUI and AppKit traps

- **Sizes from geometry** come from a width that doesn’t depend on them, so a layout settles in one pass.
- **No `ViewThatFits` around controls.** It builds every choice again on each change, which made typing on the font page take a third of a second per letter. Use a `Layout` (`TesterControls`).
- **Text that isn’t cut off.** `Text` and `TextEditor` clip glyphs at the font’s ascent and descent, and about one font in ten draws past them. Use `FontText`, `SampleEditor`, or `FontLine` in lists.
- **The Info panel** is an overlay on the split view, because a pushed page replaces the whole detail column and drops whatever is wrapped around it. Each page makes room for the panel itself (`DetailPage`).
- **Sidebar drags.** The sidebar is a SwiftUI `List` with AppKit’s `.gap` drop feedback. As a drag leaves it, AppKit asks about child index -2, and SwiftUI crashes. `SidebarDataSource` answers that question instead; without it, there must be no gap.
- **Toolbar glass** on macOS 26 can keep the wrong appearance after a switch to Dark. `toolbarGlassFollowsAppearance()` makes the top edges hard for a tenth of a second to renew it.

## Building and releasing

- **`scripts/build-app.sh`** builds `build/Cicero.app`, optimized for size. `--debug` is quicker to build and slower to run. Debug symbols go to `build/dSYMs`.
  - Code is signed inside out, never with `--deep`.
  - The script passes the SDK to the link step. Without it, macOS would treat Cicero as built for macOS 15, with that version’s behavior.
- **`scripts/release.sh`** signs with the Developer ID and notarizes the app and the disk image.
- **`scripts/publish.sh`** signs the disk image for Sparkle and uploads it with the appcast to a GitHub release. If that version’s release exists, it replaces the files in place.
- **`scripts/nightly.sh`** publishes main as `<next version>-nightly.<UTC date>.<UTC time>`. The date and time are also the build number.
- **`scripts/stable.sh`**, started by hand, publishes the latest nightly’s commit as the version it previewed, then commits the version, build and notes to main.
