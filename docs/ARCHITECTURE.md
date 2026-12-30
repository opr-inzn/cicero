# Architecture

Cicero is a SwiftPM package with three programs and a test target, which stays out of the public
repository. What they share is a package of its own (`Sources/Package.swift`), built as one dynamic library,
`libCiceroShared.dylib` in the app's Frameworks folder, so the app holds that code once. Its dependencies are Sparkle (a binary framework, used by the app target only) for updates, Swift
Argument Parser for the `cicero` command's arguments, and the Model Context Protocol Swift SDK for `cicero mcp`.

```
Sources/CiceroCore      fonts, the library, activation, coverage, user data — no UI
Sources/CiceroCommands  the cicero command's commands, as functions from input to a JSON value
Sources/CiceroTool      the cicero command: arguments, --json, text for people, the MCP server
Sources/CommandMain     starts the cicero command (product cicero-tool)
Sources/MCPMain         starts its MCP server (product cicero-mcp)
Sources/Cicero          the app (SwiftUI); everything runs on the main actor by default
Tests/CiceroCoreTests
```

## CiceroCore

Plain Swift and CoreText, Swift 6 strict concurrency, every public type `Sendable`.

- **Model** (`Model/Font.swift`): `FontFace` (what a file says about one face), `LibraryFace` (a face's
  state in the library), `Family` (faces plus everything lists and filters need, computed once, the
  classification among them). `LetterShapes` (`Library/`) judges serif, sans serif or monospaced from the
  outlines and widths of a few letters when the scanner reads a face whose file doesn't say; the answer is
  cached with the face. `LocalizedNames` (`Library/`) reads the family's names in other languages from the name
  table, all of them, cached with the face, and picks the one for the Mac's languages: a `Family`'s `name` is the
  one it shows, its `id` the fonts' own, which the user's data keys by.
