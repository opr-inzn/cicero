import AppKit
import CoreText
import Observation
import Network
import os
import CiceroCore

struct SelectedStyle: Hashable {
    let familyID: String
    let faceID: FaceID
}

@Observable
final class AppModel {
    // MARK: Services

    @ObservationIgnored let locations = Locations.standard
    @ObservationIgnored let scanner: LibraryScanner
    @ObservationIgnored let store: UserDataStore
    @ObservationIgnored private let appLock: AppLock?
    @ObservationIgnored private var commandRequests: CommandRequests?
    @ObservationIgnored var showLibraryWindow: () -> Void = {}
    @ObservationIgnored var isStartingImport = false
    @ObservationIgnored var isStartingRestore = false
    private(set) var lastEndedScan = 0
    @ObservationIgnored private var lastAppliedScan = 0
    @ObservationIgnored var importWatchTask: Task<Void, Never>?
    @ObservationIgnored private var launchEngine: ActivationEngine
    @ObservationIgnored let languages: LanguageCatalog
    @ObservationIgnored let scriptSamples: ScriptSamples
    @ObservationIgnored let characterSetCatalog: CharacterSetCatalog
    @ObservationIgnored let coverage: CoverageIndex
    @ObservationIgnored let measurements: MeasurementIndex
    @ObservationIgnored let pageContents: PageContents
    @ObservationIgnored let pageFeatures = PageFeatures()
    @ObservationIgnored let appSets = AppSetWatcher()
    @ObservationIgnored let openDocumentFonts = DocumentFontWatcher()
    @ObservationIgnored let quickLook = QuickLook()
    @ObservationIgnored let guesser: ClassificationGuesser

    var engine: ActivationEngine {
        var engine = launchEngine
        engine.configureLibrary(data)
        if awaitingPrivateLibrary {
            engine.fontLibrary = nil
            engine.installsIntoFontLibrary = false
        }
        engine.importsIntoLibrary = importsIntoLibrary
        if syncOn { engine.versionChoices = decisions.choices }
        engine.configureVersions(storedLibrary)
        engine.syncing = libraryShared
        engine.ownSyncFile = ownSyncFile
        return engine
    }

    var importsIntoLibrary: Bool { syncOn || data.importsIntoLibrary }

    var incomingEngine: ActivationEngine { incomingEngine(intoLibrary: importsIntoLibrary) }

    func incomingEngine(intoLibrary: Bool) -> ActivationEngine {
        var engine = engine
        engine.importsIntoLibrary = intoLibrary
        if intoLibrary, engine.fontLibrary == nil, !awaitingPrivateLibrary {
            engine.fontLibrary = URL(fileURLWithPath: data.fontLibraryPath, isDirectory: true)
            engine.installsIntoFontLibrary = true
        }
        return engine
    }

    // MARK: Library

    private(set) var library: Library {
        get {
            access(keyPath: \.library)
            if restoring != nil { finishRestoring() }
            return storedLibrary
        }
        set {
            restoring = nil
            withMutation(keyPath: \.library) { storedLibrary = newValue }
        }
    }
    @ObservationIgnored private var storedLibrary = Library.empty {
        didSet {
            if storedLibrary.onlineOnlyFiles != oldValue.onlineOnlyFiles || storedLibrary.onlineOnlyFamilies != oldValue.onlineOnlyFamilies { onlineOnlyNotes = nil }
        }
    }
    private var libraryWhileReading: Library?
    var shownLibrary: Library { libraryWhileReading ?? library }
    var isShowingPart: Bool { libraryWhileReading != nil }
    @ObservationIgnored var onlineOnlyNotes: OnlineOnlyNotes?
    @ObservationIgnored private var restoring: SavedLibraryRead?
    @ObservationIgnored private var rebuildScanID: Int?
    @ObservationIgnored private(set) var quietLocations: [UUID: Int] = [:]
    @ObservationIgnored private var quietEverywhere: Int?
    @ObservationIgnored var downloadedToTurnOn = Set<String>()
    private(set) var hasScanned = false
    private(set) var scanProgress: ScanProgress?
    var activeSync = true
    var activePrompt = [ActiveFont]()
    @ObservationIgnored var heldActive = Set<ActiveFont>()
    @ObservationIgnored var activeChecks = 0 { didSet { updateWorking() } }
    @ObservationIgnored var activeCheckAgain = false
    @ObservationIgnored var activeRetryOff = false
    @ObservationIgnored var pendingActiveEdits = Set<ActiveFont>()
    var hasActiveChanges: Bool { !pendingActiveEdits.isEmpty }
    @ObservationIgnored var blockedActiveOff = false
    @ObservationIgnored var pendingOffStyles = Set<String>()
    @ObservationIgnored var activeScan = -1
    @ObservationIgnored var checkedActive = Set<ActiveFont>()
    var versions = SharedVersions()
    var versionDevice: String?
    var decisions = FontDecisions()
    var versionUpload: UUID?
    var versionsExchanged = false
    var canTrashVersions: Bool { syncOn && versionsExchanged && (versionUpload == nil || sync.acceptedUpload == versionUpload) }
    var versionBlocks = [String: WaitingVersion]()
    var versionOverrides = [String: String]()
    var versionRetries = [String: String]()
    private(set) var problems: [Problem] = []
    private(set) var coverageRevision = 0
    private(set) var coverageClears = 0
    private(set) var classificationGuesses: [String: Classification] = [:]
    private(set) var letterGuesses: [String: Classification] = [:]
    private(set) var guessRevision = 0
    private(set) var coverageProgress: WorkProgress?
    private(set) var measurementRevision = 0
    private(set) var measurementProgress: WorkProgress?
    private(set) var foundryNames: [String] = []
    private(set) var presentClassifications: [String] = []
    private(set) var ownFoldersWithFonts: Set<UUID> = []
    var sharedDownloads = SharedDownloads()
    var unreadFonts = Set<String>()
    var sharedFailure: String?
    var normalNetwork = false
    var scannedShared = false
    @ObservationIgnored var sharedBatch: SharedDownload?
    @ObservationIgnored var pendingDownload: [String]?
    @ObservationIgnored var spaceApproved = false
    @ObservationIgnored var sharedPaused = false
    @ObservationIgnored var spaceSheet: NSWindow?
    @ObservationIgnored var waitingForWindow = false
    var quietDownload: UUID?
    var sharedTask: Task<Void, Never>?
    @ObservationIgnored var heldFonts = Set<String>()
    @ObservationIgnored var sharedManual = false
    @ObservationIgnored var sharingDownload = false
    var downloads: [DownloadScope: WorkProgress] = [:]
    var isAskingToDownload = false
    @ObservationIgnored var turningOnFolders: Set<UUID> = []
    @ObservationIgnored var isDownloadingMembers = false
    @ObservationIgnored var fetchingStyles: Set<String> = []
    @ObservationIgnored var filesGoingOff: [Int: Set<String>] = [:]
    @ObservationIgnored var facesLeaving: [Int: [LibraryFace]] = [:]
    @ObservationIgnored var foldersLeaving = Set<UUID>()
    @ObservationIgnored var facesReturning: [UUID: [LibraryFace]] = [:]
    @ObservationIgnored var readingKnown: Set<String> = []
    @ObservationIgnored var afterManyConfirmed: [UUID: () -> Void] = [:]
    var downloadingPaths: [UUID: Set<String>] = [:]
    @ObservationIgnored private var downloadedBefore: [String: Int] = [:]
    @ObservationIgnored private var scanScopes: [Int: ScanScope] = [:]
    @ObservationIgnored private var applyingScan: Int?
    var fileDownloads: [UUID: DownloadProgress] = [:]
    @ObservationIgnored var fileDownloadTasks: [UUID: Task<[String], Never>] = [:]
    private(set) var expectedFamilyIDs: Set<String> = []
    private(set) var expectedFacePositions: [FaceID: SwitchPosition] = [:]

    var waitingForLibrary: String?
    @ObservationIgnored var libraryWait: Task<Void, Never>?
    let sync = SyncFlow(appPath: AppModel.localApp)
    let syncOptions = SyncOptions()
    var showsSyncSettings = false
    var syncEditors = Set<UUID>() { didSet { resumeSync() } }
    private var unavailableOfficeSources = Set<String>()
    var officeWork: OfficeWork?
    var silentLocations: [UUID: String] = [:]
    @ObservationIgnored var silentDrives: Set<String> = []
    @ObservationIgnored var locationDrives: [UUID: String] = [:]
    @ObservationIgnored var drivesToAsk: Set<UUID> = []
    @ObservationIgnored var driveLookup: Task<Void, Never>?
    var officeFolders = Set<UUID>()
    @ObservationIgnored var checkedOfficeFolders: [String]?
    @ObservationIgnored var officeFolderCheck: Task<Void, Never>?
    @ObservationIgnored var officeFailed = Set<String>()
    @ObservationIgnored var renames: [String: (path: String, since: SuspendingClock.Instant?)] = [:]
    @ObservationIgnored var unfinishedRenames = Set<String>()
    @ObservationIgnored var officeWait = SharedFileWait()
    @ObservationIgnored var officeRecheck: Task<Void, Never>?
    enum FileStage {
        case preparing, copying(Int, Int), removing(Int, Int), activating, replacing, finishing, trashing, puttingBack
    }

    var checkingAdditions = 0
    var fileStage: FileStage?
    var locationCopy: Task<Void, Never>?
    @ObservationIgnored var copiedLocation: WatchedFolder?
    var switchingCopies: Set<String> = []
    var followedLocations: [UUID: FollowedLocation] = [:]
    @ObservationIgnored var settledLocations: [UUID: (files: [String: [Int64]], library: Int, followed: FollowedLocation)] = [:]
    @ObservationIgnored let followedLocationsFile: FollowedLocationsFile
    @ObservationIgnored var followCheck: Task<Void, Never>?
    @ObservationIgnored var isFollowing = false
    @ObservationIgnored var followsAgain = false
    @ObservationIgnored var updatedFromLocation = 0
    @ObservationIgnored var failedFromLocation = 0
    @ObservationIgnored var updateIsStale = false
    @ObservationIgnored var failedDeletions = Set<String>()
    @ObservationIgnored var updateNotes: [String] = []
    var currentFileStage: FileStage? {
        if let fileStage { return fileStage }
        if checkingAdditions > 0 { return .preparing }
        return awaitingScan.contains { $0.scan > lastEndedScan } ? .finishing : nil
    }

    var copyProgress: WorkProgress?
    var copyingFonts = false
    var libraryCopy: Progress?
    @ObservationIgnored var copyTask: Task<Void, Never>?
    var transferProgress: WorkProgress?
    var transferCancelled = false
    var transferFinishing = false
    var puttingFontsBack: Bool { transferProgress?.total == 0 }
    @ObservationIgnored var transferTask: Task<ActivationResult, Error>?
    var officeCancelled = false
    var officeAvailable: Bool { appLock != nil && !store.isReadOnly }
    var installationBusy: Bool {
        job != nil || currentFileStage != nil || installPrompt != nil || importing != nil ||
            duplicatePrompt != nil || replacePrompt != nil || openAppsReplacePrompt != nil
    }
    var librarySettingsAvailable: Bool { !store.isReadOnly && (appLock == nil || syncReady) }
    var awaitingPrivateLibrary: Bool { sync.removing && data.departure == nil }
    var syncReady: Bool { appLock != nil && !store.isReadOnly && !sync.removing && (sync.ready || syncOpening == nil) }
    var syncOn: Bool { sync.on }
    var libraryShared: Bool { !sync.removing && data.fontLibrary != nil && sync.libraryShared }
    var sharedRoot: String? { libraryShared ? data.fontLibrary?.path : nil }
    @ObservationIgnored var sharingPath: String?
    @ObservationIgnored var resolvedLibrary: String?
    @ObservationIgnored private var mountTasks: [String: Task<Void, Never>] = [:]
    var ownSyncFile: String? { sync.ownSyncFile }
    @ObservationIgnored var sharingCheck: Task<Void, Never>?
    var syncBusy: Bool { sync.busy }
    var syncStatus: LibrarySync.Status { sync.status }
    var syncOpening: Task<Void, Never>?
    var failedRegistrations = Set<String>()
    @ObservationIgnored var recheckRoot: String?
    var deferredReplacements = Set<String>()
    @ObservationIgnored var sharedSession = Set<String>()
    @ObservationIgnored var sharedWait = SharedFileWait()
    @ObservationIgnored var sharedScan = 0
    @ObservationIgnored var sharedRecheck: Task<Void, Never>?
    @ObservationIgnored var syncDelay: Task<Void, Never>?
    @ObservationIgnored var syncCheck: Task<Void, Never>?
    @ObservationIgnored private var checkingPreviews = false
    @ObservationIgnored var syncPoll: Task<Void, Never>?
    @ObservationIgnored var lastSyncCheck: ContinuousClock.Instant?
    @ObservationIgnored var uploadChecks: FontUploads?
    @ObservationIgnored var uploadTask: Task<Void, Never>?
    @ObservationIgnored var uploadRetry: Task<Void, Never>?
    var uploadWarning: String?
    @ObservationIgnored var syncTimer: Task<Void, Never>?
    @ObservationIgnored var syncWatcher: FolderWatcher?
    @ObservationIgnored var network: NWPathMonitor?

    // MARK: User data

    var data: UserData {
        didSet {
            if data.folders != oldValue.folders {
                let paths = Set(data.folders.map(\.path))
                goneFolders.formUnion(oldValue.folders.filter { !paths.contains($0.path) }.flatMap { FolderPath.prefixes(of: $0) })
                if !goneFolders.isEmpty {
                    let read = data.folders.flatMap { FolderPath.prefixes(of: $0) }
                    goneFolders = goneFolders.filter { gone in !read.contains(where: gone.hasPrefix) }
                }
            }
            if applyingImportData { return }
            guard data != oldValue else { return }
            // Kept as it was saved: a newer Cicero's data, written by this one, would lose what only the newer one knows.
            if store.isReadOnly {
                // Setting it here runs this observer again: an @Observable property's didSet isn't skipped for a set from inside it.
                guard !revertingData else { return }
                revertingData = true
                data = oldValue
                revertingData = false
                return showToast(store.readOnlyMessage)
            }
            if !publishingActivation { store.save(data) }
            noteTemporary(since: oldValue.records)
            if data.fontLibrary?.path != oldValue.fontLibrary?.path { watchSync() }
            if syncOn, data.fontLibrary?.path != oldValue.fontLibrary?.path {
                sync.resetDetails()
                UserDefaults.standard.removeObject(forKey: "sync.lastExchange")
            }
            if syncOpening != nil, sync.changed(from: oldValue, to: data) { scheduleSync() }
            keepListSettings()
            if !publishingActivation && data.records != oldValue.records { store.flushAsync() }
            if data.records.office != oldValue.records.office { checkRenewedCopies(since: oldValue.records) }
            if data.sidebar.order[SidebarSection.folders.rawValue] != oldValue.sidebar.order[SidebarSection.folders.rawValue] { fontRowsRevision &+= 1 }
            if data.sidebar == oldValue.sidebar || data.differs(besidesSidebar: oldValue) { dataRevision &+= 1 }
            if data.records != oldValue.records || data.folders != oldValue.folders || data.fontFiles != oldValue.fontFiles
                || data.fontLibrary != oldValue.fontLibrary { locationRevision &+= 1 }
            if data.foundryOverrides != oldValue.foundryOverrides || data.foundryRenames != oldValue.foundryRenames
                || data.classifications != oldValue.classifications || data.classificationOverrides != oldValue.classificationOverrides
                || data.classificationRenames != oldValue.classificationRenames || data.showSystemFonts != oldValue.showSystemFonts
                || data.showCreativeCloudFonts != oldValue.showCreativeCloudFonts {
                groupRevision &+= 1
                refreshGroups()
            }
            if !data.showSystemFonts, oldValue.showSystemFonts { deselect { $0 == .system } }
            if data.customCharacterSets != oldValue.customCharacterSets {
                characterSetLookup.reset()
                stopSortingByGoneSet()
            }
            if data.tags != oldValue.tags || data.familyTags != oldValue.familyTags || data.tagColors != oldValue.tagColors
                || data.sidebar.order["tags"] != oldValue.sidebar.order["tags"] {
                refreshTagDots()
            }
            if data.showAdobeAppFolders != oldValue.showAdobeAppFolders { rescan() }
            if data.activatesDocumentFonts != oldValue.activatesDocumentFonts { openDocumentFonts.settingChanged() }
        }
    }
    private(set) var dataRevision = 0
    private(set) var fontRowsRevision = 0
    private(set) var today = Calendar.current.startOfDay(for: .now)
    private(set) var listsSystemFonts = true
    private(set) var listsCreativeCloudFonts = true
    private(set) var groupRevision = 0
    private(set) var locationRevision = 0
    @ObservationIgnored private(set) var goneFolders = Set<String>()
    @ObservationIgnored private var revertingData = false
    @ObservationIgnored private var applyingImportData = false
    @ObservationIgnored private var publishingActivation = false
    @ObservationIgnored let temporaryHistoryFile: TemporaryHistoryFile
    var temporaryHistory: TemporaryHistory {
        didSet { if temporaryHistory != oldValue { temporaryHistoryRevision &+= 1 } }
    }
    private(set) var temporaryHistoryRevision = 0
    @ObservationIgnored var temporaryListsCache: TemporaryLists?
    @ObservationIgnored var isRestoringTemporary = false
    @ObservationIgnored private(set) var isQuitting = false

    func publishActivation(_ updated: UserData) {
        publishingActivation = true
        data = updated
        publishingActivation = false
    }
    var guessesClassifications: Bool {
        didSet {
            guard guessesClassifications != oldValue else { return }
            UserDefaults.standard.set(guessesClassifications, forKey: Self.guessesClassificationsKey)
            if asksAboutGuessing {
                UserDefaults.standard.removeObject(forKey: Self.asksAboutGuessingKey)
                asksAboutGuessing = false
                showsGuessingQuestion = false
            }
            if guessesClassifications {
                guessClassifications()
                refreshLetterGuesses()
            } else {
                guesser.forget()
            }
            guessesChanged()
        }
    }
    static let guessesClassificationsKey = ClassificationGuesses.guessingKey
    private(set) var asksAboutGuessing = false
    var showsGuessingQuestion = false
    static let asksAboutGuessingKey = ClassificationGuesses.askingKey
    private(set) var tagDots: [String: [TagDot]] = [:]

    // MARK: Navigation

    @ObservationIgnored var releaseFocus: ((_ onlyText: Bool) -> Void)?
    var selection: SidebarItem? = .all {
        willSet {
            if newValue != selection { releaseFocus?(newValue != nil && (newValue == .problems) == (selection == .problems)) }
        }
        didSet {
            if selection != nil, similarFamilyID != nil { similarFamilyID = nil }
            if selection != nil, documentList != nil { documentList = nil }
            if selection != nil, externalSimilar != nil { externalSimilar = nil }
            let items: Set<SidebarItem> = selection.map { [$0] } ?? []
            if selectedItems != items { selectedItems = items }
            guard oldValue != selection else { return }
            selectedIDs = []
            openFamilyID = nil
            if let id = selection?.location?.id { askDrives(of: [id]) }
        }
    }
    var selectedItems: Set<SidebarItem> = [.all] {
        didSet {
            if selectedItems != oldValue {
                keepsOwnOrder = true
                if !selectedStyles.isEmpty { selectedStyles = [] }
                if selectedItems == [.temporary] { temporaryHistory.prune() }
            }
        }
    }
    var selectedIDs: Set<String> = [] {
        didSet {
            if !selectedIDs.isEmpty, !selectedStyles.isEmpty { selectedStyles = [] }
            selectedBySearch = nil
        }
    }
    @ObservationIgnored var selectedBySearch: String?
    var selectedStyles: [SelectedStyle] = [] {
        didSet { if !selectedStyles.isEmpty, !selectedIDs.isEmpty { selectedIDs = [] } }
    }
    var selectedStyle: SelectedStyle? {
        get { selectedStyles.last }
        set { selectedStyles = newValue.map { [$0] } ?? [] }
    }
    var selectedStyleTarget: (family: Family, face: LibraryFace)? {
        guard openFamilyID == nil else { return nil }
        return selectedStyle.flatMap(styleTarget)
    }
    var selectedStyleTargets: [(family: Family, face: LibraryFace)] {
        guard openFamilyID == nil else { return [] }
        return selectedStyles.compactMap(styleTarget)
    }