- **Library** (`Library/`): `LibraryScanner` finds font files (CoreText's active fonts, macOS's font folders,
  which CoreText's lists don't cover entirely, the Fonts folders, watched folders (the sidebar's Locations), files added one at a time, the Inactive folder), reads new or changed files
  with a stamp-keyed cache, and builds an immutable `Library` snapshot off the main thread. Each file read goes into
  the cache at once, which is written every 2 s while reading goes on and by `flush` as the app quits, so neither a
  scan that's replaced nor quitting loses what was read; its progress says it updates rather than identifies when most
  of the files it reads are in the library on screen (the last one built, else the one restored at launch). While it reads
  new files, `showParts` builds a library of what is read so far, after 0.15 s (0.5 s when changed files are read too) and then less and less often, unless a listed
  file waits to be read again. A `fingerprint`
  lets the app skip rescans that changed nothing. `LibraryCache` saves each library a scan builds that differs from the
  last one saved, in the face cache's binary layout, and `savedLibrary` reads it back for the next launch's window, on a thread of its own from the start of the launch
  (`SavedLibraryRead`): the first thing asking for `AppModel.library`, and the first scan, wait for the rest of it. `FolderWatcher` (FSEvents) says when font files come or go
  in the scanned folders, and when an added file changes: it watches the file's folder, which then speaks
  only for that file. The walks of the watched folders travel with the scan's find (`Find.walks`), so a scan after
  CoreText's fonts-changed notice replays them instead of walking again.
- **Data** (`Data/`): `UserData` is everything the user set up (watched folders, added font files, sets and smart sets,
  which the UI calls folders and smart folders, tags and their colours, ratings, notes, foundry names, character sets,
  sidebar choices, install method, activation records).
  `UserDataStore` saves it as JSON, coalesced and off the main thread.
- **Activation** (`Activation/`): `ActivationEngine` copies, registers in place, registers for the
  session, deactivates and trashes. It takes and returns `ActivationRecords`, so the app owns the
  state and the engine stays testable; `FontRegistrar` hides CoreText so tests never touch the system.
  Every change goes through fontd and waits for it (copies are registered too; files in a Fonts folder
  are turned off there with `CTFontManagerEnableFontDescriptors`, as Font Book does, and others
  unregistered, also before they move), and a file only counts once fontd reports it active: when an operation returns,
  every app already has the result. `SystemActivationTests` (opt-in) checks that against the real system.
  The app supplies the Library root from `UserData.fontLibraryPath`. `FontLibrary` handles family folders,
  destination checks and moves. Copy and Move put additions there. Leave Files in Place uses the original.
  For permanent activation of a Library font, `ActivationEngine` maintains a local file in the user’s Fonts
  folder for Microsoft Office. `ActivationRecords.office` associates the source with its `OfficeCopy`.
  Verify the copy before taking it away. Never remove an unrelated file at the same path. The scanner
  presents the Library source and its copy as one font. Temporary registrations and fonts in a user’s
  location stay in place. Earlier active Library fonts can acquire their copies through Make Available.
- **Signposts** (`Signposts.swift`): os_signpost intervals (subsystem com.maximilianinzinger.Cicero) for activation
  (copy, register, confirm), scans (find, parse, build, save cache), restoring the saved library, applying a library, and coverage,
  for timing them in Instruments.
- **Measurements** (`Measurements.swift`): the app performance runs' timings (Tests/E2E/app-perf), compiled only into
  their builds (`-D CICERO_MEASURE`, `MEASURE=1 scripts/build-app.sh`), never into one for users: `build-app.sh`
  refuses a binary without `MEASURE=1` that has them. Signpost intervals in an App category (list rebuilds, font files
  read on the main thread), and, while `CICERO_MEASURE` names a file, a JSON line per timing there and a watchdog
  thread that records every main-thread stall over 250 ms. Each hook in the app is inside `#if CICERO_MEASURE` too.
- **Coverage** (`Coverage/`): `ScalarRanges` (characters a face has), `LanguageCatalog` (Hyperglot),
  `CharacterSetCatalog` (Latin S–XL, Adobe Latin, Google Fonts sets, custom sets), and
  `CoverageIndex`, which works out every family's coverage in the background and caches it on disk.
- **Similarity** (`Similarity/`): `LetterMeasurements` measures a face's letters from their outlines (x-height,
  weight, contrast and stress, widths, spacing, slant, serifs, aperture, squareness, the a's and g's stories,
  monospacing), with `LetterShapes`' outline runs; `LetterImages` draws 19 of its letters small, on one baseline and
  x-height, with their advances, and `LetterEmbedding` turns them into 128 numbers with a small Core ML model
  learned from Google Fonts (Resources/LetterEmbedding.mlpackage, made by scripts/embedding), close together for
  faces that look alike;
  `MeasurementIndex` measures and embeds every family's regular style and one style of each other kind (italic, condensed…) in the background after coverage and caches
  the results on disk, as `CoverageIndex` does; `SimilarFonts` ranks the families nearest one, measure by measure in
  fixed steps, weighted, and by the embedding's distance. The app keeps one `SimilarFonts` for the listed families
  and makes it again when the library, the measurements or the user's data change.
- **Rendering** (`Rendering/`): `FontLoader` makes CTFonts straight from files (so inactive fonts
  preview) and prefetches them four files at a time: after a scan the browser's first 200 families, for a new list
  (a search, a sidebar item) its first 60, and in the grid and the list the families around those coming into view,
  mostly after them (`ReadAhead`), not every family (4.7 s of CPU at each launch at 20,000 families). A prefetch has the whole file read ahead
  (`F_RDADVISE`), glyphs included, not just the tables a descriptor needs.
  Feature groups, font info and glyph sections. `LigatureGroup` reads a face's ligatures from its GSUB table
  (`GSUBSubstitutions`, which checks every offset, so a damaged table gives fewer ligatures, never a crash) and maps
  their components back to characters through the cmap. `CharacterCodes` writes a character's U+ code and HTML
  entities for the glyph map.
- **Documents** (`Documents/`): `DocumentFonts` reads the fonts a PDF (CGPDF), IDML (`unzip -p`), InDesign or
  Illustrator file (XMP) or Photoshop file (text layers) uses, trusting nothing in the file, and matches them to the library with `FontMatcher`
  (`Library/`: by file, PostScript name, or family and style names).
- **Problems**, **Caches**: finding conflicts, duplicates, missing and damaged files; clearing the
  font caches of macOS, Adobe apps and Microsoft Office. `SpareCopies` says whether files can go without
  taking a face's last copy with them; Conflicts offers to remove a file only then, and `moveToTrash`
  asks it again for those files right before trashing them.
- **AppLocation** (`AppLocation.swift`): whether a bundle is in an Applications folder, where a moved copy
  goes and what happens to the original (`move`), the path a translocated app was opened from
  (Security.framework SPI looked up with dlsym), and the copy that strips quarantine (`install`, whose
  Trash tests replace).
- **Backup** (`Backup/`): `FontExporter` copies families' files into a folder or a ZIP archive;
  `LibraryBackup` writes and reads `.cicerobackup` archives (manifest, user data, font files),
  puts fonts back without writing over anything, and merges activation records for this Mac.
  Restoring trusts nothing in the archive: only font files, only into font locations, and only
  records about those. Exports and backups are built in a private folder on the destination's disk
  and moved into place once complete (`ItemReplacement`), and never replace an item holding fonts
  Cicero uses. Both take URLs, so tests run in temporary folders; ZIPs are made and read with `ditto`.
- **Import** (`Import/`): `FontExplorerImport` reads FontExplorer X Pro's SQLite database (a copy, opened
  through `SQLiteFile`, the system's SQLite, read-write so copied WAL logs replay) or its backups, and
  `FontBookImport` Font Book's
  `.collection` archives (their font descriptors read as attributes, without AppKit), and `FontBaseImport` FontBase's
  IndexedDB (through `ChromiumIndexedDB`: LevelDB, Snappy, Chromium's keys and blob files, V8 values), into an `ImportedLibrary`:
  fonts named by file, PostScript name or family and style, sets, smart sets with their rules already in Cicero's
  terms, labels as tags, ratings, comments, activation history. `LibraryImport` adds the other app's fonts to the user data,
  then, once a scan has read them, matches the rest to the library and adds it, only ever adding.

## Sync across Macs

- **Storage.** The Library root holds the family folders and `Cicero Sync`. Each Mac writes its own
  `<device UUID>.cicerosync` there. `SyncFile` carries the library and device identities, Mac name,
  format and data versions, state and optional check-in. The header includes the uncompressed length
  and checksum for the compressed JSON. `SyncFolder` reads the shared files. The folder provider moves
  the bytes. `SyncStore` keeps `sync.cicerosync` and the pending write `sync-pending.cicerosync` locally.
- **Merge.** `SyncState+UserData` maps shared fields to keys. These cover folder structure, membership,
  app links, smart rules, tags, ratings, notes, coverage sets, foundries, classifications and shared
  sidebar order. Resolve linked apps locally by bundle identifier. Keep locations, preferences and
  registration paths local. `SyncSession` compares with the last values shown so displaying a repaired
  tree does not create an edit. Per key, the greatest `SyncStamp` (time, counter, device, step) wins,
  including a deletion. Record edits while disconnected or switched off.
- **Exchange.** Open with the local file’s modification date and whether it loaded intact. Require the
  app lock and writable user data. A local change schedules an exchange after three seconds. A folder
  watch, app activation and periodic checks also trigger it. `LibrarySync` prepares changes off the main
  actor. `SyncFlow` passes incoming data to `AppModel.receiveSync` on the same queue as imports, restores
  and activation. Check the revision, current root, availability and editing state again there. Discard
  stale work and retry. Save the user data before committing the exchange.
- **Join.** A new participant keeps one-sided entries and uses one column for all differing entries after
  backing up the local setup. A former Library with files can remain a location. Sharing those files is
  a separate choice. A returning participant uses its saved record. Joining does not replay old switches.
  Sync activation publishes and follows subsequent permanent changes to shared styles when enabled on
  this Mac. Temporary activation remains local. The large activation prompt can defer incoming turn-ons.
- **Deletions.** `SyncSession.Changes.isLargeDeletion` checks two populations separately. Pause at ten
  or more removed items making up at least a quarter of the items, or at a hundred or more removed
  memberships making up at least a quarter of the memberships. Review can restore shared values or
  authorize removal. Trashing a shared font also removes its shared file. The last shared family copy
  takes the family’s organization with it. A local-only family keeps its details.
- **Versions.** Version choices travel separately from the font files. Keep the active copy while the
  chosen version is unavailable or an open app prevents a switch. Cleanup checks the retained version and
  upload status. An explicit incomplete upload blocks cleanup. Without a provider answer the acceptance
  delay applies. Keep Both leaves the versions available.
- **Departure.** Turning sync off preserves the record and leaves the shared folder intact. With the folder
  available, copy to a private Library. Replace in Restore must stop sync before replacing the setup.
  Remove verifies the peer and records its removal under `removed/<device>`. On receipt, the departing
  Mac records the receipt first. `LibraryDeparture` stages a private Library. Save the private root and
  pending `UserData.departure` together so an interruption can resume the handoff. Preserve available
  active fonts and report missing files. The removed Mac must join again. Folder access is independent.

## The cicero command

- **CiceroCommands**: each command is a function that takes its options and a `LibraryContext` and returns a `JSON`
  value (an ordered object, so `schema` comes first and fields stay where the contract puts them; a nil field is left
  out) or throws a `CommandError` (code, message, near names, exit code). Commands never print. `LibraryContext` loads
  what the app saved: user-data.json (strictly: an unreadable file stops the command rather than being set aside),
  `LibraryScanner.savedLibraryAsNow` (the saved library, each face on or off as macOS has it now, without a scan),
  `CoverageIndex.loadSaved`, `MeasurementIndex.loadSaved` and `ClassificationGuesses` for the guessed classes, then
  answers with the core's `FamilyFilters` and `UserData` rules, as the app does. `Names` finds what a typed name means,
  or the near names. `Describer` makes families and styles into the contract's JSON, reading what the caches don't keep
  (URLs, license, copyright, axis ranges) from the files. `ToolEnvironment` says where Cicero's files are; environment
  variables move them for the tests, and `CICERO_FAKE_REGISTRAR` gives a list of active files in place of macOS.
- **Changes** (`Write`, `Dispatch`, `Requests`; `AppLock` in CiceroCore): a change is a `WriteCommand` (names as typed) in
  a `WriteRequest`. `WriteRunner` looks the names up, asks `ActivationQuestions`, and makes it through a `Writer`: the
  app's `AppRequestWriter` while it's open, `ClosedAppWriter` while it's closed. `WriteDispatcher` picks one: the free
  `app.lock` means closed (the command holds it while it writes); held by the running app means `Requests/`, where the
  app's `CommandRequests` takes the request by renaming it and answers in JSON (`JSON(text:)` reads it back in order).
  `ClosedAppWriter` saves what each font should be (`UnsettledEntry`) before turning fonts, and the next lock holder
  finishes what is left. At launch the app waits for the lock as long as it's held
  (`LaunchWait`, an alert naming the holder after 1 s, with Quit).
- **CiceroTool**: Swift Argument Parser commands that call those functions and print the value, as JSON with `--json`,
  else as text (`Text`). Built as `cicero-tool`; `build-app.sh` puts it in `Contents/Helpers/cicero` and signs it.
  `cicero mcp` goes on as `Contents/Helpers/cicero-mcp`, the same process, so Activity Monitor shows it by that name.
  Each command that answers is `Answering` (`result()` gives the JSON without printing; changes are `Changing`, a
  `WriteCommand` for `WriteDispatcher`). `cicero mcp` (`MCP.swift`, the Swift MCP SDK) makes a tool of each from its
  ArgumentParser definition, turns a call back into the command line it stands for, and answers with `result()`.
- The app's `CommandLineTool` links it into /usr/local/bin (Preferences → CLI & MCP), and `AgentSetup` writes the setup to copy for each agent app. The app depends on
  CiceroCommands for the changes it makes for the command.

## The app

- `AppModel` (`Model/`) holds the current `Library`, the `UserData` and what the windows show. It
  starts scans, applies results, and runs activation-type operations one at a time so their record
  changes never overwrite each other. Switches move when clicked (`expect`) and the scan an operation
  starts when it finishes confirms them; font-change notifications during an operation are left to
  that scan (or one right after the operation, when it starts none). It's made before the window, and restores
  the library the last scan saved and starts the first scan then, so the window opens with the fonts in it; `apply`
  always takes that first scan's library, whatever its fingerprint. While a scan reads new files, `shownLibrary`
  is what the windows list: the families of `library`, unchanged, and the new ones read so far (`Library.showing(newIn:)`).
  `library` stays the last complete one, and everything that isn't a list of fonts uses it. A new family can't be opened, turned on or
  removed until the scan ends (`refusesWhileReading`). Lists it hands to views (`visibleFamilies`, sidebar rows,
  character set lookups, custom character sets) are cached and keyed on the inputs they depend on. The
  sidebar's choices (open sections, order, hidden items) are user data that no list depends on, so changing
  them leaves `dataRevision`, and the browser's list, as they are.
- `ClassificationGuesser` (`Model/`) asks Apple Intelligence's on-device model (macOS 26; its `availability` is
  `.unavailable` on macOS 15) to guess, from their names,
  the classification of families nothing in their files classifies, one at a time after scans, and keeps the
  answers in the caches. `letterGuesses` holds what `LetterEmbedding`'s model sees in their letters, as
  `MeasurementIndex` caches it. `classificationGuess` applies the letters' guess, else the name's (except when the name
  says monospaced or symbol), below the user's choices and only while guessing is on; `guessRevision`, in `VisibleKey`,
  refills lists as they come.
- `PreviewSettings` holds sample text, size, weight, letter and line spacing and alignment; `Appearance` the
  light/dark choice. Line spacing is an exact line height (`.lineHeight(.exact(points:))` on macOS 26, extra
  `lineSpacing` on macOS 15: `lineHeight(_:natural:)`), which
  the font page's editor (`SampleEditor`, an NSTextView with the same line height) follows too, so its text
  and the hidden copy that sizes it agree. Not SwiftUI's `TextEditor`, which, like `Text`, cuts glyphs off at
  the font's ascent and descent: `SampleEditor`'s layout fragments (`UnclippedFragment`) widen their rendering
  surface to the glyphs' ink, and `FontText` draws through `UnclippedText`, a text renderer whose display
  padding gives room above and below. About one font in ten draws past its own descent. The font list's previews
  are `FontLine`s instead: one CoreText line in a `Canvas`, cut with a "…" as `Text` cuts a line, without TextKit's
  layout for each row, its baseline where `Text`'s is (a rule measured from SwiftUI for all 703 font families of a
  Mac) and the canvas wider and taller than the cell by as far as the font's glyphs reach, so nothing is cut off.