    private func styleTarget(_ selected: SelectedStyle) -> (family: Family, face: LibraryFace)? {
        guard let family = family(selected.familyID),
              let face = family.faces.first(where: { $0.id == selected.faceID }) else { return nil }
        return (family, face)
    }
    var openFamilyID: String? {
        willSet { if newValue != openFamilyID { releaseFocus?(true) } }
        didSet {
            // The page cleans up the saved texts of styles its family doesn't have: opened half read, it would delete those of the styles still to come.
            if let id = openFamilyID, isStillReading(id) {
                openFamilyID = oldValue
                _ = refusesWhileReading()
                return
            }
            if openFamilyID != oldValue, pageStyleID != nil { pageStyleID = nil }
        }
    }
    var pageStyleID: FaceID?
    var similarFamilyID: String? {
        didSet {
            if similarFamilyID != oldValue {
                similarStyleID = nil
                keepsOwnOrder = true
            }
        }
    }
    var similarStyleID: FaceID? {
        didSet { if similarStyleID != oldValue { keepsOwnOrder = true } }
    }
    var sortColumn = UserDefaults.standard.string(forKey: AppModel.sortColumnKey).flatMap(FontListColumn.init(id:)).flatMap { $0.comparator == nil ? nil : $0 } ?? .name {
        didSet { UserDefaults.standard.set(sortColumn.id, forKey: Self.sortColumnKey) }
    }
    var sortsAscending = UserDefaults.standard.object(forKey: AppModel.sortsAscendingKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(sortsAscending, forKey: Self.sortsAscendingKey) }
    }
    var keepsOwnOrder = true
    static let sortColumnKey = "fontList.sortColumn"
    static let sortsAscendingKey = "fontList.sortAscending"
    var documentList: DocumentList?
    var externalSimilar: DocumentList? {
        didSet { if externalSimilar != oldValue { keepsOwnOrder = true } }
    }
    var jumpTargets: Set<String>?
    var scrollsToTop = 0
    var searchText = "" {
        didSet {
            scheduleSearch()
            if !searchText.isEmpty { lastTyped = searchText }
        }
    }
    private(set) var appliedQuery = SearchQuery("")
    var appliedSearch: String { appliedQuery.input }
    var searchRules: [SmartRule] = [] {
        didSet { if searchRules.count < 2, !searchMatchAll { searchMatchAll = true } }
    }
    var searchMatchAll = true
    var isRulesPanelShown = false
    @ObservationIgnored var lastTyped = ""
    @ObservationIgnored var smartSetFromSearch: UUID?
    @ObservationIgnored private(set) var isOpeningSuggestion = false
    @ObservationIgnored private(set) var isAddingSearchToken = false
    var isEditingSidebar = false
    enum InfoPanelState { case hidden, shown, forced }
    private var infoPanel = InfoPanelState.hidden
    var isInfoPresented: Bool {
        get { infoPanel != .hidden }
        set { infoPanel = newValue ? (infoPanel == .forced ? .forced : .shown) : .hidden }
    }
    var infoFits = true {
        didSet { if infoFits != oldValue, infoPanel == .forced { infoPanel = .shown } }
    }
    var isInfoShown: Bool {
        get { infoPanel == .forced || infoPanel == .shown && infoFits }
        set { infoPanel = newValue ? (infoFits ? .shown : .forced) : .hidden }
    }
    var familyFeatures: [String: [FeatureSetting]] = [:]
    var featureFlash: FeatureFlash?
    var familyAxes: [String: AdjustedAxes] = [:]

    // MARK: Prompts

    var installPrompt: InstallPrompt?
    var manyActivationPrompt: ManyActivationPrompt?
    var copySwitchPrompt: CopySwitchRequest?
    var locationSwitchPrompt: LocationSwitchRequest?
    var duplicatePrompt: DuplicatePrompt?
    var replacementFailure: String?
    var replacePrompt: DuplicatePrompt?
    var openAppsReplacePrompt: OpenAppsReplacePrompt?
    var trashSharedRoot: String?
    @ObservationIgnored private var checkingTrash = Set<[String]>()
    var trashPlan: TrashPlan? {
        didSet { if trashPlan != nil { trashSharedRoot = sharedRoot } }
    }
    var textPrompt: TextPrompt? { didSet { resumeSync() } }
    var newTagRequest: NewTagRequest?
    var editingSmartSet: SmartSet? { didSet { resumeSync() } }
    var editingApps: UUID? { didSet { resumeSync() } }
    var editingCharacterSet: CustomCharacterSet? { didSet { resumeSync() } }
    var deletingCharacterSets: [CustomCharacterSet] = []
    var isClearingCaches = false
    var documentFonts: DocumentFontsReport?
    var importing: ImportPrompt? {
        didSet {
            if let oldValue, oldValue.id != importing?.id { oldValue.library.discard() }
            showHeldToast()
        }
    }
    var showsBackupSheet = false
    var restorePrompt: BackupContents?
    private(set) var job: LibraryJob? { didSet { resumeSync() } }
    @ObservationIgnored var noteDraft: (family: String, text: String)?
    @ObservationIgnored var addedLocations: AddedLocations?
    @ObservationIgnored var documentMatchesCache: (report: UUID, fingerprint: Int, matches: [DocumentFontMatch])?
    private(set) var toast: String?
    @MainActor final class ToastUndo {
        private var action: (() -> Void)?

        init(_ action: @escaping () -> Void) { self.action = action }

        func callAsFunction() {
            let undo = action
            action = nil
            undo?()
        }
    }

    private(set) var toastUndo: ToastUndo?
    @ObservationIgnored private var heldToasts: [(message: String, undo: (() -> Void)?)] = []
    @ObservationIgnored private var remoteChanges = [String: ActiveFont.Match]()
    @ObservationIgnored private var remoteLibrary: UUID?
    @ObservationIgnored private var remoteRoot: String?
    @ObservationIgnored private var checkingRemote = false
    @ObservationIgnored private var protectingToast = false

    // MARK: Compare

    var compareEntries: [CompareEntry] = []

    // MARK: Opening files

    @ObservationIgnored var openQueue: (batches: [(urls: [URL], target: SidebarItem?)], task: Task<Void, Never>?) = ([], nil)
    var awaitingScan: [OpenedFiles] = []

    // MARK: Private

    @ObservationIgnored private(set) var started = false
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var rescanTask: Task<Void, Never>?
    @ObservationIgnored private var coverageTask: Task<Void, Never>?
    @ObservationIgnored private var measurementTask: Task<Void, Never>?
    @ObservationIgnored private var leaving: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var letterGuessTask: Task<Void, Never>?
    @ObservationIgnored private var letterGuessesPending = false
    @ObservationIgnored private var measuredAtRefresh = 0
    @ObservationIgnored private var coverageRun = 0
    @ObservationIgnored private var measurementRun = 0
    @ObservationIgnored private var pendingPrompts: [(overActivationSheets: Bool, show: (AppModel) -> Void)] = []
    @ObservationIgnored private var watchingPrompts = false
    @ObservationIgnored private var problemsTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    // Operations run one at a time, or their changes to the records would overwrite each other.
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var lastScan = Date.distantPast
    @ObservationIgnored private(set) var scanCount = 0
    @ObservationIgnored private var revealProgress: Task<Void, Never>?
    @ObservationIgnored private var latestProgress: ScanProgress?
    @ObservationIgnored private var progressDue = false
    @ObservationIgnored private var runningOperations = 0
    @ObservationIgnored private var queuedOperations = 0 { didSet { updateWorking() } }
    @ObservationIgnored private var changeSeenBeforeScan: Int?
    @ObservationIgnored private var operationCount = 0
    @ObservationIgnored private var expectations: [Expectation] = []
    @ObservationIgnored private lazy var folderWatcher = FolderWatcher { [weak self] changed in
        self?.fontsChanged(changed.map(ScanScope.files) ?? .everything)
    }
    @ObservationIgnored private var pendingScope: ScanScope?
    @ObservationIgnored private var heldScope: ScanScope?
    @ObservationIgnored private var runningScan: (id: Int, scope: ScanScope, check: Bool)?
    @ObservationIgnored private var changedDuringScan: Set<String> = []
    @ObservationIgnored private var fontdChangedDuringScan = false
    @ObservationIgnored private var loadingCoverage: Set<FaceID> = []
    @ObservationIgnored private var fontsFolderCheck: Task<Void, Never>?
    @ObservationIgnored var visibleCache: (key: VisibleKey, families: [Family], ids: Set<String>?)?
    @ObservationIgnored var unfilteredVisibleCache: (key: VisibleKey, families: [Family], ids: Set<String>?)?
    @ObservationIgnored var recentArrivalsCache: RecentArrivals?
    @ObservationIgnored var baseListedCache: (key: VisibleKey, families: [Family])?
    @ObservationIgnored private var loweredNameCache: (fingerprint: Int, map: [String: [String]])?
    @ObservationIgnored var locationOnlyCache: (fingerprint: Int, locationRevision: Int, families: [Set<SidebarItem>: [String: Family]])?
    @ObservationIgnored var visibleCountsCache: (key: VisibleKey, active: Int, appOnly: [String])?
    @ObservationIgnored var styleOptionsCache: (fingerprint: Int, dataRevision: Int, weights: [SearchToken.StyleOption], widths: [SearchToken.StyleOption])?
    @ObservationIgnored var fontRowsCache: (key: FontRowsKey, rows: [FontRow], families: [Family])?
    @ObservationIgnored var unfilteredFontRowsCache: (key: FontRowsKey, rows: [FontRow], families: [Family])?
    @ObservationIgnored var suggestedPlacesCache: (key: SuggestedPlacesKey, lists: [(title: String, rows: [SidebarRow])])?
    @ObservationIgnored var suggestedFamiliesCache: (key: VisibleKey, families: [Family], names: [String])?
    @ObservationIgnored var fontRowDetails: (key: FontRow.DetailsKey, details: [String: FontRow.Details])?
    @ObservationIgnored let characterSetLookup = CharacterSetLookup()
    @ObservationIgnored var customSetsCache: (sets: [CustomCharacterSet], definitions: [CharacterSetDefinition])?
    @ObservationIgnored var similarCache: (key: SimilarKey, table: SimilarFonts)?
    @ObservationIgnored var listReturn: Set<SidebarItem>?
    @ObservationIgnored var listReturnPage: String?
    @ObservationIgnored private var savedGroups: ScannedGroups?
    #if CICERO_MEASURE
    @ObservationIgnored private(set) var measuredLibraries = 0
    @ObservationIgnored var searchApplies: (() -> Void)?
    @ObservationIgnored private(set) var endedScans = 0
    @ObservationIgnored var lastTrashed: [String: String] = [:]
    @ObservationIgnored private var showPartSettleTask: Task<Void, Never>?
    #endif

    init() {
        let locations = Locations.standard
        scanner = LibraryScanner(locations: locations, versionDefaults: .standard)
        store = UserDataStore(locations: locations)
        temporaryHistoryFile = TemporaryHistoryFile(support: locations.support)
        temporaryHistory = temporaryHistoryFile.load()
        followedLocationsFile = FollowedLocationsFile(support: locations.support)
        followedLocations = followedLocationsFile.load()
        appLock = LaunchWait.lock(support: locations.support)
        launchEngine = ActivationEngine(locations: locations)
        languages = LanguageCatalog(contentsOf: Bundle.main.url(forResource: "Languages", withExtension: "json"))
        scriptSamples = ScriptSamples(languages: languages)
        characterSetCatalog = CharacterSetCatalog(contentsOf: Bundle.main.url(forResource: "CharacterSets", withExtension: "json"))
        coverage = CoverageIndex(caches: locations.caches, languages: languages)
        measurements = MeasurementIndex(caches: locations.caches,
                                        embedder: LetterEmbedding(contentsOf: Bundle.main.url(forResource: "LetterEmbedding", withExtension: "mlmodelc")))
        pageContents = PageContents(coverage: coverage)
        guesser = ClassificationGuesser(caches: locations.caches)
        let defaults = UserDefaults.standard
        if !store.hasSavedData, defaults.object(forKey: Self.guessesClassificationsKey) == nil {
            defaults.set(true, forKey: Self.asksAboutGuessingKey)
        }
        let asks = defaults.bool(forKey: Self.asksAboutGuessingKey)
        asksAboutGuessing = asks
        guessesClassifications = !asks && defaults.object(forKey: Self.guessesClassificationsKey) as? Bool ?? true
        let modified = try? locations.support.appendingPathComponent("user-data.json").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if appLock == nil { store.markReadOnly(UserData.lockUnavailableMessage) }
        let hasSync = defaults.bool(forKey: "sync.hasRecord") || SyncStore.hasRecord(support: locations.support)
        data = store.load(startFreshIfDamaged: !hasSync)
        if !store.isReadOnly, !temporaryHistory.entries.isEmpty { temporaryHistoryFile.save(temporaryHistory) }
        let whole = store.hasSavedData
        if data.fontLibraryPath.isEmpty { data.fontLibraryPath = locations.defaultFontLibrary.path }
        if guessesClassifications { classificationGuesses = guesser.guesses }
        keepListSettings()
        if !store.isReadOnly { stopSortingByGoneSet() }
        refreshTagDots()
        restoreGroups()
        MappedFonts.copyFromDrives()
        FolderPath.stopAskingServers()
        restoreLibrary()
        if appLock != nil, !store.isReadOnly, hasSync {
            openSync(modified: modified, whole: whole)
        } else if officeAvailable { watchSync() }
        if appLock != nil, !store.isReadOnly, let path = UserDefaults.standard.string(forKey: "sync.waiting") {
            waitForLibrary(URL(fileURLWithPath: path, isDirectory: true), joining: defaults.bool(forKey: "sync.joinWaiting"))
        }
        launchEngine = ActivationEngine(locations: locations, registrar: CoreTextRegistrar { [weak self] paths in
            Task { @MainActor [weak self] in
                guard let self, !self.store.isReadOnly else { return }
                self.enqueue { model in
                    guard !model.store.isReadOnly else { return }
                    guard !model.sync.removing else { return }
                    let failed = await ActivationRunner.reconcileLate(paths, activeInFonts: model.library.activePaths, store: model.store,
                                                                     engine: model.engine, current: { model.data }, publish: model.publishActivation)
                    if !failed.isEmpty { model.showToast(String(localized: "Some fonts changed after macOS took too long to respond. Check their status.")) }
                    model.rescanQuietly()
                }
            }
        }, versionDefaults: .standard)
        begin()
        if appLock != nil {
            commandRequests = CommandRequests(model: self)
            commandRequests?.start()
        }
    }

    // MARK: Lifecycle

    private func begin() {
        store.onFailedWrite { [weak self] in
            Task { @MainActor in self?.showToast(String(localized: "Cicero couldn’t save the last change. Check that the disk has space and can be written to.")) }
        }
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.waitingForWindow else { return }
                self.fetchSharedFonts()
            }
        }
        for name in [NSWorkspace.didUnmountNotification, NSWorkspace.didMountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.refreshWatchers(on: volume.path, mounted: name == NSWorkspace.didMountNotification)
                }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.askDrives() }
        }
        DriveEject { [weak self] volume in self?.leave(volume) ?? true }.start()
        checkOfficeFolders()
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncPoll?.cancel() }
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.showRemoteChanges()
                self?.askDrives()
                self?.checkFollowedLocations()
                if self?.syncOn == true {
                    self?.pollSync(activated: true)
                } else { self?.scheduleSync() }
                if let self, !self.sync.removing, self.officeAvailable, self.engine.hasTransfer, self.runningOperations == 0 {
                    self.enqueue { model in
                        if await model.engine.finishTransfer(records: model.data.records) { model.engine.clearTransfer(&model.data.records) }
                    }
                }
                guard let self, self.runningOperations == 0, Date().timeIntervalSince(self.lastScan) > 60,
                      self.runningScan.map({ $0.scope != .everything }) ?? true
                else { return }
                self.rescan(check: true)
            }
        }
        center.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.today = Calendar.current.startOfDay(for: .now) }
        }
        center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.prepareToQuit() }
        }
        // Posted to this process's own center when any app, Cicero included, changes the registered fonts.
        center.addObserver(
            forName: Notification.Name(kCTFontManagerRegisteredFontsChangedNotification as String), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.fontsChanged(.fontd(except: [])) }
        }
        if store.isReadOnly {
            showToast(store.readOnlyMessage)
            rescan(check: true)
            return
        }
        let renaming = launchEngine.hasInactiveFolderMoves
        let reassembling = launchEngine.hasLibraryMove
        enqueue { model in
            await model.syncOpening?.value
            if model.sync.removing {
                await model.completeRemoval()
                guard !model.sync.removing else { return }
            }
            let support = model.locations.support
            var repairedLegacy = false
            if AppFolderMoves.exists(support: support) {
                let before = model.data.records
                let after = await Task.detached(priority: .utility) { AppFolderMoves.recover(before, support: support) }.value
                if after != before {
                    model.data.records = after; repairedLegacy = true
                    guard await model.store.flushDurably() else {
                        model.store.markReadOnly(String(localized: "Cicero couldn’t confirm the save. Check the disk and reopen Cicero before making more changes."))
                        model.showToast(model.store.readOnlyMessage)
                        return
                    }
                }
                await Task.detached(priority: .utility) { AppFolderMoves.remove(recorded: after.appFolderOrigins, support: support) }.value
            }
            if !(await model.engine.finishTransfer(records: model.data.records)) {
                model.showToast(String(localized: "Some fonts couldn’t be moved. Reconnect both folders and reopen Cicero."))
            } else { model.engine.clearTransfer(&model.data.records) }
            if reassembling { await model.engine.finishLibraryMove(libraryPath: model.data.fontLibraryPath, records: model.data.records) }
            let temporary = model.data.records.temporary
            model.data.records = await model.engine.reconcileTemporary(model.data.records)
            let endedTemporary = model.data.records.temporary != temporary
            model.engine.clearTemporaryCopies(model.data)
            if renaming { await model.finishInactiveFolderMoves() }
            await model.engine.finishInterruptedImports(model.data.records)
            var settled = false
            if model.data.records.needsActivationRecovery {
                settled = await model.settlePendingOnLaunch()
                guard !model.store.isReadOnly else { return }
            }
            model.startImportWatch()
            if renaming || reassembling || settled || repairedLegacy || endedTemporary { model.rescan(check: true) }
        }
        if !renaming && !reassembling { rescan(check: true) }
    }

    private func finishInactiveFolderMoves() async {
        let moved = await engine.finishInactiveFolderMoves(data.records)
        var data = self.data
        data.records = moved.records
        data.fontFiles = ActivationEngine.paths(data.fontFiles, following: moved.moves)
        self.data = data
        // The notes on the moves go only once they're saved, so a launch that stops in between, or a save that fails, still has them.
        let store = store
        if await Task.detached(priority: .utility, operation: { store.flush(durably: true) }).value {
            engine.forgetInactiveFolderMoves()
        }
    }

    func start() {
        guard !started else { return }
        started = true
        openWaitingFiles()
    }

    private func restoreLibrary() {
        let scanner = scanner, records = data.records, folders = data.folders, coverage = coverage, measurements = measurements
        let places = scanInput
        let read = SavedLibraryRead {
            MappedFonts.learn(folders: places.folders.map(\.path), files: places.files)
            return scanner.savedLibrary(records: records, folders: folders)
        }
        restoring = read
        Task.detached(priority: .utility) { [weak self] in
            await read.finished()
            let loadedCoverage = coverage.loadSaved(removingOldFile: true)
            measurements.loadSaved(upgrading: true)
            guard loadedCoverage else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.coverageRevision &+= 1
                self.characterSetLookup.reset()
            }
        }
    }

    private func finishRestoring() {
        guard let read = restoring else { return }
        restoring = nil
        #if CICERO_MEASURE
        let waiting = ContinuousClock.now
        #endif
        let saved = read.wait()
        #if CICERO_MEASURE
        Measurements.record("restore.wait", ms: (ContinuousClock.now - waiting).milliseconds, detail: "\(saved?.families.count ?? 0) families")
        #endif
        guard let saved else { return }
        storedLibrary = saved
        Task { @MainActor [weak self] in
            guard let self else { return }
            FontLoader.shared.prefetch(self.visibleFamilies.prefix(Self.readAheadFirst).map(\.regular.face))
        }
    }

    private func prepareToQuit() {
        sharedPaused = true
        cancelSharedDownload()
        libraryWait?.cancel()
        for task in mountTasks.values { task.cancel() }
        network?.cancel()
        syncDelay?.cancel()
        syncCheck?.cancel()
        sharingCheck?.cancel()
        stopCheckingUploads()
        syncTimer?.cancel()
        syncPoll?.cancel()
        sharedRecheck?.cancel()
        syncWatcher = nil
        commandRequests?.stop()
        if let noteDraft { setNote(noteDraft.text, forFamily: noteDraft.family) }
        #if CICERO_MEASURE
        let measuring = Measurements.begin("quit.endUntilQuit")
        let untilQuit = data.records.temporary.values.count { $0.scope == .untilQuit }
        #endif
        if !store.isReadOnly {
            if let departure = data.departure { engine.endDepartingFonts(departure) }
            isQuitting = true
            data.records = engine.endUntilQuit(data.records)
            temporaryHistoryFile.flush()
            followedLocationsFile.flush()
            engine.clearTemporaryCopies(data)
        }
        #if CICERO_MEASURE
        measuring.end(detail: "\(untilQuit) files")
        Measurements.flush()
        #endif
        store.flush()
        sync.quit(support: locations.support, data: syncReady ? data : nil)
        scanner.flush()
        coverage.flush()
        measurements.flush()
        appLock?.release()
    }

    // MARK: Scanning

    var scanInput: ScanInput {
        var input = ScanInput(folders: data.scannedFolders(), files: data.fontFiles, records: data.records)
        if awaitingPrivateLibrary { input.folders.removeAll { $0.id == WatchedFolder.fontLibraryID } }
        input.syncing = libraryShared
        return input
    }

    @discardableResult
    func rescan(changes: Set<String>? = nil, check: Bool = false) -> Int {
        rescan(changes.map(ScanScope.files) ?? .everything, check: check)
    }

    @discardableResult
    func rescanQuietly(_ ids: [UUID]? = nil) -> Int {
        let scan = rescan()
        for id in ids ?? data.folders.map(\.id) { quietLocations[id] = max(quietLocations[id] ?? scan, scan) }
        if ids == nil { quietEverywhere = max(quietEverywhere ?? scan, scan) }
        return scan
    }

    @discardableResult
    func rescanFontd(except: Set<String> = []) -> Int {
        rescan(.fontd(except: except), check: false)
    }

    @discardableResult
    private func rescan(_ asked: ScanScope, check: Bool) -> Int {
        let merged = [heldScope, pendingScope].compactMap(\.self).reduce(asked) { $0.adding($1) }
        heldScope = nil
        pendingScope = nil
        rescanTask?.cancel()
        rescanTask = nil
        if let running = runningScan, running.scope.walksFolders || sharedTask != nil || (libraryShared && check && merged.isFilesOnly), !merged.walksAll {
            switch merged {
            case .files(let changes):
                if changes.isEmpty { return running.id }
                changedDuringScan.formUnion(changes)
            case .fontd(let except):
                changedDuringScan.formUnion(except)
                fontdChangedDuringScan = true
            case .everything: break
            }
            return running.id + 1
        }
        var scope = merged.adding(.files(changedDuringScan))
        if fontdChangedDuringScan { scope = scope.adding(.fontd(except: [])) }
        changedDuringScan = []
        fontdChangedDuringScan = false
        if let running = runningScan { scope = scope.adding(running.scope) }
        let check = check && runningScan?.check != false
        scanTask?.cancel()
        if scope == .everything {
            lastScan = Date()
            askDrives()
        }
        scanCount += 1
        let id = scanCount
        runningScan = (id, scope, check)
        scanScopes[id] = scope
        let input = scanInput
        let fontsFolders = [locations.userFonts.path, locations.allUsersFonts.path]
        folderWatcher.watch(fontsFolders + input.folders.map(\.path), files: input.files, hidden: [locations.adobeFontsInAdobeApps?.path].compactMap { $0 },
                            sharedLibrary: input.folders.first { $0.id == WatchedFolder.fontLibraryID }?.path)
        latestProgress = .finding
        progressDue = false
        revealProgress?.cancel()
        revealProgress = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, self.runningScan?.id == id else { return }
            self.progressDue = true
            self.showProgress(check: check)
            guard scope == .everything else { return }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, self.runningScan?.id == id else { return }
            self.askDrives()
        }
        let scanner = scanner
        let report: @Sendable (ScanProgress) -> Void = { [weak self] progress in
            guard let self else { return }
            Task { @MainActor in
                guard self.runningScan?.id == id else { return }
                self.latestProgress = progress
                self.showProgress(check: check)
            }
        }
        let show: @Sendable (Library) async -> Void = { [weak self] part in
            guard let whole = await MainActor.run(body: { self?.runningScan?.id == id ? self?.library : nil }) else { return }
            let shown = whole.showing(newIn: part)
            let rows = (await self?.prepare(shown))?.rows
            await MainActor.run { self?.showPart(shown, rows: rows, scan: id) }
        }
        let restoring = restoring
        let locations = locations
        let opening = syncReady ? nil : syncOpening
        let priority: TaskPriority = check && !hasScanned && scanner.hasSavedLibrary ? .utility : .userInitiated
        // Detached: a task of the main actor starts only once the main thread is free, which at launch is after the window is made.
        scanTask = Task.detached(priority: priority) { [weak self] in
            await restoring?.finished()
            var input = input
            await opening?.value
            await self?.waitForSharing()
            if await self?.awaitingPrivateLibrary == true { input.folders.removeAll { $0.id == WatchedFolder.fontLibraryID } }
            input.syncing = await self?.libraryShared == true
            MappedFonts.learn(folders: input.folders.map(\.path), files: input.files)
            do {
                let scanned = switch scope {
                case .everything: try await scanner.scan(input, progress: report, showingParts: show)
                case .files(let changes): try await scanner.scan(input, changes: changes, progress: report, showingParts: show)
                case .fontd(let except): try await scanner.scan(input, keepingWalksExcept: except, progress: report, showingParts: show)
                }
                try Task.checkCancellation()
                let sharedRoot = input.syncing ? input.folders.first { $0.id == WatchedFolder.fontLibraryID }?.path : nil
                guard let self else { return }
                let snapshot = await self.data
                let decisions = await self.decisions
                let syncing = await self.syncOn
                var previous = await self.library
                let versions = syncing ? SharedVersions(scanned, decisions: decisions, records: snapshot.records, previous: previous, root: snapshot.fontLibrary?.path) : SharedVersions()
                let library = scanned.excludingVersions(versions.hidden, folders: input.folders)
                let prepared = await self.prepare(library)
                MappedFonts.fontsAre(at: scanner.knownStamps().keys)
                let returned = FontLoader.shared.returnedPreviews(in: library)
                while true {
                    try Task.checkCancellation()
                    let changes = library.activationChanges(since: previous, locations: locations)
                    let retry = try await MainActor.run { () throws -> Library? in
                        guard self.runningScan?.id == id else { return nil }
                        try Task.checkCancellation()
                        let current = self.library
                        guard current.hasSameSnapshot(as: previous) else { return current }
                        if self.decisions.choices != decisions.choices || self.syncOn != syncing {
                            self.finishScan(id)
                            self.endScan(id, applied: false)
                            self.rescanQuietly()
                            return nil
                        }
                        self.adoptFontRowDetails(prepared.rows)
                        self.finishScan(id)
                        if self.syncOn, let sharedRoot, sharedRoot == self.data.fontLibrary?.path { self.scannedShared = true }
                        let groups = prepared.groupRevision == self.groupRevision && prepared.guessRevision == self.guessRevision ? prepared.groups : nil
                        self.apply(library, scan: id, changes: changes, preparedGroups: groups, preparedVersions: versions, returnedPreviews: returned)
                        return nil
                    }
                    guard let retry else { break }
                    previous = retry
                }
            } catch {
                await MainActor.run {
                    guard let self, self.runningScan?.id == id else { return }
                    self.finishScan(id)
                    self.libraryWhileReading = nil
                    self.endScan(id, applied: false)
                }
            }
        }
        return id
    }

    struct PreparedScan: Sendable {
        let rows: (key: FontRow.DetailsKey, details: [String: FontRow.Details])?
        let groups: ScannedGroups
        let groupRevision: Int
        let guessRevision: Int
    }

    func fontRowDetailsBuilder(for overrideData: UserData? = nil, groupRevision: Int? = nil) -> FontRow.DetailsBuilder {
        let key = FontRow.DetailsKey(
            groupRevision: groupRevision ?? self.groupRevision, guessRevision: guessRevision, guesses: guessesClassifications,
            locations: FontRow.Inputs.locations(of: self), calendar: .current
        )
        return FontRow.DetailsBuilder(data: overrideData ?? data, classificationGuess: classificationGuess(), key: key)
    }

    private func fontRowPreparation(for count: Int, data overrideData: UserData? = nil, groupRevision: Int? = nil) -> (builder: FontRow.DetailsBuilder, known: [String: FontRow.Details])? {
        guard UserDefaults.standard.string(forKey: "browser.mode") == BrowserMode.list.rawValue else { return nil }
        let builder = fontRowDetailsBuilder(for: overrideData, groupRevision: groupRevision)
        let known = fontRowDetails.flatMap { $0.key == builder.key && $0.details.count <= max(500, count * 2) ? $0.details : nil } ?? [:]
        return (builder, known)
    }

    private func adoptFontRowDetails(_ prepared: (key: FontRow.DetailsKey, details: [String: FontRow.Details])?) {
        guard let prepared, fontRowDetailsBuilder().key == prepared.key else { return }
        fontRowDetails = prepared
    }

    @concurrent
    nonisolated func prepare(_ library: Library, data overrideData: UserData? = nil, nextGroupRevision: Int? = nil) async -> PreparedScan {
        let snapshot = await MainActor.run {
            let groupRev = nextGroupRevision ?? groupRevision
            return (
                searches: !appliedSearch.isEmpty,
                trees: folderTreePreparation(),
                rows: fontRowPreparation(for: library.families.count, data: overrideData, groupRevision: groupRev),
                data: overrideData ?? data,
                guess: classificationGuess(),
                groupRevision: groupRev,
                guessRevision: guessRevision
            )
        }
        if snapshot.searches { library.prepareSearch() }
        Self.prepareFolderTrees(in: library, folders: snapshot.trees.folders, expanded: snapshot.trees.expanded)
        let rows = snapshot.rows.map { ($0.builder.key, FontRow.Details.prepare(for: library.families, builder: $0.builder, known: $0.known)) }
        let groups = Self.computeGroups(for: library, data: snapshot.data, guess: snapshot.guess)
        return PreparedScan(rows: rows, groups: groups, groupRevision: snapshot.groupRevision, guessRevision: snapshot.guessRevision)
    }

    private func prepareLater(_ library: Library) {
        let folders = data.folders.filter { data.showsSubfolders(for: $0) }
        Task.detached(priority: .utility) { [weak self] in
            library.prepareSearch()
            let names = Self.buildLoweredNames(for: library)
            await MainActor.run { if self?.library.fingerprint == names.fingerprint { self?.loweredNameCache = names } }
            for folder in folders { _ = library.folderTree(for: folder.id) }
        }
    }

    private func folderTreePreparation() -> (folders: [WatchedFolder], expanded: Set<UUID>) {
        let folders = data.folders.filter { data.showsSubfolders(for: $0) }
        var expanded = Set(folders.filter { isLocationExpanded($0.id) }.map(\.id))
        for item in selectedItems {
            if case .subfolder(let id, _) = item { expanded.insert(id) }
        }
        return (folders, expanded)
    }

    private nonisolated static func prepareFolderTrees(in library: Library, folders: [WatchedFolder], expanded: Set<UUID>) {
        for folder in folders {
            if expanded.contains(folder.id) {
                _ = library.folderTree(for: folder.id)
            } else {
                _ = library.hasSubfolders(in: folder)
            }
        }
    }

    private func showProgress(check: Bool) {
        guard progressDue || scanProgress != nil, let progress = latestProgress else { return }
        if check, progress == .finding, !library.families.isEmpty { return }
        scanProgress = progress
    }

    private func showPart(_ part: Library, rows: (key: FontRow.DetailsKey, details: [String: FontRow.Details])?, scan id: Int) {
        guard runningScan?.id == id, part.families.count > library.families.count, part.fingerprint != shownLibrary.fingerprint else { return }
        #if CICERO_MEASURE
        let count = part.families.count
        showPartSettleTask?.cancel()
        let settle = MainSettle.begin()
        let measuring = Measurements.begin("showPart")
        #endif
        adoptFontRowDetails(rows)
        libraryWhileReading = part
        #if CICERO_MEASURE
        measuring.end(detail: "\(count) families")
        showPartSettleTask = Task { @MainActor in
            let settled = await settle.wait(quiet: .milliseconds(50), limit: .seconds(2))
            guard !Task.isCancelled else { return }
            Measurements.record("showPart.work", ms: settled.workMs, detail: "\(count) families")
            Measurements.record("showPart.longest", ms: settled.longestMs, detail: "\(count) families")
            Measurements.record("showPart.settle", ms: settled.ms, detail: "\(count) families")
        }
        #endif
    }

    func refusesWhileReading() -> Bool {
        guard isShowingPart else { return false }
        showToast(String(localized: "Wait a moment and try again"))
        return true
    }

    func isStillReading(_ family: String) -> Bool {
        isShowingPart && library.family(family) == nil
    }

    func refusesWhileReading(_ faces: [LibraryFace]) -> Bool {
        isShowingPart && Set(faces.map(\.face.familyName)).contains(where: isStillReading) && refusesWhileReading()
    }

    func queueArrivals(_ paths: Set<String>) {
        if !paths.isEmpty { fontsChanged(.files(paths)) }
    }

    func scanArrivals(_ paths: Set<String>) {
        guard !paths.isEmpty || pendingScope != nil else { return }
        if runningOperations > 0 { queueArrivals(paths) }
        else { rescan(changes: paths) }
    }

    func clearHeldScanScope() {
        heldScope = nil
        pendingScope = nil
    }

    func applyImported(data updated: UserData, scanned: Library?, versions: SharedVersions, prepared: PreparedScan?, changes: Library.ActivationChanges?,
                       tagDots precomputedDots: [String: [TagDot]], hasGroupChange: Bool) {
        if !store.isReadOnly {
            let oldValue = data
            applyingImportData = true
            data = updated
            applyingImportData = false
            store.save(data)
            noteTemporary(since: oldValue.records)
            if syncOpening != nil, sync.changed(from: oldValue, to: data) { scheduleSync() }
            keepListSettings()
            if data.records != oldValue.records { store.flushAsync() }
            if data.sidebar != oldValue.sidebar { unfilteredFontRowsCache = nil }
            dataRevision &+= 1
            if data.records != oldValue.records { locationRevision &+= 1 }
            if hasGroupChange { groupRevision &+= 1 }
            if precomputedDots != tagDots {
                tagDots = precomputedDots
                unfilteredFontRowsCache = nil
            }
        }
        if let scanned, let prepared, let changes, runningScan == nil {
            scanCount += 1
            let id = scanCount
            lastScan = Date()
            adoptFontRowDetails(prepared.rows)
            if syncOn, data.fontLibrary != nil { scannedShared = true }
            apply(scanned, scan: id, changes: changes, preparedGroups: prepared.groups, preparedVersions: versions)
            if hasGroupChange { applyGroups(prepared.groups) }
        } else {
            if hasGroupChange { refreshGroups() }
            rescan()
        }
    }

    private func finishScan(_ id: Int) {
        guard runningScan?.id == id else { return }
        runningScan = nil
        let moved = folderWatcher.followLearned()
        if !moved.isEmpty { fontsChanged(.fontd(except: moved)) }
        if !changedDuringScan.isEmpty || fontdChangedDuringScan { scheduleRescan(after: 0) }
    }

    private func endScan(_ id: Int, applied: Bool = true) {
        let scope = scanScopes[id]
        scanScopes = scanScopes.filter { $0.key > id }
        if applied, let scope { releaseDownloads(after: id, scope: scope) }
        quietLocations = quietLocations.filter { $0.value > id }
        if let quiet = quietEverywhere, quiet <= id { quietEverywhere = nil }
        if applied { lastAppliedScan = max(lastAppliedScan, id) }
        lastEndedScan = max(lastEndedScan, id)
        if let added = addedLocations, added.scan <= id { addedLocations = nil }
        #if CICERO_MEASURE
        endedScans += 1
        #endif
        if scanCount == id {
            revealProgress?.cancel()
            progressDue = false
            scanProgress = nil
        }
        dropExpectations(confirmedBy: id)
        mergeExpectations()
        if applied {
            showOpenedFiles(after: id)
            checkFollowedLocations()
        }
        appSets.scanEnded()
    }

    private func fontsChanged(_ scope: ScanScope) {
        if runningOperations > 0 {
            if case .fontd = scope {
                changeSeenBeforeScan = scanCount
            } else {
                heldScope = heldScope.map { $0.adding(scope) } ?? scope
            }
            return
        }
        var scope = scope
        if case .fontd = scope, leaving.isEmpty, Date().timeIntervalSince(lastScan) > ScanScope.walkEvery { scope = .everything }
        pendingScope = pendingScope.map { $0.adding(scope) } ?? scope
        if let sharedBatch, pendingScope?.isFilesOnly == true {
            if rescanTask == nil { scheduleRescan(after: SharedDownloads.scanDelay(files: sharedBatch.paths.count)) }
        } else {
            scheduleRescan(after: pendingScope?.isFilesOnly == true ? 0.05 : 0.3)
        }
        let changed: Set<String>? = if case .files(let changed) = scope { changed } else { nil }
        // macOS turns on a font put in a Fonts folder a few seconds later and says so, but says nothing when it doesn't take the font: look again then.
        let fontsFolders = [locations.userFonts.path + "/", locations.allUsersFonts.path + "/"]
        if let changed, changed.contains(where: { path in fontsFolders.contains { path.hasPrefix($0) } }) {
            fontsFolderCheck?.cancel()
            fontsFolderCheck = Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                self?.fontsChanged(.fontd(except: []))
            }
        }
    }

    private func scheduleRescan(after delay: Double) {
        rescanTask?.cancel()
        rescanTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.rescan(self.pendingScope ?? .files([]), check: true)
        }
    }

    func fileFace(_ face: FontFace) -> FileFace {
        // Read here, or a view whose font keeps its names in a new file isn't updated: the loader's generations aren't observable.
        _ = library
        return FileFace(face)
    }

    func currentCoverage(of face: FaceID) -> FaceCoverage? {
        coverage.coverage(of: face, stamp: scanner.knownStamps()[face.path])
    }

    func loadCoverage(for family: Family) {
        loadCoverage(of: family.faces.map(\.face))
    }

    func loadCoverageInPlaces(_ families: [Family]) {
        guard !shownPlaces.isEmpty else { return }
        let whole = shownLibrary
        loadCoverage(of: families.compactMap { family in
            guard let all = whole.family(family.id), let style = all.face(matching: family.regular.id), style.id != all.regular.id else { return nil }
            return style.face
        })
    }

    private var unavailableForIndexing: Set<String> {
        library.offlinePaths.union(unavailableOfficeSources).union(FontLoader.shared.failedPaths)
    }

    private func loadCoverage(of faces: [FontFace]) {
        let unavailable = unavailableForIndexing
        let stamps = scanner.knownStamps()
        let missing = faces.filter { !unavailable.contains($0.path) && !loadingCoverage.contains($0.id) && coverage.coverage(of: $0.id, stamp: stamps[$0.id.path]) == nil }
        guard !missing.isEmpty else { return }
        let index = coverage, clears = coverageClears
        loadingCoverage.formUnion(missing.map(\.id))
        Task {
            for (number, face) in missing.enumerated() {
                _ = await index.coverage(computing: face)
                guard self.coverageClears == clears else { return }
                self.loadingCoverage.remove(face.id)
                if number % 200 == 199 { self.coverageRevision &+= 1 }
            }
            if missing.contains(where: { index.coverage(of: $0.id) != nil }) { self.coverageRevision &+= 1 }
        }
    }

    func rebuildFontList() {
        coverageTask?.cancel()
        measurementTask?.cancel()
        letterGuessTask?.cancel()
        letterGuessTask = nil
        letterGuessesPending = false
        coverageRun &+= 1
        measurementRun &+= 1
        coverageProgress = nil
        measurementProgress = nil
        scanner.clearCache()
        coverage.clearCache()
        loadingCoverage = []
        coverageClears &+= 1
        measurements.clearCache()
        coverageRevision &+= 1
        measurementRevision &+= 1
        letterGuesses = [:]
        guessRevision &+= 1
        SampleWidths.shared.clearSaved()
        rebuildScanID = rescan()
    }

    private func apply(_ new: Library, scan id: Int, changes: Library.ActivationChanges, preparedGroups: ScannedGroups? = nil,
                       preparedVersions: SharedVersions, returnedPreviews: FontLoader.ReturnedPreviews? = nil) {
        let signpost = Signposts.library.beginInterval("Apply")
        defer { Signposts.library.endInterval("Apply", signpost) }
        #if CICERO_MEASURE
        let measuring = Measurements.begin("apply")
        defer { measuring.end(detail: "\(library.families.count) families") }
        #endif
        libraryWhileReading = nil
        let first = !hasScanned
        let rebuilding = rebuildScanID.map { id >= $0 } ?? false
        hasScanned = true
        if rebuilding { rebuildScanID = nil }
        defer { guessClassifications() }
        // Looking for gone added files every time touches their folder, which may be one macOS asks about, like Downloads.
        if !store.isReadOnly, !new.goneFiles.isEmpty || !data.missingFontFiles.isEmpty { data.noteGoneFiles(new.goneFiles) }
        if versions != preparedVersions { versions = preparedVersions }
        if libraryShared || !data.records.office.isEmpty { refreshSharedFiles(new) }
        checkVersions()
        if hasActiveChanges { followActive() }
        if syncOn {
            if let root = data.fontLibrary, new.unavailableFolders[WatchedFolder.fontLibraryID] == nil {
                sync.libraryRead(root.path)
            }
            unreadFonts = new.unreadShared
            heldFonts.formIntersection(unreadFonts.union(new.downloadsForActivation(Array(pendingActiveEdits))))
            if unreadFonts.isEmpty { sharedFailure = nil }
            fetchSharedFonts()
        }
        if !sync.removing, !store.isReadOnly, !new.staleOfficeOrigins.isEmpty {
            let stale = new.staleOfficeOrigins
            enqueue { model in
                guard !model.sync.removing else { return }
                let outcome = await ActivationRunner.run([:], store: model.store, engine: model.engine, current: { model.data },
                                                         publish: model.publishActivation, staleOfficeOrigins: stale)
                if !outcome.saved { model.showToast(outcome.result.message) }
            }
        }
        let returned = unavailableOfficeSources.subtracting(new.unavailableOfficeSources)
        unavailableOfficeSources = new.unavailableOfficeSources
        var previews = [String: String]()
        for path in unavailableOfficeSources where new.activePaths.contains(path) {
            previews[path] = data.records.office[path]?.path
        }
        let switched = FontLoader.shared.setOfficePreviews(previews, returned: returnedPreviews)
        forgetPageContents(switched)
        if !sync.removing, !store.isReadOnly, !data.records.office.isEmpty {
            let returnedOff = returned.filter { data.records.office[$0] != nil && !data.records.inPlace.contains($0) }
            let engine = engine
            let refreshActive = new.copiesToRefresh(records: data.records, returned: first ? returned.union(new.changedOfficeSources) : returned)
                .filter { !libraryShared || engine.officeChoice($0) == true }
            if !returnedOff.isEmpty || !refreshActive.isEmpty {
                enqueue { model in
                    let records = model.data.records
                    let candidates = returnedOff.subtracting(records.inPlace).union(refreshActive.intersection(records.inPlace))
                        .intersection(records.office.keys)
                    let damaged = await new.damagedOfficeSources(among: candidates.intersection(records.inPlace))
                    let wishes = await model.officeWishes(candidates.subtracting(damaged))
                    guard !wishes.isEmpty, let outcome = await model.applyWanted(wishes) else { return }
                    if !outcome.result.failed.isEmpty { model.showToast(String(localized: "Some fonts couldn’t be updated for Office. Check your Fonts folder and try again.")) }
                }
            }
        }
        endCopies(in: new, returned: returned)
        followRenamed(new.movedFiles)
        defer { if checkedOfficeFolders != officeFoldersKey { checkOfficeFolders() } }
        guard first || rebuilding || !switched.isEmpty || new.fingerprint != library.fingerprint else { return endScan(id) }
        if first, !rebuilding, new.hasSameSnapshot(as: library) {
            library = new
            endScan(id)
            openWaitingFiles()
            refreshGroups()
            updateCoverage()
            updateProblems()
            prepareLater(new)
            return
        }
        let previous = library
        if !store.isReadOnly, !changes.activated.isEmpty { data.recordActivations(changes.activated) }
        library = new
        if searchText.isEmpty { suggestedFamiliesCache = nil }
        applyingScan = id
        if !store.isReadOnly { activateAddedFonts(changes, since: previous, turnedOn: turnOnDownloaded().union(new.movedFiles.values).union(new.renamedFiles)) }
        applyingScan = nil
        fixGoneSubfolderSelection(in: new)
        endScan(id)
        if first {
            openWaitingFiles()
        }
        if first || rebuilding || !hasSameGroups(previous, new) {
            if let preparedGroups { applyGroups(preparedGroups) } else { refreshGroups() }
        }
        if selectedIDs.contains(where: { new.family($0) == nil }) { selectedIDs = selectedIDs.filter { new.family($0) != nil } }
        let isGone = { (style: SelectedStyle) in
            let faces = self.family(style.familyID)?.faces ?? []
            return faces.count < 2 || !faces.contains { $0.id == style.faceID }
        }
        if selectedStyles.contains(where: isGone) { selectedStyles.removeAll(where: isGone) }
        if let open = openFamilyID, new.family(open) == nil { openFamilyID = nil }
        if compareEntries.contains(where: { new.family($0.familyID) == nil }) { compareEntries.removeAll { new.family($0.familyID) == nil } }
        if let similar = similarFamilyID, new.family(similar) == nil { endSimilar() }
        forgetPreviews(new.changedPaths.subtracting(switched))
        scanner.tookChanges(new.changedPaths)
        FontLoader.shared.prefetch(visibleFamilies.prefix(Self.readAheadFirst).map(\.regular.face))
        if !first, !rebuilding, let batch = sharedBatch, batch.paths.count >= 100 {
            measurementsDeferred = true
        } else if first || rebuilding || !switched.isEmpty || !new.changedPaths.isEmpty
            || !previous.families.elementsEqual(new.families, by: { $0.isIdentical(to: $1) || $0.regular.face.id == $1.regular.face.id }) {
            updateCoverage()
        } else {
            updateMeasurements(from: previous.families, to: new.families)
        }
        updateProblems()
        prepareLater(new)
    }

    private func fixGoneSubfolderSelection(in library: Library) {
        let gone = selectedItems.filter { item in
            guard case .subfolder(let id, let rel) = item else { return false }
            return library.folderTree(for: id)?.nodes[rel] == nil
        }
        guard !gone.isEmpty else { return }
        var next = selectedItems.subtracting(gone)
        for item in gone {
            guard case .subfolder(let id, let rel) = item, data.folders.contains(where: { $0.id == id }) else { continue }
            let fallback = FolderTree.ancestors(of: rel).reversed().first { library.folderTree(for: id)?.nodes[$0] != nil }
            next.insert(fallback.map { .subfolder(id, $0) } ?? .folder(id))
        }
        if next.isEmpty { selection = .all } else { selectSidebarItems(next) }
    }

    func endDownload(_ id: UUID, failed: [String], holding: Bool) {
        guard let paths = downloadingPaths.removeValue(forKey: id), holding else { return }
        for path in paths.subtracting(failed) { downloadedBefore[path] = scanCount + 1 }
    }

    private func releaseDownloads(after id: Int, scope: ScanScope) {
        guard !downloadedBefore.isEmpty else { return }
        let offline = library.offlinePaths.union(library.neverOnDisk)
        downloadedBefore = downloadedBefore.filter { path, after in
            let checked = switch scope {
            case .everything: true
            case .files(let changes): changes.contains(path)
            case .fontd(let except): except.contains { path == $0 || path.hasPrefix($0 + "/") }
            }
            return id < after || !checked || offline.contains(path)
        }
    }

    private func activateAddedFonts(_ changes: Library.ActivationChanges, since previous: Library, turnedOn: Set<String>) {
        let away = changes.away
        guard job != .restoring, !changes.added.isEmpty, !previous.families.isEmpty || !turnedOn.isEmpty || !away.isEmpty else { return }
        guard (data.activatesLocationFonts && !data.folders.isEmpty) ||
                (quietEverywhere == nil && !away.isDisjoint(with: data.records.inPlace)) else { return }
        let unseen = changes.added
        let ownDownloads = Set(downloadingPaths.values.joined()).union(downloadedBefore.keys)
        let linked = data.folders.filter { $0.appName != nil || !$0.apps.isEmpty }
        let active = data.activatesLocationFonts ? data.folders.filter { !linked.contains($0) && quietLocations[$0.id] == nil } : []
        let quiet = data.folders.filter { quietLocations[$0.id] != nil }.flatMap { FolderPath.prefixes(of: $0) }
        let back = quietEverywhere != nil ? [] : away.intersection(data.records.inPlace).subtracting(turnedOn).subtracting(ownDownloads).filter { path in !quiet.contains(where: path.hasPrefix) }
        guard !active.isEmpty || !back.isEmpty else { return }
        let linkedPaths = linked.flatMap { FolderPath.prefixes(of: $0) }
        let activePaths = active.flatMap { FolderPath.prefixes(of: $0) }
        var seen = Set<FaceID>()
        var faces = unseen.filter { face in
            let path = face.face.path
            guard !linkedPaths.contains(where: path.hasPrefix) else { return false }
            if back.contains(path) { return true }
            return activePaths.contains(where: path.hasPrefix) && !turnedOn.contains(path) && !ownDownloads.contains(path)
                && (!away.contains(path) || data.records.inPlace.contains(path))
        }
        faces = faces.filter { seen.insert($0.id).inserted }
        let added = addedLocations.flatMap { added in
            let prefixes = added.folders.flatMap { FolderPath.prefixes(of: $0) }
            return faces.allSatisfy { face in prefixes.contains(where: face.face.path.hasPrefix) } ? added : nil
        }
        let paths = Set(faces.map(\.face.path))
        let notes = awaitingScan.filter { $0.note.keptOriginals && !$0.paths.isDisjoint(with: paths) }.map(\.note.message)
        keepOn(faces, added: added, note: notes.isEmpty ? nil : notes.joined(separator: " "))
    }

    @discardableResult
    func turnOnDownloaded() -> Set<String> {
        guard !downloadedToTurnOn.isEmpty else { return [] }
        guard !store.isReadOnly, job != .restoring else {
            downloadedToTurnOn = []
            return []
        }
        let waiting = downloadedToTurnOn
        let isLinked = linkedToApps()
        let added = data.activatesLocationFonts ? data.folders.filter { $0.appName == nil && $0.apps.isEmpty }.flatMap { FolderPath.prefixes(of: $0) } : []
        let wasOn = data.records.inPlace, locations = locations
        let faces = library.families.flatMap(\.rows).filter { face in
            let path = face.face.path
            guard waiting.contains(path), !isLinked(path), !locations.isInInactiveFolder(path) else { return false }
            return wasOn.contains(path) || added.contains(where: path.hasPrefix)
        }
        var read = waiting.intersection(library.unreadableFiles)
        for face in library.families.lazy.flatMap(\.faces) {
            for path in [face.face.path] + face.copies.map(\.face.path) where waiting.contains(path) { read.insert(path) }
        }
        downloadedToTurnOn.subtract(read)
        keepOn(faces)
        return Set(faces.map(\.face.path))
    }

    func linkedToApps() -> (String) -> Bool {
        let prefixes = data.folders.filter { $0.appName != nil || !$0.apps.isEmpty }.flatMap { FolderPath.prefixes(of: $0) }
        return { path in prefixes.contains { path.hasPrefix($0) } || WatchedFolder.detectAppName(forPath: path) != nil }
    }

    @ObservationIgnored private var measurementsDeferred = false

    func resumeFontMeasurements() {
        guard measurementsDeferred else { return }
        measurementsDeferred = false
        updateCoverage()
    }

    private func library(on volume: String) -> URL? {
        guard let root = data.fontLibrary?.url,
              SyncPlace.isOnVolume(volume, library: root.path, resolved: resolvedLibrary ?? root.path) else { return nil }
        return root
    }

    func renewLibraryWatchers(_ root: URL?) {
        folderWatcher.restartOnNextWatch()
        if let root, let syncWatcher {
            syncWatcher.restartOnNextWatch()
            watchSyncDirectory(root, resolvedPath: resolvedLibrary ?? root.path)
        }
        rescanQuietly()
    }

    private func refreshWatchers(on volume: String, mounted: Bool) {
        mountTasks.removeValue(forKey: volume)?.cancel()
        Reachability.mountsChanged(volume)
        DriveQuestion.forget(volume)
        if !mounted {
            volumeChanged(volume, mounted: false)
            // macOS says nothing of a font that is on through its copy when the original’s drive goes.
            if data.folders.contains(where: { ($0.path + "/").hasPrefix(volume + "/") }) { fontsChanged(.fontd(except: [])) }
            if syncOn, let root = library(on: volume) { sync.unmountedLibrary = root.path }
            return
        }
        askDrives()
        mountTasks[volume] = Task { [weak self] in
            let ready = await FolderWatcher.waitForMount(volume)
            guard !Task.isCancelled, let self else { return }
            defer { if !Task.isCancelled { self.mountTasks[volume] = nil } }
            guard ready else { return }
            Reachability.mountsChanged(volume)
            self.askDrives()
            let places = self.scanInput
            await Task.detached(priority: .userInitiated) { MappedFonts.learn(folders: places.folders.map(\.path), files: places.files) }.value
            guard !Task.isCancelled else { return }
            var pending = false
            if self.library(on: volume) == nil, !self.folderWatcher.watches(volume: volume) {
                let paths = self.officeAvailable ? await self.engine.replacementPaths() : []
                guard !Task.isCancelled else { return }
                pending = paths.contains { $0 == volume || $0.hasPrefix(volume + "/") }
                let library = self.data.fontLibrary?.path
                var candidates: Set<String> = pending ? [] : paths
                if let library { candidates.insert(library) }
                let matches = await self.folderWatcher.resolveMount(volume, paths: candidates)
                guard !Task.isCancelled else { return }
                if let library, self.data.fontLibrary?.path == library, let resolved = matches[library] {
                    self.resolvedLibrary = resolved
                }
                pending = pending || !paths.isDisjoint(with: matches.keys)
            }
            let root = self.library(on: volume)
            let watched = root != nil || self.folderWatcher.watches(volume: volume) || MappedFonts.holdsFonts(on: volume)
            self.volumeChanged(volume, mounted: true)
            if self.officeAvailable, watched || pending {
                self.enqueue { model in
                    if await model.engine.recoverReplacements() { model.rescanQuietly() }
                }
            }
            guard watched else { return }
            if root != nil {
                self.sync.unmountedLibrary = nil
                self.scannedShared = false
            }
            self.renewLibraryWatchers(root)
            if root != nil, self.syncOn { self.scheduleSync() }
        }
    }

    private func leave(_ volume: String) -> Bool {
        guard runningOperations == 0, runningScan == nil else { return false }
        MappedFonts.leave(volume)
        // macOS doesn't say when another app refused and the drive stays.
        leaving[volume]?.cancel()
        leaving[volume] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            self.leaving[volume] = nil
            MappedFonts.stay(volume)
            self.updateCoverage()
        }
        return true
    }

    private func volumeChanged(_ volume: String, mounted: Bool) {
        leaving.removeValue(forKey: volume)?.cancel()
        MappedFonts.stay(volume)
        var prefixes = folderWatcher.prefixes(on: volume)
        if let resolvedLibrary, resolvedLibrary.hasPrefix(volume + "/"), let root = data.fontLibrary?.path {
            prefixes.insert(root + "/")
        }
        let known = scanner.knownStamps().keys
        let paths = FontLoader.shared.paths(under: prefixes, including: known).union(MappedFonts.paths(known, on: volume))
        guard !paths.isEmpty else { return }
        coverage.forget(paths: paths)
        forgetPreviews(paths, redraw: mounted)
        if mounted { updateCoverage() }
    }

    private func forgetPreviews(_ paths: Set<String>, redraw: Bool? = nil) {
        FontLoader.shared.invalidate(paths: paths, redraw: redraw)
        forgetPageContents(paths)
    }

    private func forgetPageContents(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        pageContents.forget(paths: paths)
        pageFeatures.forget(paths: paths)
        FeatureSampleStore.shared.forget(paths: paths)
    }

    func retryPreviews() {
        let loader = FontLoader.shared
        guard !checkingPreviews, let root = sharedRoot, sync.unmountedLibrary == nil, !loader.failedPaths.isSubset(of: unreadFonts) else { return }
        checkingPreviews = true
        Task {
            defer { checkingPreviews = false }
            let paths = await loader.returnedFiles(in: root).intersection(loader.failedPaths)
            guard syncOn, sharedRoot == root, sync.unmountedLibrary == nil, !paths.isEmpty else { return }
            forgetPreviews(paths)
            updateCoverage()
        }
    }

    private func updateCoverage() {
        coverageTask?.cancel()
        measurementTask?.cancel()
        measurementRun &+= 1
        measurementProgress = nil
        coverageRun &+= 1
        let run = coverageRun
        let families = library.families
        let onlineOnly = Set(library.onlineOnlyFamilies.values.joined())
        let coverage = coverage
        let stamps = scanner.knownStamps()
        let throttle = OSAllocatedUnfairLock(initialState: ContinuousClock.Instant.now - .seconds(1))
        let report: @Sendable (Int, Int) -> Void = { [weak self] done, total in
            guard let self else { return }
            let send = done == total || throttle.withLock { last in
                let now = ContinuousClock.now
                guard now - last >= .milliseconds(100) else { return false }
                last = now
                return true
            }
            guard send else { return }
            Task { @MainActor in
                guard self.coverageRun == run else { return }
                self.coverageProgress = WorkProgress(done: done, total: total)
                if done == total || done % 200 == 0 { self.coverageRevision &+= 1 }
            }
        }
        let unavailable = unavailableForIndexing
        coverageTask = Task { [weak self] in
            await coverage.update(families, unavailable: unavailable, keepingPaths: onlineOnly, stamps: stamps, progress: report)
            guard !Task.isCancelled, let self else { return }
            self.coverageProgress = nil
            self.coverageRevision &+= 1
            self.characterSetLookup.reset()
            #if CICERO_MEASURE
            Measurements.record("coverage.done", ms: Measurements.sinceProcessStart, detail: "\(families.count) families")
            #endif
            self.updateMeasurements()
        }
    }

    private func updateMeasurements(from previous: [Family], to families: [Family]) {
        let measurements = measurements, run = measurementRun
        Task.detached(priority: .utility) { [weak self] in
            let isAligned = previous.count == families.count && zip(previous, families).allSatisfy { $0.id == $1.id }
            let changed = isAligned ? families.indices.filter { !previous[$0].isIdentical(to: families[$0]) } : Array(families.indices)
            let former = isAligned ? changed.map { previous[$0] } : previous
            guard measurements.measuredFaceIDs(of: former) != measurements.measuredFaceIDs(of: changed.map { families[$0] }) else { return }
            await MainActor.run {
                guard let self, self.measurementRun == run else { return }
                self.updateMeasurements()
            }
        }
    }

    private func updateMeasurements() {
        measurementTask?.cancel()
        measurementRun &+= 1
        let run = measurementRun
        let families = library.families
        let onlineOnly = Set(library.onlineOnlyFiles.values.joined())
        let measurements = measurements
        let stamps = scanner.knownStamps()
        measuredAtRefresh = 0
        let throttle = OSAllocatedUnfairLock(initialState: ContinuousClock.Instant.now - .seconds(1))
        let report: @Sendable (Int, Int) -> Void = { [weak self] done, total in
            guard let self else { return }
            let send = done == total || throttle.withLock { last in
                let now = ContinuousClock.now
                guard now - last >= .milliseconds(100) else { return false }
                last = now
                return true
            }
            guard send else { return }
            Task { @MainActor in
                guard self.measurementRun == run else { return }
                self.measurementProgress = WorkProgress(done: done, total: total)
                if done == total || done - self.measuredAtRefresh >= 200 {
                    self.measuredAtRefresh = done
                    self.measurementRevision &+= 1
                    self.refreshLetterGuesses()
                }
            }
        }
        let unavailable = unavailableForIndexing
        measurementTask = Task { [weak self] in
            await measurements.update(families, unavailable: unavailable, keepingPaths: onlineOnly, stamps: stamps, progress: report)
            guard !Task.isCancelled, let self else { return }
            self.measurementProgress = nil
            self.measurementRevision &+= 1
            self.refreshLetterGuesses()
            #if CICERO_MEASURE
            self.measuredLibraries += 1
            Measurements.record("measurements.done", ms: Measurements.sinceProcessStart, detail: "\(families.count) families")
            #endif
        }
    }

    func updateProblems() {
        problemsTask?.cancel()
        let library = library
        let data = data
        let locations = locations
        let syncing = libraryShared
        let versions = versions.paths
        problemsTask = Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                ProblemDetector.detect(in: library, data: data, locations: locations, syncing: syncing, versions: versions).filter { problem in
                    guard [.installedTwice, .sharedNames].contains(problem.kind) else { return true }
                    return !problem.files.contains { versions.contains($0.path) }
                }
            }.value
            guard !Task.isCancelled, let self, found != self.problems else { return }
            self.problems = found
        }
    }

    // MARK: Search

    var searchTokens: [SearchToken] { searchMatchAll ? SearchToken.tokens(in: searchRules) : [] }

    var searchStyleRules: [SearchToken] { searchMatchAll ? searchRules.compactMap(SearchToken.init(rule:)) : [] }

    func openSuggestedFamily(id: String, name: String) {
        lastTyped = name
        isOpeningSuggestion = true
        openFamilyID = id
        Task { @MainActor in
            self.isOpeningSuggestion = false
            self.searchText = name
        }
    }

    var hasSearch: Bool {
        !searchRules.isEmpty || !searchText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func clearSearch() {
        searchText = ""
        searchRules = []
        searchMatchAll = true
    }

    func addSearchPlace(_ item: SidebarItem, isExcluded: Bool) {
        guard let rule = data.smartRule(for: item, isExcluded: isExcluded),
              !searchRules.contains(where: { $0.field == rule.field && $0.comparison == rule.comparison && $0.value == rule.value }) else { return }
        let opposite = data.smartRule(for: item, isExcluded: !isExcluded)
        var rules = searchRules
        rules.removeAll { $0.field == opposite?.field && $0.comparison == opposite?.comparison && $0.value == opposite?.value }
        rules.append(rule)
        searchRules = rules
    }

    func addSuggestedPlace(_ item: SidebarItem, isExcluded: Bool, title: String) {
        let query = appliedSearch == lastTyped ? appliedQuery : SearchQuery(lastTyped)
        let remaining = if let match = query.placeSuggestion(for: title), match.isExcluded == isExcluded { match.remaining } else { "" }
        addSearchPlace(item, isExcluded: isExcluded)
        isAddingSearchToken = true
        DispatchQueue.main.async { self.isAddingSearchToken = false }
        lastTyped = remaining
        Task { @MainActor in self.searchText = remaining }
    }

    func removeSearchPlaces(where remove: (SidebarItem) -> Bool) {
        guard !store.isReadOnly else { return }
        let kept = SmartSet.removing(searchRules) { $0.sidebarItem.map(remove) ?? false }
        if kept != searchRules { searchRules = kept }
    }

    func renameSearchPlace(_ old: SidebarItem, to new: SidebarItem) {
        guard !store.isReadOnly, let value = data.smartRule(for: new, isExcluded: false)?.value,
              searchRules.contains(where: { $0.leaves.contains { $0.sidebarItem == old } }) else { return }
        for index in searchRules.indices {
            searchRules[index].updateLeaves { rule in
                if rule.sidebarItem == old { rule.value = value }
            }
        }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        guard !searchText.isEmpty else {
            if !appliedSearch.isEmpty { appliedQuery = SearchQuery("") }
            return
        }
        let currentLibrary = shownLibrary
        Task.detached(priority: .userInitiated) { currentLibrary.prepareSearch() }
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, self.appliedSearch != self.searchText else { return }
            #if CICERO_MEASURE
            self.searchApplies?()
            #endif
            self.appliedQuery = SearchQuery(self.searchText)
            let families = self.visibleFamilies
            let name = self.appliedQuery.text
            #if CICERO_MEASURE
            let exact = Measurements.begin("search.exactMatch")
            #endif
            if !name.isEmpty {
                let match: Family? = if let cached = self.loweredNameCache, cached.fingerprint == self.shownLibrary.fingerprint {
                    cached.map[name].flatMap { ids in families.first { ids.contains($0.id) } }
                } else {
                    families.first { $0.name.lowercased() == name }
                }
                if let match {
                    if self.selectedIDs != [match.id] { self.selectedBySearch = match.id }
                    self.jumpTargets = [match.id]
                }
            }
            #if CICERO_MEASURE
            exact.end(detail: "\(families.count) families")
            #endif
        }
    }

    private nonisolated static func buildLoweredNames(for library: Library) -> (fingerprint: Int, map: [String: [String]]) {
        var map: [String: [String]] = [:]
        map.reserveCapacity(library.families.count)
        for family in library.families {
            map[family.name.lowercased(), default: []].append(family.id)
        }
        return (library.fingerprint, map)
    }

    // MARK: Operations

    @discardableResult
    func enqueue(_ work: @escaping (AppModel) async -> Void) -> Bool {
        guard !store.isReadOnly else {
            showToast(store.readOnlyMessage)
            return false
        }
        let previous = operation
        runningOperations += 1
        queuedOperations += 1
        operation = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await work(self)
            self.queuedOperations -= 1
            self.endOperation()
        }
        return true
    }

    @ObservationIgnored private var conflictActions = Set<String>()
    private(set) var busyConflicts = Set<String>()

    func conflictAction(_ ids: Set<String>, waitForRefresh: Bool = false, perform: () -> Int?) {
        guard !ids.isEmpty, conflictActions.isDisjoint(with: ids) else { return }
        conflictActions.formUnion(ids)
        let previous = operation
        let start = scanCount
        let scan = perform()
        let work = operation == previous ? nil : operation
        let delay = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { busyConflicts.formUnion(ids) }
        }
        Task {
            await work?.value
            if let scan = scan ?? (waitForRefresh && scanCount > start ? scanCount : nil) {
                _ = await waitForScan(scan)
                await operation?.value
            }
            delay.cancel()
            conflictActions.subtract(ids)
            if !busyConflicts.isDisjoint(with: ids) { busyConflicts.subtract(ids) }
        }
    }

    private(set) var followingActiveOnly = false
    private(set) var isWorking = false

    func updateWorking() {
        let working = queuedOperations > 0 || commandRequests?.isAnswering == true
        if working != isWorking { isWorking = working }
        followingActiveOnly = activeChecks > 0 && activeChecks == queuedOperations && commandRequests?.isAnswering != true
    }

    var quitWaitMessage: String? {
        if let job { return job.waitMessage }
        return isWorking ? String(localized: "Cicero is still changing fonts. Try again when it’s done.") : nil
    }

    func finishWork(within limit: Duration) async -> Bool {
        commandRequests?.stop()
        let deadline = ContinuousClock.now + limit
        while isWorking || job != nil, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        guard isWorking || job != nil else { return true }
        commandRequests?.start()
        return false
    }

    @discardableResult
    func waitForScan(_ id: Int, timeout: Duration = .seconds(60)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while lastEndedScan < id, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return lastEndedScan >= id && !Task.isCancelled
    }

    func holdScans() {
        runningOperations += 1
    }

    func releaseScans() {
        endOperation()
    }

    private func endOperation() {
        runningOperations -= 1
        guard runningOperations == 0 else { return }
        let missedFontd = changeSeenBeforeScan.map { $0 == scanCount } ?? false
        changeSeenBeforeScan = nil
        if missedFontd {
            rescan()
        } else if let held = heldScope {
            rescan(held, check: true)
        }
    }

    // MARK: Expected positions

    private struct Expectation {
        var operation: Int
        var faces: [FaceID: SwitchPosition]
        var families: Set<String>
        var scan: Int?
        var undo: ActivationUndo?
    }

    func waitForUndo(_ operation: Int) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(180)
        while let undo = waitingUndo(operation) {
            if undo.ready(after: lastAppliedScan) { return true }
            guard lastEndedScan < undo.scan || runningScan != nil, ContinuousClock.now < deadline, !Task.isCancelled else { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    func waitingUndo(_ operation: Int) -> ActivationUndo? {
        expectations.first { $0.operation == operation }?.undo
    }

    func releaseUndo(_ operation: Int) {
        expectations.removeAll { $0.operation == operation }
        mergeExpectations()
    }

    @discardableResult
    func supersedeUndo(_ faces: [LibraryFace]) -> Bool {
        guard expectations.contains(where: { $0.undo != nil }) else { return false }
        let styles = Set(faces.map { SharedActivation.key($0.face) })
        var changed = false
        for index in expectations.indices {
            guard var undo = expectations[index].undo, undo.supersede(styles) else { continue }
            changed = true
            expectations[index].undo = undo
            expectations[index].faces = Dictionary(undo.faces.map { ($0.id, $0.position) }, uniquingKeysWith: { first, _ in first })
            expectations[index].families = Set(undo.faces.map(\.face.familyName))
        }
        if changed {
            expectations.removeAll { $0.undo?.faces.isEmpty == true }
            mergeExpectations()
        }
        return changed
    }

    func isExpected(_ face: LibraryFace) -> Bool {
        let current = applyingScan ?? lastEndedScan
        return expectations.last { ($0.scan.map { $0 > current } ?? true) && $0.faces[face.id] != nil }?.faces[face.id] == .on
    }

    func expect(_ faces: [LibraryFace], at position: SwitchPosition) -> Int {
        expect(faces) { _ in position }
    }

    func expect(_ faces: [LibraryFace], undo: ActivationUndo? = nil, at position: (LibraryFace) -> SwitchPosition) -> Int {
        operationCount += 1
        guard !store.isReadOnly else { return operationCount }
        supersedeUndo(faces)
        expectations.append(Expectation(
            operation: operationCount, faces: Dictionary(faces.map { ($0.id, position($0)) }) { a, _ in a },
            families: Set(faces.map(\.face.familyName)), undo: undo
        ))
        mergeExpectations()
        return operationCount
    }

    func expect(only faces: [LibraryFace], in operation: Int) {
        guard let index = expectations.firstIndex(where: { $0.operation == operation }) else { return }
        expectations[index].faces = Dictionary(faces.map { ($0.id, .on) }) { first, _ in first }
        expectations[index].families = Set(faces.map(\.face.familyName))
        mergeExpectations()
    }

    func settle(_ operation: Int, after id: Int) {
        for index in expectations.indices where expectations[index].operation == operation {
            expectations[index].scan = id
        }
    }

    private func dropExpectations(confirmedBy id: Int) {
        expectations.removeAll { ($0.scan ?? .max) <= id }
    }

    private func mergeExpectations() {
        var faces: [FaceID: SwitchPosition] = [:]
        var names = Set<String>()
        for expectation in expectations {
            faces.merge(expectation.faces) { _, new in new }
            names.formUnion(expectation.families)
        }
        if names != expectedFamilyIDs { expectedFamilyIDs = names }
        if faces != expectedFacePositions { expectedFacePositions = faces }
    }

    func isExpecting(_ family: Family) -> Bool {
        expectedFamilyIDs.contains(family.id)
    }

    func position(of family: Family, anyCopy: Bool) -> SwitchPosition {
        guard expectedFamilyIDs.contains(family.id) else { return family.position }
        return family.position(overriding: expectedFacePositions, anyCopy: anyCopy)
    }

    func position(of face: LibraryFace, anyCopy: Bool) -> SwitchPosition {
        if let own = expectedFacePositions[face.id] { return own }
        if anyCopy, let copy = face.copies.compactMap({ expectedFacePositions[$0.face.id] }).first(where: { $0 == .on }) {
            return copy
        }
        return face.position
    }

    // MARK: Toasts

    static let undoTime = Duration.seconds(6)

    static func readingTime(_ message: String) -> Duration {
        .seconds(min(Double(message.count) / 20, 15))
    }

    func reportActive(_ changes: [ActiveFont.Match], root: String, library: UUID) {
        if remoteLibrary != library || remoteRoot != root { remoteChanges.removeAll() }
        remoteRoot = root
        remoteLibrary = library
        for change in changes {
            if let old = remoteChanges[change.path], change.cancels(old) { remoteChanges[change.path] = nil }
            else { remoteChanges[change.path] = change }
        }
        showRemoteChanges()
    }

    private func showRemoteChanges() {
        guard NSApp.isActive, toastUndo == nil, !protectingToast, !checkingRemote, importing == nil,
              let id = remoteLibrary, let root = remoteRoot, !remoteChanges.isEmpty else { return }
        guard syncOn, sharedRoot == root, let service = sync.service else { remoteChanges.removeAll(); return }
        let changes = Array(remoteChanges.values)
        let records = data.records
        checkingRemote = true
        Task {
            let wishes = await service.undoable(changes, library: id, root: root, records: records, engine: engine)
            checkingRemote = false
            guard toastUndo == nil, remoteLibrary == id, remoteRoot == root, remoteChanges.count == changes.count,
                  changes.allSatisfy({ remoteChanges[$0.path]?.edits == $0.edits }), data.records == records,
                  NSApp.isActive, syncOn, sharedRoot == root, importing == nil else {
                showRemoteChanges()
                return
            }
            remoteChanges.removeAll()
            let valid = changes.filter { wishes[$0.path] != nil }
            presentRemote(valid.isEmpty ? changes : valid, library: id, root: root, canUndo: !valid.isEmpty)
        }
    }

    private func presentRemote(_ changes: [ActiveFont.Match], library: UUID, root: String, canUndo: Bool) {
        let messages = [true, false].compactMap { on -> String? in
            let items = changes.filter { ($0.action == .turnOn) == on }
            guard !items.isEmpty else { return nil }
            let sender = activeSender(items.flatMap(\.edits))
            let name = items[0].faces[0].face.familyName
            if items.count == 1 { return on ? String(localized: "\(name) turned on from \(sender).") : String(localized: "\(name) turned off from \(sender).") }
            return on ? String(localized: "\(items.count.plain) fonts turned on from \(sender).") : String(localized: "\(items.count.plain) fonts turned off from \(sender).")
        }
        let message = messages.joined(separator: " ")
        guard canUndo else { return presentToast(message, remote: true, undo: nil) }
        presentToast(message, remote: true) { [weak self] in
            self?.enqueue { model in
                let changed = String(localized: "The font changed since then.")
                guard model.syncOn, model.sharedRoot == root, let service = model.sync.service else { return model.showToast(changed) }
                let records = model.data.records
                let kept = Set(model.stillKept(changes.flatMap(\.faces)).map(\.face.path))
                let wishes = await service.undoable(changes, library: library, root: root, records: records, engine: model.engine).filter { !$0.value.wantOn || kept.contains($0.key) }
                guard !wishes.isEmpty, model.data.records == records, model.syncOn, model.sharedRoot == root else { return model.showToast(changed) }
                let faces = changes.filter { wishes[$0.path] != nil }.flatMap(\.faces)
                if let result = await model.applyWanted(wishes, intent: model.activeIntent?.including(faces)) {
                    if !result.result.message.isEmpty { model.showToast(result.result.message) }
                    model.rescanQuietly()
                }
            }
        }
    }

    func showToast(_ message: String, undo: (() -> Void)? = nil) {
        let message = message.withFullStop
        if protectingToast || importing != nil {
            if undo != nil || !heldToasts.contains(where: { $0.message == message && $0.undo == nil }) { heldToasts.append((message, undo)) }
            return
        }
        presentToast(message, remote: false, undo: undo)
    }

    private func presentToast(_ message: String, remote: Bool, undo: (() -> Void)?) {
        protectingToast = remote
        toast = message
        toastUndo = undo.map(ToastUndo.init)
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            let reading = Self.readingTime(message)
            if remote {
                let protectedTime = max(Duration.seconds(3), reading)
                try? await Task.sleep(for: protectedTime)
                guard !Task.isCancelled, let self else { return }
                self.protectingToast = false
                if protectedTime < Self.undoTime, self.heldToasts.isEmpty && (self.remoteChanges.isEmpty || !NSApp.isActive) {
                    try? await Task.sleep(for: Self.undoTime - protectedTime)
                }
            } else {
                try? await Task.sleep(for: max(undo == nil ? .seconds(3) : Self.undoTime, reading))
            }
            guard !Task.isCancelled, let self else { return }
            self.toast = nil
            self.toastUndo = nil
            self.showHeldToast()
        }
    }

    private func showHeldToast() {
        guard importing == nil, toast == nil else { return }
        if NSApp.isActive, !remoteChanges.isEmpty { return showRemoteChanges() }
        guard !heldToasts.isEmpty else { return }
        let held = heldToasts.removeFirst()
        showToast(held.message, undo: held.undo)
    }

    func undoToast(_ selected: ToastUndo? = nil) {
        if let selected, selected !== toastUndo { return selected() }
        let undo = toastUndo
        protectingToast = false
        toastTask?.cancel()
        toast = nil
        toastUndo = nil
        undo?()
        showHeldToast()
    }

    // MARK: Groups

    private func keepListSettings() {
        if listsSystemFonts != data.showSystemFonts { listsSystemFonts = data.showSystemFonts }
        if listsCreativeCloudFonts != data.showCreativeCloudFonts { listsCreativeCloudFonts = data.showCreativeCloudFonts }
    }

    nonisolated static func computeTagDots(for data: UserData) -> [String: [TagDot]] {
        guard !data.familyTags.isEmpty else { return [:] }
        var dots: [String: [TagDot]] = [:]
        dots.reserveCapacity(data.familyTags.count)
        let order = data.orderedTags
        var rank: [String: Int] = [:]
        rank.reserveCapacity(order.count)
        for (index, tag) in order.enumerated() { rank[tag] = index }
        var dotByTag: [String: TagDot] = [:]
        dotByTag.reserveCapacity(order.count)
        for tag in order { dotByTag[tag] = TagDot(color: data.tagColors[tag]) }
        for (family, names) in data.familyTags where !names.isEmpty {
            if names.count == 1, let only = names.first {
                if let dot = dotByTag[only] { dots[family] = [dot] }
            } else {
                let ordered = names.filter { rank[$0] != nil }.sorted { rank[$0]! < rank[$1]! }
                if !ordered.isEmpty { dots[family] = ordered.map { dotByTag[$0]! } }
            }
        }
        return dots
    }

    private func refreshTagDots() {
        let dots = Self.computeTagDots(for: data)
        guard dots != tagDots else { return }
        tagDots = dots
        fontRowsRevision &+= 1
    }

    private func guessClassifications() {
        guard guessesClassifications, ClassificationGuesser.availability == .available else { return }
        let open = library.families.filter { $0.classification == .unclassified && !$0.mixesSerifAndSans }
        guesser.guess(open) { [weak self] in self?.guessesChanged() }
    }

    private func guessesChanged() {
        classificationGuesses = guesser.guesses
        guessRevision &+= 1
        refreshGroups()
    }

    func warnAboutDamagedFile() {
        guard let file = store.keptDamagedFile else { return }
        let readOnly = store.isReadOnly
        Task {
            while NSApp.modalWindow != nil { try? await Task.sleep(for: .seconds(1)) }
            // Not from the task itself: a modal alert there holds up all other work on the main actor until it closes.
            RunLoop.main.perform { MainActor.assumeIsolated { Self.showDamagedFile(file, readOnly: readOnly) } }
        }
    }

    private static func showDamagedFile(_ file: URL, readOnly: Bool) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Couldn’t Read Your Library")
        alert.informativeText = readOnly
            ? String(localized: "The file with your folders, tags and settings is damaged. Cicero opened it without changing anything. Quit Cicero, then put back a backup of the file.")
            : String(localized: "The file with your folders, tags and settings is damaged, so Cicero started without them. It kept the damaged file as “\(file.lastPathComponent)”. If you have a backup, choose File → Restore Library.")
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Reveal in Finder"))
        NSApp.bringForward()
        if alert.runModal() == .alertSecondButtonReturn {
            let original = file.deletingLastPathComponent().appendingPathComponent("user-data.json")
            NSWorkspace.shared.activateFileViewerSelecting([readOnly ? original : file])
        }
    }

    func ask(overActivationSheets: Bool = false, next: Bool = false, _ show: @escaping (AppModel) -> Void) {
        guard isAsking(overActivationSheets: overActivationSheets) else { return show(self) }
        pendingPrompts.insert((overActivationSheets, show), at: next ? 0 : pendingPrompts.endIndex)
        watchPrompts()
    }

    func ask(about plan: TrashPlan) {
        var plan = plan
        plan.drives = TrashDrives()
        Reachability.forgetMounts()
        guard Reachability.hasNetworkVolume else { return ask { [plan] in $0.trashPlan = plan } }
        guard checkingTrash.insert(plan.paths).inserted else { return }
        Task { [plan] in
            var plan = plan
            plan.drives = await TrashDrives.check(plan.paths)
            checkingTrash.remove(plan.paths)
            ask { [plan] in $0.trashPlan = plan }
        }
    }

    func trashDrives(of paths: [String], wait: Duration = .seconds(2)) async -> TrashDrives {
        Reachability.forgetMounts()
        return Reachability.hasNetworkVolume ? await TrashDrives.check(paths, wait: wait) : TrashDrives()
    }

    private func watchPrompts() {
        guard !watchingPrompts, !pendingPrompts.isEmpty else { return }
        watchingPrompts = true
        withObservationTracking {
            _ = isAsking(overActivationSheets: false)
            _ = isAsking(overActivationSheets: true)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.watchingPrompts = false
                self.drainPrompts()
            }
        }
    }

    private func drainPrompts() {
        while let index = pendingPrompts.firstIndex(where: { !isAsking(overActivationSheets: $0.overActivationSheets) }) {
            let next = pendingPrompts.remove(at: index)
            next.show(self)
        }
        if !pendingPrompts.isEmpty { watchPrompts() }
    }

    var isShowingPrompt: Bool { isAsking(overActivationSheets: false) }

    private func isAsking(overActivationSheets: Bool) -> Bool {
        let hosts = overActivationSheets ? false : installPrompt != nil || documentFonts != nil
        return hosts || manyActivationPrompt != nil || copySwitchPrompt != nil || locationSwitchPrompt != nil || duplicatePrompt != nil
            || replacementFailure != nil || replacePrompt != nil || openAppsReplacePrompt != nil || trashPlan != nil || textPrompt != nil || newTagRequest != nil
            || editingSmartSet != nil || editingApps != nil || editingCharacterSet != nil || !deletingCharacterSets.isEmpty
            || isClearingCaches || importing != nil || showsGuessingQuestion || showsBackupSheet
            || restorePrompt != nil
    }

    func startJob(_ new: LibraryJob) -> Bool {
        guard !store.isReadOnly else {
            showToast(store.readOnlyMessage)
            return false
        }
        if let job {
            showToast(job.waitMessage)
            return false
        }
        job = new
        return true
    }

    func endJob(_ ended: LibraryJob) {
        if job == ended { job = nil }
    }

    func answerGuessing(_ guesses: Bool) {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Self.asksAboutGuessingKey)
        defaults.set(guesses, forKey: Self.guessesClassificationsKey)
        showsGuessingQuestion = false
        asksAboutGuessing = false
        guessesClassifications = guesses
    }

    private func refreshLetterGuesses() {
        guard guessesClassifications else { return }
        guard letterGuessTask == nil else {
            letterGuessesPending = true
            return
        }
        letterGuessesPending = false
        let families = library.families
        let measurements = measurements
        letterGuessTask = Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                ClassificationGuesses.letters(of: families, measurements: measurements)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.letterGuessTask = nil
            if self.guessesClassifications, found != self.letterGuesses {
                self.letterGuesses = found
                self.guessRevision &+= 1
                self.refreshGroups()
            }
            if self.letterGuessesPending { self.refreshLetterGuesses() }
        }
    }

    private func hasSameGroups(_ old: Library, _ new: Library) -> Bool {
        let added = WatchedFolder.addedFilesID
        guard (old.onlineOnlyFiles[added] == nil) == (new.onlineOnlyFiles[added] == nil) else { return false }
        return old.families.elementsEqual(new.families) { a, b in
            a.isIdentical(to: b) || a.id == b.id && a.folderIDs == b.folderIDs && a.manufacturer == b.manufacturer
                && a.classification == b.classification && a.mixesSerifAndSans == b.mixesSerifAndSans && data.lists(a) == data.lists(b)
        }
    }

    nonisolated static func computeGroups(
        for library: Library, data: UserData,
        guess: @Sendable @escaping (Family) -> (classification: Classification, source: ClassificationGuessSource)?
    ) -> ScannedGroups {
        var names = Set<String>()
        var classifications = Set<String>()
        var ownFolders = Set<UUID>()
        let foundryName = data.foundryNamer()
        let classificationName = data.classificationNamer { guess($0)?.classification }
        for family in library.families {
            if family.folderIDs.contains(WatchedFolder.adobeAppsID) { ownFolders.insert(WatchedFolder.adobeAppsID) }
            if data.showCreativeCloudFonts, family.folderIDs.contains(WatchedFolder.adobeFontsID) { ownFolders.insert(WatchedFolder.adobeFontsID) }
            if family.folderIDs.contains(WatchedFolder.addedFilesID) { ownFolders.insert(WatchedFolder.addedFilesID) }
            guard data.lists(family) else { continue }
            if let name = foundryName(family) { names.insert(name) }
            classifications.insert(classificationName(family))
        }
        if library.onlineOnlyFiles[WatchedFolder.addedFilesID] != nil { ownFolders.insert(WatchedFolder.addedFilesID) }
        let sorted = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let builtIn = Classification.allCases.filter { $0 != .unclassified }.map(data.name(of:)).filter(classifications.contains)
        let present = builtIn + data.classifications + [data.name(of: .unclassified)].filter(classifications.contains)
        return ScannedGroups(ownFolders: ownFolders, foundries: sorted, classifications: present)
    }

    private func applyGroups(_ groups: ScannedGroups) {
        if groups.foundries != foundryNames { foundryNames = groups.foundries }
        if groups.classifications != presentClassifications { presentClassifications = groups.classifications }
        if groups.ownFolders != ownFoldersWithFonts {
            let emptied = ownFoldersWithFonts.subtracting(groups.ownFolders)
            ownFoldersWithFonts = groups.ownFolders
            deselect { if case .folder(let id) = $0 { emptied.contains(id) } else { false } }
        }
        if groups != savedGroups {
            savedGroups = groups
            UserDefaults.standard.set(try? JSONEncoder().encode(groups), forKey: ScannedGroups.defaultsKey)
        }
    }

    private func refreshGroups() {
        guard hasScanned else { return }
        applyGroups(Self.computeGroups(for: library, data: data, guess: classificationGuess()))
    }

    private func restoreGroups() {
        guard let saved = UserDefaults.standard.data(forKey: ScannedGroups.defaultsKey),
              let groups = try? JSONDecoder().decode(ScannedGroups.self, from: saved) else { return }
        savedGroups = groups
        ownFoldersWithFonts = groups.ownFolders
        foundryNames = groups.foundries
        presentClassifications = groups.classifications
    }
}

struct ScannedGroups: Codable, Equatable, Sendable {
    static let defaultsKey = "sidebar.scannedGroups"
    var ownFolders: Set<UUID>
    var foundries: [String]
    var classifications: [String]
}

enum LibraryJob: Equatable {
    case importing, restoring, backingUp, clearingCaches, movingFonts

    var waitMessage: String {
        switch self {
        case .importing: String(localized: "Wait for the import to finish first")
        case .restoring: String(localized: "Wait for the restore to finish first")
        case .backingUp: String(localized: "Wait for the backup to finish first")
        case .movingFonts: String(localized: "Wait for Cicero to finish moving fonts")
        case .clearingCaches: String(localized: "Wait for the font caches to be cleared first")
        }
    }
}

struct OfficeWork: Equatable {
    var folder: UUID?
    var removing = false
    var progress: WorkProgress?
}

struct WorkProgress: Equatable {
    var done: Int
    var total: Int
}

struct DownloadScope: Hashable {
    var folder: UUID
    var relativePath: String? = nil

    func contains(_ other: DownloadScope) -> Bool {
        guard folder == other.folder else { return false }
        guard let relativePath else { return true }
        guard let inner = other.relativePath else { return false }
        return inner == relativePath || inner.hasPrefix(relativePath + "/")
    }
}