- Files come in through `AppModel.open` (`Model/AppModel+Files.swift`): from the Finder (Info.plist declares the
  font types; the main window's scene handles external events, and SwiftUI gives its `onOpenURL` only the first of
  several files, `AppDelegate.application(_:open:)` the rest), from a drop on the browser or a font page, and from
  Add Fonts. It gathers URLs for a moment, adds folders and unlisted files to the user data, and shows
  their families once the scan it starts is done (`showOpenedFiles`, called as each scan ends). Unlisted files
  first go through `addCheckingDuplicates`, which reads their faces off the main thread and asks
  `AddedDuplicates` (CiceroCore) which families the library has from other files; the setting, or the
  `DuplicatesSheet`, says per family whether to skip, add or take over, and taking over is a `switchCopies`
  operation with the added faces as the new copies (`AddedDuplicates.replacement`).
- `TextEditingKeys` (`App/`) is a local key-down monitor: while an editable text view or field editor has the
  focus, it hands ⌫, ⌘⌫ and ⌘-arrows to it before the menus' shortcuts (Deactivate, Move to Trash, Open) can
  take them. In any window but the main one (its `mainWindow`, set by a `WindowReader` in `MainWindow`), it
  hands ⌫ and ⌘⌫ to that window, since the menus would act on the main window's selection.