enum DownloadedFiles {
    case fontFiles, files, backups
}

enum DownloadReason {
    case turnOn, add, replace, checkAdded, backUp, export, restore, readFonts, importing, move, copy, trash, useWithApps

    func question(one: Bool, size: String) -> String {
        if one {
            return switch self {
            case .turnOn: String(localized: "It’s online only, so it isn’t on this Mac. To turn it on, Cicero downloads \(size).")
            case .add: String(localized: "It’s online only, so it isn’t on this Mac. To add it, Cicero downloads \(size).")
            case .replace: String(localized: "It’s online only, so it isn’t on this Mac. To replace fonts with it, Cicero downloads \(size).")
            case .checkAdded: String(localized: "It’s online only, so it isn’t on this Mac. To check it against the fonts you add, Cicero downloads \(size).")
            case .backUp: String(localized: "It’s online only, so it isn’t on this Mac. To back it up, Cicero downloads \(size).")
            case .export: String(localized: "It’s online only, so it isn’t on this Mac. To export it, Cicero downloads \(size).")
            case .restore: String(localized: "It’s online only, so it isn’t on this Mac. To restore it, Cicero downloads \(size).")
            case .readFonts: String(localized: "It’s online only, so it isn’t on this Mac. To read its fonts, Cicero downloads \(size).")
            case .importing: String(localized: "It’s online only, so it isn’t on this Mac. To import it, Cicero downloads \(size).")
            case .move: String(localized: "It’s online only, so it isn’t on this Mac. To move it with Cicero’s Library, Cicero downloads \(size).")
            case .copy: String(localized: "It’s online only, so it isn’t on this Mac. To copy it, Cicero downloads \(size).")
            case .trash: String(localized: "Before moving it to the Trash, Cicero downloads \(size).")
            case .useWithApps: String(localized: "It’s online only, so it isn’t on this Mac. So the apps can use it, Cicero downloads \(size).")
            }
        }
        return switch self {
        case .turnOn: String(localized: "They’re online only, so they aren’t on this Mac. To turn them on, Cicero downloads \(size).")
        case .add: String(localized: "They’re online only, so they aren’t on this Mac. To add them, Cicero downloads \(size).")
        case .replace: String(localized: "They’re online only, so they aren’t on this Mac. To replace fonts with them, Cicero downloads \(size).")
        case .checkAdded: String(localized: "They’re online only, so they aren’t on this Mac. To check them against the fonts you add, Cicero downloads \(size).")
        case .backUp: String(localized: "They’re online only, so they aren’t on this Mac. To back them up, Cicero downloads \(size).")
        case .export: String(localized: "They’re online only, so they aren’t on this Mac. To export them, Cicero downloads \(size).")
        case .restore: String(localized: "They’re online only, so they aren’t on this Mac. To restore them, Cicero downloads \(size).")
        case .readFonts: String(localized: "They’re online only, so they aren’t on this Mac. To read their fonts, Cicero downloads \(size).")
        case .importing: String(localized: "They’re online only, so they aren’t on this Mac. To import them, Cicero downloads \(size).")
        case .move: String(localized: "They’re online only, so they aren’t on this Mac. To move them with Cicero’s Library, Cicero downloads \(size).")
        case .copy: String(localized: "They’re online only, so they aren’t on this Mac. To copy them, Cicero downloads \(size).")
        case .trash: String(localized: "Before moving them to the Trash, Cicero downloads \(size).")
        case .useWithApps: String(localized: "They’re online only, so they aren’t on this Mac. So the apps can use them, Cicero downloads \(size).")
        }
    }

    var button: String {
        switch self {
        case .turnOn: String(localized: "Download and Turn On")
        case .add: String(localized: "Download and Add")
        case .replace: String(localized: "Download and Replace")
        case .checkAdded: String(localized: "Download and Check")
        case .backUp: String(localized: "Download and Back Up")
        case .export: String(localized: "Download and Export")
        case .restore: String(localized: "Download and Restore")
        case .readFonts: String(localized: "Download and Open")
        case .importing: String(localized: "Download and Import")
        case .move: String(localized: "Download and Move")
        case .copy: String(localized: "Download and Copy")
        case .trash: String(localized: "Download and Move to Trash")
        case .useWithApps: String(localized: "Download")
        }
    }
}

struct FeatureFlash: Equatable {
    let family: String
    let former: [FeatureSetting]
    let id = UUID()
}

struct AdjustedAxes: Equatable {
    let face: FaceID
    var values: [String: Double]
}

struct InstallPrompt: Identifiable {
    let destination: InstallDestination
    let id = UUID()
    var files: [String]
    var offersMove: Bool
    var location: DropLocation?
    var add: (AppModel, InstallMethod) -> Void
}

struct DropLocation: Equatable {
    var id: UUID
    var name: String
    var folder: URL
    var isActive: Bool
    var app: String?
}