- `QuickLook` (`Windows/QuickLook.swift`, owned by `AppModel` like `AppSetWatcher`) runs the Quick Look
  panel: a `QuickLookPanel`, an NSPanel that can't become key, hosting SwiftUI in an NSHostingView with the
  model and preview settings in its environment. The main window keeps the keyboard, so the browser's keys
  (`FamilyKeys` in `Browser/Selection.swift`: Space, Esc, ↩ and the arrows; the list keeps its own ↑/↓) go on
  moving the selection the panel shows. `QuickLookHost`, in the main window, hands it the window (centred over, closed
  with, out of the way of its sheets) and the selection's changes. The panel is made once, ordered out when
  closed, and draws nothing then; a font file nothing has read yet is read off the main thread first.
- `MeasureRun` (`App/`, only with `-D CICERO_MEASURE`) is the app performance runs' scenario: with `CICERO_MEASURE_RUN=1` too, it times the launch,
  then picks sidebar items, searches, opens font pages, rates, switches views, types and scrolls by itself, each step
  until the main thread has been quiet for 100 ms (`MainSettle`, run-loop observers after Core Animation's commit),
  and quits. It drives the model as the views' bindings do and never turns a font on or off.
- `Updates` (`App/`) owns Sparkle's `SPUStandardUpdaterController` for Check for Updates and the
  automatic-check switch. It starts the updater only when Cicero runs from an .app bundle: a `swift run`
  binary has no Info.plist with the feed. With the switch on, it checks right after starting the updater,
  before Sparkle’s first scheduling pass, so Sparkle counts its 4-hour check interval (`SUScheduledCheckInterval`, 14,400 s) from that check.
- `ApplicationsFolder` (`App/`) asks at launch to move Cicero into the Applications folder, and again
  instead of registering a login item from elsewhere (`LoginItem.set`). It finds disk images with
  DiskArbitration, moves through `AppLocation`, and relaunches the copy from a shell script that waits
  for Cicero to quit and detaches the image.
- The main window's detail column is a NavigationStack, and a stack in a split view's detail column swaps the
  whole column for a page pushed onto it, dropping whatever is wrapped around the stack. So the Info panel is an
  overlay on the split view (`InfoPanelOverlay`), and each page (the browser, a font page) makes room for it and
  takes dropped files itself (`DetailPage`).
- Views are grouped by window: `Sidebar/`, `Browser/` (list, grid), `FontPage/`, `Info/`,
  `Windows/` (Character Toolbox, Compare, Problems, Quick Look, sheets), `Settings/`. Shared pieces
  are in `Components/`.
- The sidebar is a SwiftUI `List`, so every row it shows is a hosting view of its own, about a millisecond
  each to make: `SidebarView` keeps its sections in a view apart from the list, so a change of selection
  doesn't remake them, only sets (the Folders section) and foundries are drop targets (that alone makes a row a third slower to
  appear), and while the selection changes quickly the browser takes it only once it rests. SwiftUI's List
  is an NSOutlineView; a marker view behind the "Fonts" header finds it and sets its drop feedback to
  `.gap`, the one AppKit setting the sidebar changes. The gap comes with one question SwiftUI can't answer:
  as a drag leaves the list, AppKit asks its data source about a drop at child index -2, and SwiftUI looks up
  row -2 and crashes, so `SidebarDataSource` replaces that method in the data source's class and answers it
  with no drop, handing every other question on; without the method to replace, no gap. It also hands on
  the starts and ends of drags to `SidebarDrag`, which learns a drag's rows from each row's `itemProvider`
  (asked for as the drag starts, an empty item) and hides them when they're let go of outside the list, and
  puts `draggedImage:movedTo:` into the outline view's class, so each move sets Finder's × outside the list
  (a timer doesn't run during a drag on macOS 26), and `draggingSession:endedAtPoint:operation:`, which closes
  the gap without animating after a drop in the list. Dragged rows get pictures drawn by `SidebarDrag`.
  Everything else (selection, moves, menus, headers) stays SwiftUI's.
- The deployment target is macOS 15. What Cicero uses of macOS 26 (glass, bars over scroll views, exact line
  heights, drop sessions and configurations, the on-device language model) is behind `#available(macOS 26, *)`,
  mostly in small modifiers in `Components/Compatibility.swift` (`glass(in:)`, `topBar`, `outsideFileDrops(isOver:perform:)`, …) that
  give macOS 15 what it has instead, so call sites read the same for both. The SPEC's "macOS 15" lists them.
- A soft top scroll edge on macOS 26 (AppKit's private `NSScrollPocket`, which samples the brightness under it)
  makes the toolbar's glass over it light or dark from what it sees. After a switch to Dark, AppKit set the
  toolbar view's appearance to VibrantDark and, half a second later, back to VibrantLight, and kept it until
  something scrolled; under a hard edge it never did. `toolbarGlassFollowsAppearance()` on the main
  window's split view turns the top edges hard for a tenth of a second as the colour scheme changes, which has
  AppKit make them afresh in the new appearance.

## Rules of thumb

- Views read precomputed values; anything that walks the whole library or reads files happens in
  CiceroCore, off the main thread, and only when its inputs change.
- Long lists of families are lazy stacks (`FontList`, `FamilyRowList`), never `Table` or `List`: AppKit's
  tables make every row whenever an accessibility client walks the window, which with a thousand
  families blocks the main thread for minutes. A lazy stack exposes only the rows on screen.
- A row of the font list is one `Canvas` (`RowCanvas`): a view for each cell made fast scrolling drop to 30 frames a second, and
  one drawing keeps 120. The switch and the arrow are drawn too, and the row's one tap finds them by place (`RowPart`). Only the row
  under a pointer at rest (`RestingPointer`) has its real cells, for their tooltips. A live control on each row, or `onHover` for
  each, halves the speed again.
- No lazy stack or grid inside another one. The outer one guesses the height of what it hasn't placed
  from what it has; when that swings (a lazy grid of one row next to one of hundreds), every correction
  moves the content and changes what's placed, and the page can lay itself out again and again at full
  CPU. The font page's glyph blocks did that as `LazyVGrid`s in the page's `LazyVStack`; they're now rows
  of fixed-size cells in the page’s own stack, so every row is one height, sharing one AppKit popover (`CellPopover`).
  Only rows of about one height go in a lazy stack: the page's header, type tester and styles sit in a
  plain stack above the lazy one, since a family's fifty styles, one 2,000 pt row of it, made the guesses
  swing the same way whenever the page was scrolled to its end.
- A row of many cells in a lazy stack is one view, not a view per cell. The font page's glyphs were a view
  per cell, each with its background, dot, menu, drag and click; the stack built some twenty of them for
  every row coming into view, about 12 ms per 40 pt scrolled, so a font with thousands of glyphs
  stuttered. `GlyphGridRow` draws a row's cells in one `Canvas`, about 2 ms, characters on the pixels
  `Text` put them on (ascent and descent to the nearest point, no leading, the advance to the pixel above,
  cells shared out as a stack does); an AppKit view over the row tells clicks, drags, right-clicks and
  tooltips apart by where they are.
- No SwiftUI accessibility elements per cell in a lazy stack's rows. The glyph rows' cells were a SwiftUI
  `Button` each in the row's `accessibilityRepresentation`; SwiftUI built them, some 600 elements a row,
  whenever an accessibility client (VoiceOver, a window manager, an automation tool) read the page, and
  kept them for every row the stack had made: Arial Unicode MS's page went from 245 MB to 1.4 GB, each
  jump down it 1.3 s. Per-cell accessibility elements were later removed from `GridRowEventView`.
- No GeometryReader over the rows of a lazy stack. One over each glyph row, measuring it for the popover's
  anchor, left rows in the middle of the font page undrawn on macOS 15 (on screen, with nothing in them);
  the click gives the clicked cell’s frame instead, from the row’s AppKit view (`CellPopover`).
- A row of a lazy stack doesn't hold the whole list it's in. SwiftUI compares every row's inputs whenever
  it updates, and arrays of families compare every family in them unless they're the same array: the
  browser's tiles and rows hold a `FamilyOrder`, equal only to itself, for selecting ranges.
- Sizes worked out from geometry (the font page's glyph columns, the list's column widths) come from a
  width that doesn't depend on them, so a layout settles in one pass.
- No `ViewThatFits` around controls. It builds each of its choices again, AppKit views and menus included,
  whenever it weighs them, which is whenever anything in them changes: the font page's Style menu, sliders
  and alignment buttons in one made each letter typed and each step of a slider take a third of a second.
  They're a `Layout` of their own (`TesterControls`), which keeps both of a slider's labels, the word and the
  symbol, and shows the other one at no width.
- What changes with each keystroke isn't saved to `UserDefaults` as it's typed. SwiftUI draws every view
  with an `@AppStorage` again whenever anything is saved there, whatever the key: the browser behind a
  font page, Settings and the Compare window. The type tester's text is kept in memory and saved a second
  after typing stops, and at quit (`TesterTextStore`), with the glyphs pasted into it (`SampleGlyph`).
- Sparkle checks for updates and downloads them. Usage statistics (`UsageStatistics`) send a launch signal and, from `ProblemReports`,
  a signal for each crash and freeze (see help/privacy.md). `SampleTexts` asks Wikipedia when the user picks a random article.
  For sync, Cicero writes font files and per-Mac records into the chosen Library. Its folder provider
  transfers them between Macs. Cicero has no sync server. Files Cicero removes go to the Trash; it never deletes a user's only copy of a font. Everything that trashes takes the trash as a parameter (`trash` on the
  engine, exporter and backup, `using:` for app caches), so tests remove temporary files instead and
  never touch the user's Trash.

## Building and releasing

- `scripts/build-app.sh` builds `build/Cicero.app` from the release binary: Info.plist, resources, the
  compiled icon, the commands `cicero` and `cicero-mcp` in Contents/Helpers, and `libCiceroShared.dylib` and Sparkle.framework
  (only its Apple silicon half) in Contents/Frameworks (the programs' rpath `@executable_path/../Frameworks` comes from Package.swift).
  A release build is compiled for size (`-Osize`), and the debug symbols of the three programs and the library go to build/dSYMs. Sparkle's XPC services are removed: they're
  for sandboxed apps, and Cicero isn't. Code is signed inside out, never with `--deep`: Sparkle's
  Autoupdate and Updater.app, the framework, the shared library, both commands, then the app. Dev builds are signed with an Apple Development certificate when one can sign without a prompt, else ad hoc; with
  `SIGN_IDENTITY` (a Developer ID) every piece gets the hardened runtime and a secure timestamp.
  It hands the SDK to the link step as well (`-Xclang-linker -isysroot`): SwiftPM's build system leaves it
  out, so the binary would record the deployment target's SDK (15) and a newer macOS would treat Cicero as
  built for 15, with that release's behaviour. The script stops if the recorded SDK isn't the one it built with.
  `--debug` makes the app from a debug build instead, for a quick look at a change: less to compile, a slower app.
- `scripts/release.sh` signs with the Developer ID, notarizes and staples the app (nested Sparkle code
  included) and then the DMG made by `make-dmg.sh`.
- `scripts/publish.sh` runs `make-appcast.sh`, which signs the final DMG with the Sparkle EdDSA key (keychain
  account "cicero"; `SUPublicEDKey` is its public half) and writes `build/appcast.xml`, then uploads the DMG
  and the appcast to a new GitHub release. `SUFeedURL` points at the latest release's appcast. If the
  version's release exists, it replaces its files in place, after it adds their download counts to
  `docs/downloads.tsv`, a local file git ignores: GitHub starts a replaced file's count again at 0.
- `scripts/nightly.sh` (the Nightly workflow) publishes main as `<next version>-nightly.<UTC date>.<UTC time>`, whose build
  is that date and time. `scripts/stable.sh` (the Stable workflow, started by hand) publishes the latest nightly's commit as
  the version it previewed, then commits that version, its build and its notes to main.