struct CopySwitchRequest: Identifiable {
    let libraryRoot: String?
    let id = UUID()
    var source: String
    var plan: CopySwitchPlan
}

struct LocationSwitchRequest: Identifiable {
    let libraryRoot: String?
    let id = UUID()
    var source: String
    var plan: LocationSwitchPlan
}

struct OpenAppsReplacePrompt: Identifiable {
    let id = UUID()
    var apps: [String]
    var replace: (AppModel) -> Void
}

struct InstallDestination: Equatable {
    let intoLibrary: Bool
    let syncOn: Bool
    let path: String
}

struct DuplicatePrompt: Identifiable {
    let destination: InstallDestination
    let libraryRoot: String?
    let id = UUID()
    var paths: [String]
    var duplicates: [AddedDuplicate]
    var handling: DuplicateHandling = .ask
    var method: InstallMethod?
    var location: DropLocation?
    var then: (AppModel, Set<String>, AddNote) -> Void
    var sharedRoot: String?
    var drives = TrashDrives()

    func replaced(_ choices: [String: DuplicateChoice]) -> Set<String> {
        Set(duplicates.filter { $0.canReplace && choices[$0.id] == .replace }.flatMap(\.replacements).map(\.old))
    }
}

struct NewTagRequest: Identifiable {
    let id = UUID()
    var families: [Family]
    var color: TagColor?
}

struct TextPrompt: Identifiable {
    let id = UUID()
    var title: String
    var initialText: String
    var confirmTitle: String
    var action: (String) -> Void
}

enum ScanScope: Equatable {
    case everything
    case files(Set<String>)
    case fontd(except: Set<String>)

    #if CICERO_MEASURE
    static let walkEvery = ProcessInfo.processInfo.environment["CICERO_MEASURE_WALK_EVERY"].flatMap(TimeInterval.init) ?? 10 * 60
    #else
    static let walkEvery: TimeInterval = 10 * 60
    #endif

    var walksFolders: Bool { !isFilesOnly }
    var walksAll: Bool { self == .everything }
    var isFilesOnly: Bool { if case .files = self { true } else { false } }

    func adding(_ other: ScanScope) -> ScanScope {
        switch (self, other) {
        case (.everything, _), (_, .everything): .everything
        case let (.files(a), .files(b)): .files(a.union(b))
        case let (.fontd(a), .fontd(b)): .fontd(except: a.union(b))
        case let (.fontd(a), .files(b)), let (.files(b), .fontd(a)): .fontd(except: a.union(b))
        }
    }
}

nonisolated final class SavedLibraryRead: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private var library: Library?

    init(_ read: @escaping @Sendable () -> Library?) {
        DispatchQueue.global(qos: .userInteractive).async { [self] in
            library = read()
            done.signal()
        }
    }

    func wait() -> Library? {
        done.wait()
        done.signal()
        return library
    }

    func finished() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                _ = wait()
                continuation.resume()
            }
        }
    }
}

extension String {
    var withFullStop: String { isEmpty || ".!?…".contains(last!) ? self : self + "." }
}
