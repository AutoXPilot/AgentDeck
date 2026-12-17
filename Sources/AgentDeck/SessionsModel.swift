import AgentDeckCore
import AppKit
import Combine
import Darwin
import Foundation
import UserNotifications

@MainActor
final class SessionsModel: ObservableObject {
    @Published private(set) var sessions: [SessionSnapshot] = []
    /// Menu-bar badge: blocked sessions only (waiting/error).
    @Published private(set) var alertCount = 0
    /// Finished-but-unacknowledged; shown muted, never in the badge.
    @Published private(set) var doneCount = 0
    @Published private(set) var mostUrgent: SessionState?
    /// Hook health per provider as the footer shows it: installed, missing,
    /// blocked by the organization's Claude policy, or not applicable (the
    /// tool isn't on this Mac).
    @Published private(set) var hookStatus: [Provider: HookStatus] =
        Dictionary(uniqueKeysWithValues: Provider.allCases.map { ($0, .missing) })
    @Published private(set) var claudePolicy = ClaudePolicy.none
    /// iTerm2 is installed, not merely running. Restore opens tabs in it;
    /// without it there's nowhere to open them.
    @Published private(set) var iTermInstalled = true

    /// Anything the Install button would actually fix.
    var hooksNeedInstalling: Bool {
        !helperInstalled || hookStatus.values.contains(.missing)
    }
    @Published private(set) var helperInstalled = false
    /// A message counts as seen only at an open that happens after it was
    /// set. Restore reports while the popover is closed — progress, the
    /// result, the 30-second confirmation — and each of those was being
    /// cleared on the next open because an *earlier* message had been
    /// shown at the open before.
    @Published private(set) var installMessage: String? {
        didSet { if installMessage != oldValue { noteMessageChanged() } }
    }
    @Published private(set) var isInstalling = false
    /// iTerm session GUID → tab title. Kept across opens so rows don't
    /// re-label under the cursor a second after the popover appears.
    @Published private(set) var terminalTitles: [String: String] = [:]
    /// "ttys018" → iTerm session GUID, from the same fetch as the titles.
    private var paneByTTY: [String: String] = [:]
    /// iTerm session GUID → its window key and tab, from the same fetch:
    /// what a workspace entry records so a restore can rebuild windows.
    private var placeByGUID: [String: (window: String, tab: Int)] = [:]
    /// The iTerm run the pane maps above came from.
    private var iTermRun: ITermRun?
    private var listingSchedule = ListingSchedule()
    private var agyPromptWatch = AgyPromptWatch()
    /// The pane listing last applied (merged, if partial).
    private var lastListing: ITermFocus.SessionList?
    /// Codex session id → name set via its `/rename`.
    @Published private(set) var codexNames: [String: String] = [:]
    /// agy conversation titles, for the row and the agy tab's name in iTerm
    /// only: see `AntigravityState.conversationTitles`.
    @Published private(set) var agyTitles: [String: String] = [:]
    private var agyTabNames = AgyTabNames()
    private var isNamingAgyTabs = false
    @Published private(set) var codexThreads: [String: CodexThread] = [:]
    /// thread id → the client that started it (`codex-tui`, `Codex Desktop`).
    private var codexOriginators: [String: String] = [:]
    /// Terminals running a Codex CLI, refreshed with the pane titles.
    private var codexCLITTYs: Set<String> = []
    private var appServerPidCache: [pid_t: Bool] = [:]
    /// Codex threads stuck on a prompt no hook reports, by row key → since.
    private var codexStalls: [String: Date] = [:]
    /// Codex session keys whose rollout the shared daemon holds open,
    /// refreshed with the stall check.
    private var codexDaemonLive: Set<String> = []
    /// nil until first looked for
    private var codexDaemonPids: [pid_t]?
    private var codexStallGeneration = 0
    /// Claude session id → model from its transcript's last assistant turn.
    @Published private(set) var claudeModels: [String: String] = [:]
    /// Claude session id → how it was launched ("bg" = daemonized
    /// background session, which has no window to focus).
    @Published private(set) var claudeSessionKinds: [String: String] = [:]
    /// Claude session id → what launched it ("cli", "claude-desktop"),
    /// from the same transcript record. Absent means unknown.
    @Published private(set) var claudeEntrypoints: [String: String] = [:]
    /// Why a session is blocked, once we know: "permission prompt", …
    @Published private(set) var waitingReasons: [String: String] = [:]
    /// Subscription usage per provider: Codex from its rollout logs,
    /// Claude and agy from the files their status line tees write.
    @Published private(set) var usage: [Provider: ProviderUsage] = [:]
    /// Other accounts' last figures (Claude), for the tooltip.
    @Published private(set) var otherAccountUsage: [Provider: [ProviderUsage]] = [:]
    /// Row key of a background job → the window it moved out of.
    private(set) var parkedWindows: [String: ParkedWindow] = [:]
    /// Remembered sessions that continued under another id.
    private var claudeContinuations = ClaudeContinuations()
    private var isLoadingContinuations = false
    /// The latest entries asked for while a load was running.
    private var queuedContinuationEntries: [WorkspaceEntry]?
    /// What the last restore launched: a continued session runs under a
    /// new id no offer knows, and the pending list still needs its label.
    private var launchedRestoreEntries: [WorkspaceEntry] = []
    /// Whether each status line tee (Claude, agy) is installed.
    @Published private(set) var teeStatus: [Provider: StatusLineTee.Status] = [:]
    /// Whether each installed tee has run and passed figures since setup.
    @Published private(set) var teeActivity: [Provider: StatusLineTee.Activity] = [:]
    /// The render harness draws fixture usage with no tees installed.
    private var usageFromFixture = false

    /// The saved record for `provider` if it gets a line (see
    /// `UsageFormat.shows`).
    func visibleUsage(_ provider: Provider, now: Date) -> ProviderUsage? {
        guard let record = usage[provider] else { return nil }
        if usageFromFixture { return record }
        return UsageFormat.shows(record, tee: teeStatus[provider],
                                 activity: teeActivity[provider], now: now) ? record : nil
    }
    /// Last pane-focus failure, surfaced in the footer instead of a log file.
    @Published private(set) var focusProblem: String? {
        didSet { if focusProblem != oldValue { noteMessageChanged() } }
    }
    @Published private(set) var iTermRunning = false
    @Published var filterText = ""
    /// Providers whose rows the list leaves out (the header chips). A view
    /// preference, so remembered; the badge and notifications ignore it.
    @Published private(set) var hiddenProviders: Set<Provider> = []
    /// Bumped on every popover open; the view watches it to reset transient
    /// state (keyboard selection) that must not survive across opens.
    @Published private(set) var openGeneration = 0

    var onChange: (() -> Void)?
    var onRequestClose: (() -> Void)?

    // Workspaces: what to bring back after a reboot or an iTerm restart.
    @Published private(set) var restoreOffers: [RestoreOffer] = []
    @Published private(set) var bannerOffer: RestoreOffer?
    @Published private(set) var namedWorkspaces: [NamedWorkspace] = []
    @Published private(set) var isRestoring = false
    /// Sessions a restore skipped because their folder is gone, each
    /// offered a "Locate…" so the rest of the recovery can be finished
    /// from here rather than by hand.
    @Published private(set) var missingFolders: [MissingFolder] = []
    /// Bumped per restore, so a slower, older restore's messages can't
    /// overwrite a newer one's.
    private var restoreGeneration = 0
    /// The last workspace-record failure logged, so a persistent one is
    /// logged once rather than on every reload.
    private var lastWorkspaceRecordError: String?
    /// Reservations (see `WorkspaceStore.reserve`) whose sessions aren't
    /// running: launched, or possibly launched, and not yet seen. Shown in
    /// the footer with a Clear, since nothing expires them on its own.
    @Published private(set) var pendingRestores: [String] = []
    private let workspaceStore = WorkspaceStore()
    private let bootID = WorkspaceStore.currentBootID()
    private static let dismissedRestoreOfferKey = "dismissedRestoreOfferBoot"

    private let store = SnapshotStore()
    private var acks: [String: Date] = [:]
    private var dirWatcher: DispatchSourceFileSystemObject?
    private var sweepTimer: Timer?
    private var claudeRegistry: [Int32: ClaudeSessionRegistry.Entry] = [:]
    /// Live sessions by session id — the discovery source that makes rows
    /// appear for sessions the hooks never saw.
    private(set) var claudeLiveSessions: [String: ClaudeSessionRegistry.Entry] = [:]
    /// Session ids only a headless run (`claude -p`) has live: running, but
    /// given no row (see `HeadlessRun`).
    private var claudeHeadlessOnly: Set<String> = []
    /// agy's presence locks and their holders, from this reload.
    private var agyPresence = AgyPresence.unknown
    /// agy row key → the lock holder the pipeline gave it.
    private var adoptedAgyPids: [String: Int32] = [:]
    /// Running agy processes. Walking every process is the costly part, so
    /// it's redone on the sweep, or when a held conversation has no holder
    /// (an agy started since) and that set hasn't already been looked for.
    private var agyPids: [pid_t]?
    private var agyHolderMisses: Set<String> = []
    /// Antigravity conversations whose presence lock a running agy holds.
    private(set) var antigravityPresence: [AntigravityState.Presence] = []
    var presenceLiveKeys: Set<String> {
        Set(antigravityPresence.map { SessionKey.make(.antigravity, $0.conversationId) })
    }
    private var waitingTracker = WaitingTracker()
    private var didSeedWaitingBacklog = false
    private static let waitingMemoryKey = "waitingTrackerMemory"
    private var lastSavedWaitingMemory: WaitingTracker.Memory?
    /// Set once the first discovery-era launch has quieted the backlog it
    /// surfaced. Persisted, so later relaunches don't quiet it again — which
    /// kept a session blocked at startup silent for as long as AgentDeck
    /// kept being restarted.
    private static let discoveryBacklogSeededKey = "discoveryBacklogSeeded"
    private var notificationsAuthorized = false
    /// Render harness: observe only, never delete/sweep/notify — a second
    /// instance must not race the live app over shared files.
    private var readOnly = false

    /// While the popover is visible, row ORDER is frozen so live events and
    /// ack-clicks don't reshuffle rows under the cursor; states and times
    /// still update in place. A fresh sort happens on every popover open.
    private var popoverVisible = false
    private var frozenOrder: [String]?
    private var pendingFocus: (() -> Void)?

    private static let acksDefaultsKey = "acknowledgments"
    private static let hiddenProvidersKey = "hiddenProviders"
    private static let waitAlertMinutesKey = "waitAlertMinutes"

    /// Minutes a session may sit blocked before we interrupt the user.
    /// 0 disables notifications entirely.
    var waitAlertMinutes: Int {
        get {
            let stored = UserDefaults.standard.object(forKey: Self.waitAlertMinutesKey) as? Int
            return stored ?? 5
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.waitAlertMinutesKey) }
    }

    static var helperURL: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AgentDeck/bin/agentdeck-hook")
    }

    static var bundledHelperURL: URL? {
        Bundle.main.executableURL?
            .deletingLastPathComponent()
            .appendingPathComponent("agentdeck-hook")
    }

    /// `forRendering` = the offscreen --render-popover harness: read
    /// everything, mutate NOTHING. Without this the harness (running from
    /// .build/debug) synced the DEBUG helper over the production one and
    /// fought the live app instance for the file.
    func start(forRendering: Bool = false) {
        loadAcks()
        hiddenProviders = SessionFilter.decode(
            Self.appDefaults.object(forKey: Self.hiddenProvidersKey))
        if forRendering {
            readOnly = true
            // `codex,antigravity`: render a hidden state without changing
            // the live app's preference
            if let hidden = ProcessInfo.processInfo.environment["AGENTDECK_RENDER_HIDDEN"] {
                hiddenProviders = SessionFilter.decode(hidden.split(separator: ",").map(String.init))
            }
            // off by default: a render is a file, and these stay on screen
            if ProcessInfo.processInfo.environment["AGENTDECK_RENDER_AGY_TITLES"] != nil {
                agyTitles = AntigravityState.conversationTitles()
            }
            // twice: the first applies auto-acknowledgements, the second
            // sorts with them, as consecutive reloads do in the app
            reload()
            reload()
            refreshWorkspaces()
            refreshTerminalTitles()
            if let fixture = ProcessInfo.processInfo.environment["AGENTDECK_USAGE_FIXTURE"] {
                usage = Self.usageFixture(at: fixture)
                usageFromFixture = true
            } else {
                loadUsageAsync()
            }
            return
        }
        try? FileManager.default.createDirectory(
            at: store.directory, withIntermediateDirectories: true
        )
        if let bundled = Self.bundledHelperURL,
           FileManager.default.isExecutableFile(atPath: bundled.path) {
            let decision = HelperSync.decision(
                bundled: bundled, bundledVersion: AgentDeckVersion.current,
                stable: Self.helperURL)
            if decision == .keepNewer {
                Self.appLog("helper: kept newer stable helper; this build is "
                            + AgentDeckVersion.current)
            } else if (try? HelperSync.sync(bundled: bundled, stable: Self.helperURL)) == true {
                installMessage = "helper updated to match this build"
            }
        }
        requestNotificationAuthorization()
        watchDirectory()
        sweepTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.ensureWatching()
                self?.reload(sweep: true)  // the one place that sweeps orphans
                self?.loadUsageAsync()
                self?.checkCodexStallsAsync()
            }
        }
        // .common so the 15s sweep keeps firing while a menu/context menu is
        // tracking the run loop (the dispatch watcher covers live updates,
        // but the periodic identity re-check shouldn't stall).
        if let sweepTimer { RunLoop.main.add(sweepTimer, forMode: .common) }
        refreshTerminalTitles()
        reload()
        refreshWorkspaces()
        loadUsageAsync()
    }

    // MARK: - Popover lifecycle

    func popoverOpened() {
        frozenOrder = nil
        popoverVisible = true
        filterText = ""
        openGeneration += 1
        // A focus queued by a click that raced a fast reopen must not fire
        // on some unrelated close minutes later.
        pendingFocus = nil
        // Clear a transient message only AFTER it has been visible for a full
        // open. focusProblem/installMessage are often set during a CLOSE
        // (the focus fires ~0.1s after popoverClosed), so eagerly clearing at
        // open hid them entirely — the whole "failures are visible" feature.
        if let gen = messageShownAtGen, openGeneration > gen, !isRestoring {
            installMessage = nil
            focusProblem = nil
            messageShownAtGen = nil
        }
        if installMessage != nil || focusProblem != nil {
            messageShownAtGen = openGeneration  // this open displays it
        }
        codexNames = CodexSessionIndex.load()
        reload()
        refreshWorkspaces()
        refreshTerminalTitles()
        loadCodexThreadsAsync()
        loadClaudeModelsAsync()
        if !readOnly { loadUsageAsync() }
        if !readOnly { checkCodexStallsAsync() }
    }

    /// Looks for Codex threads that hooks call working but that are stuck
    /// on a prompt no hook reports (see CodexStall). Off the main thread;
    /// a change triggers a reload so the row and badge follow.
    private func checkCodexStallsAsync() {
        let working = sessions.filter { $0.provider == .codex && $0.state != .done && $0.state != .error }
        codexStallGeneration += 1
        let gen = codexStallGeneration
        let ids = Set(working.map(\.sessionId))
        let live = runningEvidence.runningKeys(rows: working)
        Task.detached {
            let now = Date()
            var stalls: [String: Date] = [:]
            for (id, url) in CodexStall.rollouts(for: ids) {
                let key = SessionKey.make(.codex, id)
                // a thread that died mid-call isn't waiting on anyone
                guard live.contains(key) else { continue }
                if let since = CodexStall.stalledSince(file: url, now: now) { stalls[key] = since }
            }
            Task { @MainActor [weak self] in
                guard let self, gen == self.codexStallGeneration else { return }
                guard stalls != self.codexStalls else { return }
                self.codexStalls = stalls
                self.reload()
            }
        }
    }

    /// Usage, and agy's titles: both are small reads wanted on the same
    /// beat (launch, popover open, each sweep), kept off the main thread.
    private func loadUsageAsync() {
        let reader = codexUsage
        let wantsTitles = !readOnly
        usageQueue.async {
            let titles = wantsTitles ? AntigravityState.conversationTitles() : nil
            var loaded: [Provider: ProviderUsage] = [:]
            var others: [Provider: [ProviderUsage]] = [:]
            if let codex = reader.load() { loaded[.codex] = codex }
            let store = UsageStore()
            // resolved each time, as the tee does: the account file moves
            // with a CLAUDE_CONFIG_DIR that policy can set after launch
            let account = ClaudeAccount.current(configDirectory: ClaudeConfig.directory(policy: .load()))
            let claude = UsageStore.pick(store.loadAll(.claude), signedIn: account)
            loaded[.claude] = claude.shown
            if !claude.others.isEmpty { others[.claude] = claude.others }
            if let agy = store.load(.antigravity) { loaded[.antigravity] = agy }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.usage != loaded { self.usage = loaded }
                if let titles, titles != self.agyTitles { self.agyTitles = titles }
                if self.otherAccountUsage != others { self.otherAccountUsage = others }
                self.nameAgyTabs()
            }
        }
    }

    /// The render harness's stand-in for the usage files: a JSON array of
    /// ProviderUsage, so layouts can be drawn without touching real state.
    static func usageFixture(at path: String) -> [Provider: ProviderUsage] {
        guard let data = FileManager.default.contents(atPath: path),
              let list = try? UsageStore.decoder.decode([ProviderUsage].self, from: data)
        else { return [:] }
        return Dictionary(list.map { ($0.provider, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func loadCodexThreadsAsync() {
        // sqlite3 off the main thread; generation-guarded so a slow older read
        // can't clobber a newer one, and an empty result clears stale rows.
        codexThreadGeneration += 1
        let gen = codexThreadGeneration
        Task.detached {
            // Stamped BEFORE the read, not after. The database state we are
            // about to observe is at least this old, and a hook that lands
            // while sqlite3 is still running would otherwise be timestamped
            // earlier than the cache that missed it — letting the older
            // value win.
            let readAt = Date()
            let threads = CodexThreads.load()
            let originators = CodexThreads.originators()
            Task { @MainActor [weak self] in
                guard let self, gen == self.codexThreadGeneration else { return }
                self.codexThreads = threads
                // merged, not replaced: a thread's originator never changes,
                // and a failed read returns nothing, which must not bring
                // hidden `codex exec` rows back
                let merged = self.codexOriginators.merging(originators) { _, new in new }
                let originatorsChanged = merged != self.codexOriginators
                self.codexOriginators = merged
                self.codexThreadsLoadedAt = readAt
                // the pipeline hides `codex exec` threads by originator, so
                // a new answer has to reach the rows and counts
                if originatorsChanged { self.reload() } else { self.onChange?() }
            }
        }
    }

    /// Reads each Claude session's transcript for the model of its last
    /// assistant turn. Off the main thread, and transcripts whose mtime+size
    /// haven't moved since the last read are not re-opened.
    private func loadClaudeModelsAsync() {
        claudeModelGeneration += 1
        let gen = claudeModelGeneration
        let wanted = sessions
            .filter { $0.provider == .claude }
            .map { (id: $0.sessionId, path: $0.projectPath) }
        guard !wanted.isEmpty else {
            // no Claude rows left: drop the caches rather than letting them
            // outlive the sessions they describe
            claudeModels = [:]
            claudeSessionKinds = [:]
            claudeEntrypoints = [:]
            claudeModelFingerprints = [:]
            claudeModelsAttempted = []
            return
        }
        let attempted = Set(wanted.map(\.id))
        let knownFingerprints = claudeModelFingerprints
        let knownModels = claudeModels
        let knownKinds = claudeSessionKinds
        let knownEntrypoints = claudeEntrypoints
        Task.detached {
            var models: [String: String] = [:]
            var kinds: [String: String] = [:]
            var entrypoints: [String: String] = [:]
            var fingerprints: [String: String] = [:]
            for session in wanted {
                guard let url = ClaudeTranscript.url(
                    sessionId: session.id, projectPath: session.path
                ) else { continue }
                // the path is part of the identity: the same id can resolve
                // to a different transcript, and two files can share a
                // size and mtime
                let fingerprint = ClaudeTranscript.fingerprint(of: url)
                    .map { "\(url.path)|\($0)" }
                if let fingerprint, fingerprint == knownFingerprints[session.id],
                   let cached = knownModels[session.id] {
                    models[session.id] = cached
                    kinds[session.id] = knownKinds[session.id]
                    entrypoints[session.id] = knownEntrypoints[session.id]
                    fingerprints[session.id] = fingerprint
                    continue
                }
                guard let reading = ClaudeTranscript.latest(at: url) else { continue }
                models[session.id] = reading.model
                kinds[session.id] = reading.sessionKind
                entrypoints[session.id] = reading.entrypoint
                fingerprints[session.id] = fingerprint
            }
            Task { @MainActor [weak self] in
                guard let self, gen == self.claudeModelGeneration else { return }
                self.claudeModels = models
                self.claudeSessionKinds = kinds
                let entrypointsChanged = entrypoints != self.claudeEntrypoints
                self.claudeEntrypoints = entrypoints
                // a Desktop session read for the first time stops being
                // offered for restore now, not at the next record
                if entrypointsChanged { self.refreshWorkspaces() }
                self.claudeModelFingerprints = fingerprints
                self.claudeModelsAttempted = attempted
                self.onChange?()
            }
        }
    }

    func popoverClosed() {
        popoverVisible = false
        frozenOrder = nil
        if let focus = pendingFocus {
            pendingFocus = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: focus)
        }
        reload()
    }

    // MARK: - Data

    /// Watcher-driven entry point: coalesces a storm of hook-write events
    /// (dozens/minute at ten sessions) into one reload. Direct calls
    /// (popover open, clicks, the 15s tick) still use `reload()` immediately.
    func scheduleReload() {
        guard reloadDebounce == nil else { return }
        reloadDebounce = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) {
            [weak self] _ in
            Task { @MainActor in
                self?.reloadDebounce = nil
                self?.reload()
            }
        }
    }

    func reload(sweep: Bool = false) {
        var all = store.loadAll()

        // Read the registry BEFORE deciding what to delete. Expiring a
        // snapshot whose session is demonstrably still running no longer
        // hides the row — discovery re-adds it — but it does throw away
        // the pane id and hook state, leaving a row that can't be clicked
        // to its terminal. Loading this first lets the sweep skip them.
        claudeRegistry = ClaudeSessionRegistry.load()
        let liveView = ClaudeSessionRegistry.liveView()
        claudeLiveSessions = liveView.interactive
        claudeHeadlessOnly = liveView.headlessOnly
        // A held presence lock is agy's own evidence that the conversation
        // runs. Once released, the row loses this protection and its
        // snapshot follows the normal pid / idle rules.
        let listedPresence = Provider.antigravity.spec.applicability.isApplicable()
            ? AntigravityState.listedConversations() : nil
        antigravityPresence = listedPresence ?? []
        agyPresence = observeAgyPresence(listed: listedPresence, sweep: sweep)
        // Before any removal decision: a daemon-run thread has no pid of
        // its own, so without this its row would be judged on the daemon's.
        if all.contains(where: { $0.provider == .codex }) {
            // the daemon's pid is found by walking every process, so it's
            // cached and re-found on the sweep or once it has gone
            if sweep || codexDaemonPids == nil
                || codexDaemonPids?.allSatisfy(ProcessTree.isCodexSharedDaemon) == false {
                codexDaemonPids = ProcessTree.codexDaemonPids()
            }
            codexDaemonLive = Set(ProcessTree.codexDaemonOpenThreads(daemons: codexDaemonPids ?? [])
                .map { SessionKey.make(.codex, $0) })
        } else {
            codexDaemonLive = []
        }
        let confirmedLive = Set(liveView.runningIds.map { SessionKey.make(.claude, $0) })
            .union(presenceLiveKeys)
            .union(codexDaemonLive)
        let liveByPid = Dictionary(claudeLiveSessions.values.map { ($0.pid, $0) },
                                   uniquingKeysWith: { a, b in
                                       (a.observedAt ?? .distantPast) >= (b.observedAt ?? .distantPast) ? a : b
                                   })

        var removed = Set<String>()
        if readOnly {
            // hide what the live app would remove, but touch nothing
            removed = Set(Liveness.keysToRemove(all, confirmedLive: confirmedLive,
                                                liveByPid: liveByPid, agy: agyPresence))
        } else {
            // sweepOrphans stats+re-decodes every file; only the 15s tick
            // needs it, not every hook-driven reload.
            if sweep { store.sweepOrphans() }
            for key in Liveness.keysToRemove(all, confirmedLive: confirmedLive,
                                             liveByPid: liveByPid, agy: agyPresence) {
                // Re-read and delete under the SAME lock the helper writes
                // under. Unlocked, a helper could publish a fresh event in
                // the gap between the re-read and the delete, and we would
                // delete that fresh event — losing a live session's row.
                // no lock, no delete: a row kept one more cycle is harmless
                // the rows as scanned: one rule judges a row against what
                // else its process wrote
                let scanned = all
                let deleted = (try? store.withKeyLock(key) { () -> Bool in
                    // the presence probe again, cheaply: a conversation that
                    // came back since the scan must keep its row
                    if let fresh = store.load(key: key),
                       !Liveness.stillRemoves(
                           fresh, among: scanned,
                           confirmedLive: confirmedLive.union(self.freshAgyHeldKeys(for: fresh)),
                           liveByPid: liveByPid, agy: agyPresence) {
                        return false
                    }
                    store.remove(key: key)
                    return true
                }) ?? false
                if deleted { removed.insert(key) }
            }
        }
        all.removeAll { removed.contains($0.key) }

        // agy permission prompts, judged on the pid that runs each
        // conversation now, as the pipeline will correct it
        let checkedAt = Date()
        let agyPrompts = readOnly ? [:] : agyPromptWatch.observe(
            all.filter { $0.provider == .antigravity }
                .map { SessionPipeline.correctedAgyRow($0, agy: agyPresence, now: checkedAt) },
            now: checkedAt, hasChild: ProcessTree.agyHasCommandChild)

        // All derivation lives in the tested core; this method only reads
        // files, assigns outputs, and performs side effects.
        let output = SessionPipeline.run(
            snapshots: all,
            registry: claudeRegistry,
            liveSessions: claudeLiveSessions,
            headlessClaude: claudeHeadlessOnly,
            codexOriginators: codexOriginators,
            // prompts no hook reports: Codex MCP elicitations, agy permission
            inferredWaiting: codexStalls.merging(agyPrompts) { codex, _ in codex },
            discovered: AntigravityState.discoveredSnapshots(
                antigravityPresence,
                workspaces: antigravityPresence.isEmpty
                    ? [:] : AntigravityState.unambiguousWorkspaces()),
            acks: acks,
            frozenOrder: frozenOrder,
            popoverVisible: popoverVisible,
            agy: agyPresence,
            now: Date()
        )
        // Auto-acknowledge done sessions finished > 30 min ago so the
        // done-count reflects only fresh finishes. Persist once, like a
        // manual ack, so it survives relaunch.
        // Applied in read-only mode too, in memory only, so a render shows
        // what the app shows.
        let expired = AutoAck.expiredDoneKeys(output.rows, acks: acks)
        if !expired.isEmpty {
            let now = Date()
            for key in expired { acks[key] = now }
            if !readOnly { saveAcks() }
        }

        sessions = output.rows
        // a session that started since the last listing — or moved to a new
        // process (e.g. agy --c in a new tab) — needs its pane's tty, window
        // and tab before it can be named or recorded with them; and an iTerm
        // restarted with nothing new in it still needs listing, or its places
        // would stay void until a session starts
        let liveTokens = ListingSchedule.liveTokens(
            rows: output.rows, running: runningKeys(output.rows))
        if !readOnly, listingSchedule.liveKeysChanged(liveTokens)
            || (iTermRun != nil && Self.currentITermRun() != iTermRun && listingSchedule.request()) {
            startListing()
        }
        parkedWindows = output.parkedWindows
        adoptedAgyPids = output.adoptedAgyPids
        frozenOrder = popoverVisible ? output.frozenOrder : nil
        waitingReasons = output.waitingReasons
        alertCount = output.alertCount
        doneCount = output.doneCount
        mostUrgent = output.mostUrgent
        // recompute the two acked-dependent counts after auto-ack so the
        // header reflects it this cycle, not next
        doneCount = Attention.doneCount(output.rows, acks: acks)
        alertCount = Attention.alertCount(output.rows, acks: acks)
        // The first reload of a process must not fire a banner for every
        // session that was already blocked before the app started — which
        // discovery makes a real possibility, since it surfaces sessions
        // that have been waiting for weeks.
        if !didSeedWaitingBacklog {
            didSeedWaitingBacklog = true
            if let data = UserDefaults.standard.data(forKey: Self.waitingMemoryKey),
               let memory = try? JSONDecoder().decode(WaitingTracker.Memory.self, from: data) {
                waitingTracker = WaitingTracker(memory: memory)
            }
            // Only sessions discovered from the registry. Seeding every
            // waiting row would also mute hook-reported ones, so a session
            // blocked at launch couldn't notify for a full hour even with
            // waitAlertMinutes=5 — which is a behaviour change nobody asked
            // for. The burst risk is specific to rows that were previously
            // invisible.
            let discoveredBacklog = output.rows.filter {
                $0.event == "RegistryDiscovery"
            }
            // Once ever, not once per launch: the remembered cooldowns cover
            // relaunches from then on.
            if !readOnly, !discoveredBacklog.isEmpty,
               !UserDefaults.standard.bool(forKey: Self.discoveryBacklogSeededKey) {
                waitingTracker.suppressExistingBacklog(discoveredBacklog)
                UserDefaults.standard.set(true, forKey: Self.discoveryBacklogSeededKey)
            }
        }
        escalateLongWaits(output.rows)
        recordWorkspaceGeneration(output.rows)
        releaseConfirmedRestores(output.rows)
        refreshHealth()
        // Transcript-derived facts (model, background-session kind) used to
        // refresh only on popover open, so a /model switch or a newly
        // arrived background row stayed wrong for as long as the popover
        // stayed up. Refresh while it's visible, and whenever a Claude
        // session appears that we know nothing about. Unchanged transcripts
        // cost one stat each, not a read.
        // keyed on *attempted*, not on a successful read: a session with no
        // transcript would otherwise re-trigger a load on every reload
        let unknown = output.rows.contains {
            $0.provider == .claude && !claudeModelsAttempted.contains($0.sessionId)
        }
        if popoverVisible || unknown { loadClaudeModelsAsync() }
        // A Codex thread whose originator hasn't been read could be a
        // `codex exec` run, which the pipeline hides only once it knows.
        // Keyed on attempted, as above: a thread the database doesn't
        // list would otherwise re-trigger on every reload.
        let unseenCodex = all.filter {
            $0.provider == .codex && codexOriginators[$0.sessionId] == nil
                && !codexOriginatorsAttempted.contains($0.sessionId)
        }
        if !readOnly, !unseenCodex.isEmpty {
            codexOriginatorsAttempted.formUnion(unseenCodex.map(\.sessionId))
            loadCodexThreadsAsync()
        }
        onChange?()
    }

    /// Rows matching the text filter, hidden providers included.
    var textMatches: [SessionSnapshot] {
        SessionFilter.textMatches(sessions, query: filterText) { title(for: $0) }
    }

    var visibleSessions: [SessionSnapshot] {
        // `sessions` is already deduplicated by SessionPipeline and filtering
        // can't introduce duplicates, so no dedupe/assert is needed here (the
        // guard lives in the pipeline, which has tests for it).
        SessionFilter.visible(textMatches, hidden: hiddenProviders)
    }

    /// Hidden providers with a session the badge counts.
    var hiddenNeedingYou: Set<Provider> {
        SessionFilter.hiddenNeedingYou(sessions, hidden: hiddenProviders, acks: acks)
    }

    func toggleProvider(_ provider: Provider) {
        if hiddenProviders.contains(provider) {
            hiddenProviders.remove(provider)
        } else {
            hiddenProviders.insert(provider)
        }
        saveHiddenProviders()
    }

    func showAllProviders() {
        hiddenProviders = []
        saveHiddenProviders()
    }

    private func saveHiddenProviders() {
        guard !readOnly else { return }
        Self.appDefaults.set(SessionFilter.encode(hiddenProviders), forKey: Self.hiddenProvidersKey)
    }

    func needsAttention(_ snapshot: SessionSnapshot) -> Bool {
        Attention.needsAttention(snapshot, ackedAt: acks[snapshot.key])
    }

    /// Row title, best available. Claude publishes a session name in its
    /// registry (cleaner than the tab title and available outside iTerm);
    /// Codex publishes one in its session index; agy keeps one per
    /// conversation. For the screen only: a notification uses
    /// `notificationLabel(for:)`.
    func title(for snapshot: SessionSnapshot) -> String {
        if let desktop = desktopLabel(for: snapshot) { return desktop.title }
        if snapshot.provider == .claude, let pid = snapshot.agentPid,
           let entry = claudeRegistry[pid], entry.sessionId == snapshot.sessionId,
           entry.isUserNamed, let name = entry.name {
            return name
        }
        if snapshot.provider == .codex,
           let name = codexNames[snapshot.sessionId], !name.isEmpty {
            // only `/rename` — the sqlite title is the first user message
            // when a thread was never renamed, so it is never consulted
            return name
        }
        if snapshot.provider == .antigravity, let name = agyTitles[snapshot.sessionId] {
            return name
        }
        if let guid = ITermFocus.sessionGUID(from: ownPane(of: snapshot)),
           let name = terminalTitles[guid], !name.isEmpty {
            return name
        }
        if snapshot.provider == .claude, let pid = snapshot.agentPid,
           let entry = claudeRegistry[pid], entry.sessionId == snapshot.sessionId,
           let name = entry.name, !name.isEmpty {
            // registry files outlive their processes; without the sessionId
            // check a recycled pid shows another session's name
            return name
        }
        let folder = snapshot.projectName
        if !folder.isEmpty { return folder }
        // cwd-less snapshot (a Notification arriving before SessionStart): a
        // short session id beats a blank, unidentifiable row.
        return "session " + snapshot.sessionId.prefix(8)
    }

    /// The registry entry describing this row's own session, if any.
    /// The name for text that leaves this process; see `NotificationLabel`.
    private func notificationLabel(for snapshot: SessionSnapshot) -> String {
        NotificationLabel.text(
            desktopTitle: desktopLabel(for: snapshot)?.title,
            // a parked job doesn't inherit its window's name or its source
            claudeEntry: parkedWindows[snapshot.key]?.entry ?? registryEntry(for: snapshot),
            codexName: snapshot.provider == .codex ? codexNames[snapshot.sessionId] : nil,
            folder: snapshot.projectName, sessionId: snapshot.sessionId)
    }

    private func registryEntry(for snapshot: SessionSnapshot) -> ClaudeSessionRegistry.Entry? {
        guard snapshot.provider == .claude else { return nil }
        if let live = claudeLiveSessions[snapshot.sessionId] { return live }
        // registry files outlive their processes; without the sessionId
        // check a recycled pid shows another session's name
        guard let pid = snapshot.agentPid, let entry = claudeRegistry[pid],
              entry.sessionId == snapshot.sessionId else { return nil }
        return entry
    }

    /// Where the row's session runs, all evidence considered (see
    /// `ClaudeDesktop.effectiveHost`). A Desktop-started session with no
    /// hook snapshot becomes app-hosted once its transcript is read.
    func effectiveHost(for snapshot: SessionSnapshot) -> SessionHost {
        if snapshot.provider == .codex, snapshot.host.kind != .app,
           codexOriginators[snapshot.sessionId] == CodexThreads.desktopOriginator {
            // a ChatGPT thread run by Codex's shared daemon: its hooks carry
            // no ChatGPT ancestry, but the thread record says whose it is
            return SessionHost(kind: .app, bundlePath: Self.chatGPTBundlePath)
        }
        guard snapshot.provider == .claude else { return snapshot.host }
        return ClaudeDesktop.effectiveHost(
            recorded: snapshot.host,
            transcriptEntrypoint: claudeEntrypoints[snapshot.sessionId],
            cwd: registryEntry(for: snapshot)?.cwd ?? snapshot.projectPath)
    }

    func isDesktopHosted(_ snapshot: SessionSnapshot) -> Bool {
        snapshot.provider == .claude && ClaudeDesktop.isDesktopHost(effectiveHost(for: snapshot))
    }

    /// Title and tag for a Claude Desktop row; nil for any other row.
    func desktopLabel(for snapshot: SessionSnapshot) -> (title: String, showsTag: Bool)? {
        guard isDesktopHosted(snapshot) else { return nil }
        let entry = registryEntry(for: snapshot)
        return ClaudeDesktop.rowLabel(
            registryName: entry?.name, nameSource: entry?.nameSource,
            cwd: entry?.cwd ?? snapshot.projectPath)
    }

    /// The small marker shown beside the title, when the title doesn't
    /// already say where the session runs.
    func hostTag(for snapshot: SessionSnapshot) -> String? {
        desktopLabel(for: snapshot)?.showsTag == true ? "Desktop" : nil
    }

    func subtitle(for snapshot: SessionSnapshot) -> String {
        PathFormat.abbreviate(snapshot.projectPath)
    }

    /// The row's secondary line: why it's waiting, or why it errored.
    func detail(for snapshot: SessionSnapshot) -> String? {
        // reasons arrive pre-humanized from the pipeline
        if snapshot.state == .waiting, let reason = waitingReasons[snapshot.key] {
            return reason
        }
        if snapshot.state == .error, let kind = snapshot.errorKind {
            return kind.replacingOccurrences(of: "_", with: " ")
        }
        return nil
    }

    /// What clicking will do, in words — "Focus this iTerm pane" /
    /// "Bring ChatGPT to the front" / an explanation when neither applies.
    func focusDescription(for snapshot: SessionSnapshot) -> String {
        FocusResolver.describe(
            focusTarget(for: snapshot), sessionKind: sessionKind(for: snapshot),
            inAgentsView: parkedWindows[snapshot.key] != nil
        )
    }

    /// How Claude launched this session ("bg" for a daemonized background
    /// session). From its live registry entry, else the transcript: older
    /// background sessions write no entry in `~/.claude/sessions/`.
    func sessionKind(for snapshot: SessionSnapshot) -> String? {
        guard snapshot.provider == .claude else { return nil }
        return registryEntry(for: snapshot)?.kind ?? claudeSessionKinds[snapshot.sessionId]
    }

    /// The pane that is this row's own. A background job's hooks run with the
    /// environment of whichever window started the daemon, so the pane they
    /// record says nothing about it; a parked job uses its window's.
    func ownPane(of snapshot: SessionSnapshot) -> String? {
        if let window = parkedWindows[snapshot.key] { return window.pane }
        return isBackgroundSession(snapshot) ? nil : snapshot.terminalSessionId
    }

    func isBackgroundSession(_ snapshot: SessionSnapshot) -> Bool {
        FocusResolver.isBackground(sessionKind: sessionKind(for: snapshot))
    }

    /// The raw model identifier. Which source wins, and why, is decided in
    /// `ModelSource` — it's the part worth testing.
    func rawModel(for snapshot: SessionSnapshot) -> String? {
        switch snapshot.provider {
        case .claude:
            return ModelSource.claude(
                payload: snapshot.model,
                transcript: claudeModels[snapshot.sessionId]
            )
        case .codex:
            return ModelSource.codex(
                payload: snapshot.model,
                payloadObservedAt: snapshot.modelObservedAt,
                cached: codexThreads[snapshot.sessionId]?.model,
                cacheReadAt: codexThreadsLoadedAt,
                snapshotUpdatedAt: snapshot.updatedAt
            )
        case .antigravity:
            return snapshot.model
        }
    }

    /// The model this session is using, in readable form ("Opus 5.5",
    /// "Astra 6").
    func modelLabel(for snapshot: SessionSnapshot) -> String? {
        rawModel(for: snapshot).map(ModelName.display)
    }

    /// Model / effort / tokens for the row tooltip — the fuller picture
    /// behind the compact label shown in the row. The model appears here as
    /// its RAW id: the row already shows the pretty name, and this is where
    /// you go to tell two dated snapshots apart or to check what the
    /// formatter was handed.
    func metaSummary(for snapshot: SessionSnapshot) -> String? {
        RowMeta.summary(
            provider: snapshot.provider, model: rawModel(for: snapshot),
            effort: snapshot.effort, codexThread: codexThreads[snapshot.sessionId])
    }

    func isUnsupervised(_ snapshot: SessionSnapshot) -> Bool {
        if snapshot.isUnsupervised { return true }
        if snapshot.provider == .codex,
           let thread = codexThreads[snapshot.sessionId] {
            return thread.isUnsupervised
        }
        return false
    }

    /// Where clicking this row should take you: its iTerm pane, or the app
    /// that hosts it (Codex inside ChatGPT.app has no pane but does have an
    /// app), or nowhere.
    static var chatGPTBundlePath: String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")?.path
            ?? "/Applications/ChatGPT.app"
    }

    /// A Codex thread run by the shared app-server daemon: its recorded pid
    /// is the daemon (snapshots written before the helper knew), or the
    /// helper recorded neither pid nor pane.
    func isRunByCodexDaemon(_ snapshot: SessionSnapshot) -> Bool {
        guard snapshot.provider == .codex else { return false }
        guard let pid = snapshot.agentPid else { return snapshot.terminalSessionId == nil }
        if let cached = appServerPidCache[pid] { return cached }
        let result = ProcessTree.isCodexAppServer(pid)
        appServerPidCache[pid] = result
        return result
    }

    func focusTarget(for snapshot: SessionSnapshot) -> FocusTarget {
        // the job's own process, tty and host say nothing about the window
        if let window = parkedWindows[snapshot.key] {
            return FocusResolver.resolve(
                terminalSessionId: window.pane ?? paneByControllingTTY(snapshot),
                owningAppBundlePath: owningAppBundle(ofPid: window.entry.pid),
                provider: snapshot.provider, sessionId: snapshot.sessionId
            )
        }
        // a daemon-run thread's recorded pane is the daemon's, not its own
        let recordedPane = isRunByCodexDaemon(snapshot) ? nil : snapshot.terminalSessionId
        // agy: a pane or nothing. A process can switch conversations, so
        // raising whatever app owns it says nothing about this one.
        let agy = snapshot.provider == .antigravity
        return FocusResolver.resolve(
            terminalSessionId: recordedPane ?? paneByControllingTTY(snapshot),
            owningAppBundlePath: agy ? nil : owningAppBundle(for: snapshot),
            host: effectiveHost(for: snapshot),
            provider: snapshot.provider, sessionId: snapshot.sessionId,
            isBackground: isBackgroundSession(snapshot)
        )
    }

    /// A row discovered from Claude's registry has no recorded pane id —
    /// no hook ever ran to capture ITERM_SESSION_ID. Its agent's
    /// controlling terminal identifies the pane exactly. Not cached: the
    /// lookup is one sysctl, and a cache keyed on pid would outlive it.
    ///
    /// The pid must still be the session's: Claude's registry entry for it,
    /// already checked against the process start time, has to name this
    /// same pid. Otherwise a recycled pid would lead to whatever pane its
    /// new owner happens to run in.
    private func codexDaemonPane(_ snapshot: SessionSnapshot) -> CodexAppServer.PaneMatch? {
        let ttyByGuid = Dictionary(paneByTTY.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        let panes = terminalTitles.compactMap { guid, title in
            ttyByGuid[guid].map { (guid: guid, tty: $0, title: title) }
        }
        return CodexAppServer.pane(
            threadName: codexNames[snapshot.sessionId], panes: panes, codexTTYs: codexCLITTYs,
            allowSolePane: codexOriginators[snapshot.sessionId] == CodexThreads.cliOriginator)
    }

    private func paneByControllingTTY(_ snapshot: SessionSnapshot) -> String? {
        if parkedWindows[snapshot.key] != nil {
            guard let pid = SessionPipeline.terminalPid(
                    for: snapshot, registryPid: nil, parkedWindows: parkedWindows),
                  ProcessTree.looksLikeAgent(pid, provider: .claude),
                  let tty = ProcessTree.controllingTTY(of: pid) else { return nil }
            return paneByTTY[tty]
        }
        if isRunByCodexDaemon(snapshot) {
            return codexDaemonPane(snapshot)?.guid
        }
        // agy, a lock holder the pipeline adopted: its identity is holding
        // this conversation's lock (it may have started long after the row's
        // time), checked against this reload's observation; a click checks
        // it again, fresh
        if snapshot.provider == .antigravity, let pid = snapshot.agentPid,
           adoptedAgyPids[snapshot.key] == pid {
            guard agyPresence.holderOf[snapshot.sessionId.lowercased()] == pid,
                  let tty = ProcessTree.controllingTTY(of: pid) else { return nil }
            return paneByTTY[tty]
        }
        // agy: the hook recorded its own pid; trusted only while it passes
        // the identity check (start time, `agy` executable)
        if snapshot.provider == .antigravity, let pid = snapshot.agentPid,
           Liveness.pidIsTrustworthy(pid, forUpdatedAt: snapshot.updatedAt, provider: .antigravity),
           let tty = ProcessTree.controllingTTY(of: pid) {
            return paneByTTY[tty]
        }
        guard snapshot.provider == .claude, let pid = snapshot.agentPid,
              claudeLiveSessions[snapshot.sessionId]?.pid == pid,
              // re-checked now, not at the last reload: the click is the
              // action, and the cached registry view can be seconds old
              ProcessTree.looksLikeAgent(pid, provider: .claude),
              let tty = ProcessTree.controllingTTY(of: pid) else { return nil }
        return paneByTTY[tty]
    }

    /// Walking the process tree per row per render is wasteful; the answer
    /// can't change for a given pid.
    private func owningAppBundle(for snapshot: SessionSnapshot) -> String? {
        snapshot.agentPid.flatMap(owningAppBundle(ofPid:))
    }

    private func owningAppBundle(ofPid pid: pid_t) -> String? {
        if let cached = owningAppCache[pid] { return cached }
        let bundle = ProcessTree.owningApplicationBundle(of: pid)
        owningAppCache[pid] = .some(bundle)
        return bundle
    }

    func canFocus(_ snapshot: SessionSnapshot) -> Bool {
        focusTarget(for: snapshot).isActionable
    }

    // MARK: - Actions

    /// Row click: acknowledge, close the popover, then focus the iTerm pane
    /// once the close has actually happened.
    ///
    /// A click only acknowledges when it can actually *take you there*. A
    /// pane is precise; an app or a dead end is not. Acknowledging anyway
    /// would clear the badge for a session still blocked on you and leave
    /// you somewhere else — silently losing the one alert this app exists
    /// to raise. That became the common case once discovery started
    /// surfacing sessions with no recorded pane. Right-click → Dismiss is
    /// still there when you do mean "I've handled it".
    func activate(_ snapshot: SessionSnapshot) {
        // agy can switch conversations inside one process: if this row's
        // process moved on since the last reload, its pane shows another
        // conversation now, so don't go there
        if let moved = agyConversationMoved(snapshot) {
            focusProblem = moved
            reload()
            if popoverVisible { onRequestClose?() }
            return
        }
        let target = focusTarget(for: snapshot)
        // A pane is acknowledged once the focus script reports it reached
        // it, not before: a pane id can be stale (the tab closed, or a
        // tty-matched pane went away), and acknowledging up front cleared
        // a blocked session's badge while leaving you somewhere else.
        let isPane: Bool
        if case .itermPane = target { isPane = true } else { isPane = false }
        if !isPane, !Attention.needsAttention(snapshot, ackedAt: acks[snapshot.key]) {
            acknowledge(snapshot)
        }
        let guid: String
        switch target {
        case .itermPane(let paneGuid):
            guid = paneGuid
        case .application(let bundlePath, let name):
            // Agent hosted by a GUI app (e.g. Codex inside ChatGPT.app):
            // no pane to select, but bringing its app forward is the
            // equivalent "take me there".
            Self.appLog("activate key=\(snapshot.key) app=\(name)")
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(
                at: URL(fileURLWithPath: bundlePath), configuration: config
            ) { [weak self] _, error in
                guard let error else { return }
                Task { @MainActor in
                    self?.focusProblem = "Couldn't bring \(name) forward: "
                        + error.localizedDescription
                }
            }
            if popoverVisible { onRequestClose?() }
            return
        case .appURL(let url, let name):
            // the app opens the exact thread; not acknowledged (see FocusTarget)
            Self.appLog("activate key=\(snapshot.key) url=\(url.scheme ?? "")://… app=\(name)")
            if !NSWorkspace.shared.open(url) {
                focusProblem = "Couldn't open the thread in \(name)."
            }
            if popoverVisible { onRequestClose?() }
            return
        case .none:
            focusProblem = parkedWindows[snapshot.key] != nil
                ? FocusResolver.parkedWindowLost
                : isBackgroundSession(snapshot)
                ? "Background session — it has no window. Answer it in the "
                    + "agents panel of the session that started it."
                : "This session isn't in a terminal or app we can focus."
            if popoverVisible { onRequestClose?() }
            return
        }
        guard NSWorkspace.shared.runningApplications
            .contains(where: { $0.bundleIdentifier == "com.googlecode.iterm2" }) else {
            focusProblem = "iTerm2 isn't running."
            if popoverVisible { onRequestClose?() }
            return
        }
        let guessedPane = isRunByCodexDaemon(snapshot) && codexDaemonPane(snapshot)?.byName != true
        let proves = !guessedPane
            && SessionPipeline.focusAcknowledges(snapshot, parkedWindows: parkedWindows)
        // agy: no reveal fallback either; the AppleScript names the pane
        // exactly, and a fallback would act without the check below
        let agyCheck: (pid: Int32, id: String, adopted: Bool, since: Date)? =
            snapshot.provider == .antigravity
                ? snapshot.agentPid.map { ($0, snapshot.sessionId,
                                           adoptedAgyPids[snapshot.key] == $0, snapshot.updatedAt) }
                : nil
        let fallbackURL = snapshot.provider == .antigravity ? nil : ITermFocus.revealURL(
            terminalSessionId: ownPane(of: snapshot))
        Self.appLog("activate key=\(snapshot.key) guid=\(guid)")
        pendingFocus = { [weak self] in
            // The osascript call blocks, so it runs detached — capturing only
            // the guid string, never self, to stay Sendable-clean.
            Task { @MainActor in
                let result = await Task.detached { () -> String in
                    // the focus can run a while after the click (the popover
                    // closes first): check again right before it
                    if let c = agyCheck, !SessionsModel.agyMayAct(
                        pid: c.pid, id: c.id, adopted: c.adopted,
                        snapshotAge: Date().timeIntervalSince(c.since)) {
                        return "agy-moved"
                    }
                    return ITermFocus.focusViaAppleScript(guid: guid)
                }.value
                if result == "agy-moved" {
                    self?.focusProblem = "This agy conversation isn't open in that tab any more."
                    self?.reload()
                    return
                }
                SessionsModel.appLog("applescript focus: \(result)")
                guard let self else { return }
                if result == "focused" {
                    self.focusProblem = nil
                    // a pane picked only for being the one Codex pane may
                    // be another thread's, and a parked window may be on
                    // another job: focusing doesn't prove this session was seen
                    if proves { self.acknowledge(snapshot) }
                } else {
                    self.focusProblem = SessionsModel.describeFocusFailure(result)
                    if let fallbackURL { NSWorkspace.shared.open(fallbackURL) }
                }
            }
        }
        if popoverVisible {
            onRequestClose?()
        } else if let focus = pendingFocus {
            pendingFocus = nil
            focus()
        }
        reload()
    }

    /// Acknowledge without focusing anything.
    func acknowledge(_ snapshot: SessionSnapshot) {
        acks[snapshot.key] = Date()
        saveAcks()
        reload()
    }

    func acknowledgeAllDone() {
        let now = Date()
        for snapshot in sessions where snapshot.state == .done {
            acks[snapshot.key] = now
        }
        saveAcks()
        reload()
    }

    nonisolated static func describeFocusFailure(_ result: String) -> String {
        if result.contains("timed out") || result.lowercased().contains("not allowed")
            || result.contains("-1743") {
            return "AgentDeck needs Automation permission to control iTerm2."
        }
        if result == "not-found" {
            return "That iTerm2 pane no longer exists."
        }
        return "Couldn't focus the pane: \(result)"
    }

    func openAutomationSettings() {
        if let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        ) {
            NSWorkspace.shared.open(url)
        }
    }

    func copyDiagnostics() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var lines = [
            "AgentDeck \(AgentDeckVersion.current)",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "sessions: \(sessions.count) (alerts \(alertCount), done \(doneCount))",
            "hooks: helper=\(helperInstalled) " + Provider.allCases
                .map { "\($0.rawValue)=\(hookStatus[$0] ?? .missing)" }.joined(separator: " "),
            "claude config dir: \(ClaudeConfig.current.path)",
            "claude policy: hooksBlocked=\(claudePolicy.hooksBlocked) "
                + "refusedModes=\(claudePolicy.refusedPermissionModes.sorted()) "
                + "sources=\(claudePolicy.sources.count)",
            "iTerm installed: \(iTermInstalled)",
            "iTerm running: \(iTermRunning), titles cached: \(terminalTitles.count)",
            "claude registry entries: \(claudeRegistry.count), "
                + "codex threads: \(codexThreads.count)",
        ]
        if let problem = focusProblem { lines.append("last focus problem: \(problem)") }
        let logURL = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AgentDeck/app.log")
        if let log = try? String(contentsOf: logURL, encoding: .utf8) {
            lines.append("--- app.log (tail) ---")
            lines.append(contentsOf: log.split(separator: "\n").suffix(40).map(String.init))
        }
        let text = lines.joined(separator: "\n")
            .replacingOccurrences(of: home, with: "~")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        installMessage = "Diagnostics copied to clipboard"
    }

    func installHooks() {
        runHelper(["install"], busy: "Installing…")
    }

    /// Turns a status line tee on or off. Never part of "Install hooks":
    /// it rewrites the user's own status line setting.
    func setUsageTee(_ provider: Provider, on: Bool) {
        guard !on else {
            runHelper(["statusline-install", provider.rawValue], busy: "Setting up usage…")
            return
        }
        // in-process, not via the helper: if this Mac stopped running the
        // helper, the status line is blank until this restores it
        guard !isInstalling else { return }
        isInstalling = true
        installMessage = "Restoring status line…"
        let helperPath = Self.helperURL.path
        Task.detached {
            let report = StatusLineTee(helperPath: helperPath)
                .uninstallReport([provider], store: UsageStore())
            let message = report.lines.joined(separator: "\n")
            await MainActor.run { [weak self] in
                self?.installMessage = message.isEmpty ? "done" : message
                self?.isInstalling = false
                self?.loadUsageAsync()
                self?.reload()
            }
        }
    }

    private func runHelper(_ arguments: [String], busy: String) {
        guard !isInstalling else { return }
        let bundled = Self.bundledHelperURL
        guard let bundled, FileManager.default.isExecutableFile(atPath: bundled.path) else {
            installMessage = "agentdeck-hook binary not found next to the app"
            return
        }
        isInstalling = true
        installMessage = busy
        let command = arguments.first ?? "install"
        Task.detached {
            // bounded: a helper stalled at launch left the button dead
            // until relaunch
            let result = BoundedSubprocess.run(bundled.path, arguments: arguments, timeout: 60)
            var text = String(decoding: result.output, as: UTF8.self)
            if result.timedOut {
                text = "\(command) didn't finish within a minute and was stopped: \(text)"
            } else if result.status != 0 {
                text = "\(command) failed (exit \(result.status)): \(text)"
            }
            let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
            await MainActor.run { [weak self] in
                self?.installMessage = message.isEmpty ? "done" : message
                self?.isInstalling = false
                self?.reload()
            }
        }
    }

    // MARK: - Notifications

    private func requestNotificationAuthorization() {
        guard waitAlertMinutes > 0 else { return }
        // UNUserNotificationCenter.current() raises an uncaught ObjC
        // exception ("bundleProxyForCurrentProcess is nil") when the binary
        // runs outside a .app — e.g. `swift run` or the render harness —
        // which would take the whole process down. The osascript fallback
        // covers that case anyway.
        guard Bundle.main.bundleIdentifier != nil else {
            Self.appLog("no bundle identity; using osascript notifications")
            return
        }
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
                Task { @MainActor in self?.notificationsAuthorized = granted }
                if let error {
                    Self.appLog("notifications unavailable: \(error.localizedDescription)")
                } else {
                    Self.appLog("notifications authorized: \(granted)")
                }
            }
    }

    private func escalateLongWaits(_ snapshots: [SessionSnapshot]) {
        guard !readOnly else { return }
        let minutes = waitAlertMinutes
        guard minutes > 0 else { return }
        // Two-phase: get candidates, apply the ack gate, post, THEN commit only
        // what was posted — so a suppressed post doesn't disarm the episode.
        let candidates = waitingTracker.candidates(
            snapshots, threshold: TimeInterval(minutes * 60)
        )
        var posted: [String] = []
        for key in candidates {
            guard let snapshot = snapshots.first(where: { $0.key == key }) else { continue }
            // A dismissal is "I know, leave me alone" — respect it.
            guard needsAttention(snapshot) else { continue }
            // an inferred prompt says so: it may already be answered
            let inferred = waitingReasons[key] == SessionPipeline.inferredWaitingReason
            let heading = "\(snapshot.provider.displayName) "
                + (inferred ? "may need you" : "is waiting on you")
            var body = notificationLabel(for: snapshot)
            if let reason = waitingReasons[key] { body += " — \(reason)" }
            post(title: heading, body: body, key: key)
            posted.append(key)
            Self.appLog("notified: \(key) waiting > \(minutes)m")
        }
        waitingTracker.commit(posted)
        let memory = waitingTracker.memory()
        if memory != lastSavedWaitingMemory,
           let data = try? JSONEncoder().encode(memory) {
            UserDefaults.standard.set(data, forKey: Self.waitingMemoryKey)
            lastSavedWaitingMemory = memory
        }
    }

    private func post(title heading: String, body: String, key: String) {
        if notificationsAuthorized {
            let content = UNMutableNotificationContent()
            content.title = heading
            content.body = body
            content.sound = .default
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: key, content: content, trigger: nil)
            )
            return
        }
        // Ad-hoc signed builds are refused by UNUserNotificationCenter
        // ("Notifications are not allowed for this application"), which is
        // every Homebrew --HEAD install. osascript still gets a banner
        // through; it's attributed to Script Editor, which is the price of
        // not having a $99 Developer ID.
        Task.detached {
            _ = ITermFocus.runAppleScript(
                """
                on run argv
                    display notification (item 2 of argv) with title (item 1 of argv)
                end run
                """,
                arguments: [heading, body],
                timeout: 10
            )
        }
    }

    // MARK: - Logging

    nonisolated static func appLog(_ message: String) {
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AgentDeck")
        let url = dir.appendingPathComponent("app.log")
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size > 256 * 1024 {
            let old = dir.appendingPathComponent("app.log.old")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
        let line = "\(Date()) \(message)\n"
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return }
        _ = Data(line.utf8).withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }

    // MARK: - Private

    private static let bundledHelperHash: String? = {
        bundledHelperURL.flatMap { HelperSync.sha256(of: $0) }
    }()
    private var stableHashCache: (mtime: Date, size: Int, hash: String)?
    /// Whether the stable helper is from a newer AgentDeck, for the hash
    /// cached above; nil until asked. Running the helper is a subprocess,
    /// so it happens once per helper change, not on every reload.
    private var stableIsNewerCache: (hash: String, newer: Bool)?
    private var titleFetchGeneration = 0
    private var codexThreadGeneration = 0
    /// Codex thread ids an originator read was started for.
    private var codexOriginatorsAttempted: Set<String> = []
    /// When the Codex thread cache was read — see `ModelSource.codex`.
    private var codexThreadsLoadedAt: Date?
    private var claudeModelGeneration = 0
    private let codexUsage = CodexUsage.Reader()
    /// Serial: the Codex reader keeps a per-file cache and isn't
    /// thread-safe, and in-order loads mean the last result is the newest.
    private let usageQueue = DispatchQueue(label: "AgentDeck.usage")
    /// Claude session id → the transcript mtime+size the model came from, so
    /// an unchanged (often multi-megabyte) transcript is never re-read.
    private var claudeModelFingerprints: [String: String] = [:]
    /// Claude session ids a transcript read has been attempted for, whether
    /// or not one was found.
    private var claudeModelsAttempted: Set<String> = []
    private var reloadDebounce: Timer?
    /// pid → owning .app bundle (nil inner value = walked, none found).
    private var owningAppCache: [Int32: String?] = [:]
    /// Cache of installer.isInstalled(provider:) keyed by the config file's
    /// mtime+size — avoids a full JSON parse of settings.json/hooks.json on
    /// every reload (dozens/minute under load).
    private var hookInstallCache: [URL: (mtime: Date, size: Int, installed: Bool)] = [:]
    /// The openGeneration in which a transient footer message became visible,
    /// so it clears one open later rather than before it's ever shown.
    private var messageShownAtGen: Int?

    private func noteMessageChanged() {
        messageShownAtGen = popoverVisible ? openGeneration : nil
    }

    private func stableHelperHash() -> String? {
        let path = Self.helperURL.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let mtime = attrs[.modificationDate] as? Date,
              let size = (attrs[.size] as? NSNumber)?.intValue
        else { return nil }
        if let cached = stableHashCache, cached.mtime == mtime, cached.size == size {
            return cached.hash
        }
        guard let hash = HelperSync.sha256(of: Self.helperURL) else { return nil }
        stableHashCache = (mtime, size, hash)
        return hash
    }

    private func refreshHealth() {
        var helperOK = FileManager.default.isExecutableFile(atPath: Self.helperURL.path)
        if helperOK, let bundledHash = Self.bundledHelperHash {
            let stableHash = stableHelperHash()
            helperOK = stableHash == bundledHash
            // A newer AgentDeck's helper is healthy, not stale: this build
            // deliberately leaves it in place (see HelperSync.Decision).
            if !helperOK, let stableHash {
                if stableIsNewerCache?.hash != stableHash {
                    let decision = HelperSync.decide(
                        bundledHash: bundledHash, stableHash: stableHash,
                        bundledVersion: AgentDeckVersion.current,
                        stableVersion: { HelperSync.reportedVersion(of: Self.helperURL) })
                    stableIsNewerCache = (stableHash, decision == .keepNewer)
                }
                helperOK = stableIsNewerCache?.newer == true
            }
        }
        helperInstalled = helperOK
        let installer = HookInstaller(helperPath: Self.helperURL.path)
        iTermRunning = NSWorkspace.shared.runningApplications
            .contains { $0.bundleIdentifier == "com.googlecode.iterm2" }
        // Policy is a handful of small files; re-read on each health check
        // so an admin change shows without a relaunch.
        let policy = ClaudePolicy.load()
        if policy != claudePolicy { claudePolicy = policy }
        var statuses: [Provider: HookStatus] = [:]
        for provider in Provider.allCases {
            guard let url = HookInstaller.configURL(for: provider) else { continue }
            statuses[provider] = HookStatus.status(
                for: provider,
                installed: cachedIsInstalled(installer, provider: provider, in: url),
                policy: policy,
                applicable: provider.spec.applicability.isApplicable())
        }
        if statuses != hookStatus { hookStatus = statuses }
        let tee = StatusLineTee(helperPath: Self.helperURL.path)
        var tees: [Provider: StatusLineTee.Status] = [:]
        var activity: [Provider: StatusLineTee.Activity] = [:]
        for provider in StatusLineTee.providers {
            tees[provider] = tee.status(for: provider, policy: policy)
            activity[provider] = tee.activity(for: provider)
        }
        if tees != teeStatus { teeStatus = tees }
        if activity != teeActivity { teeActivity = activity }
        iTermInstalled = NSWorkspace.shared
            .urlForApplication(withBundleIdentifier: "com.googlecode.iterm2") != nil
    }

    /// isInstalled parses the whole config file; cache the result until the
    /// file's mtime+size changes.
    private func cachedIsInstalled(
        _ installer: HookInstaller, provider: Provider, in url: URL
    ) -> Bool {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mtime = attrs?[.modificationDate] as? Date ?? .distantPast
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? -1
        if let c = hookInstallCache[url], c.mtime == mtime, c.size == size {
            return c.installed
        }
        let installed = installer.isInstalled(provider: provider, in: url)
        hookInstallCache[url] = (mtime, size, installed)
        return installed
    }

    /// The running iTerm, by bundle id: its pid and launch time say which
    /// run a window id belongs to.
    private static func currentITermRun() -> ITermRun? {
        NSWorkspace.shared.runningApplications
            .first { $0.bundleIdentifier == "com.googlecode.iterm2" }
            .map { ITermRun(pid: $0.processIdentifier, launched: $0.launchDate) }
    }

    /// Lists iTerm's panes again, unless a listing is already running, in
    /// which case one follow-up runs after it.
    private func refreshTerminalTitles() {
        if listingSchedule.request() { startListing() }
    }

    private func startListing() {
        guard let run = Self.currentITermRun() else {
            Self.appLog("titles: iTerm not running; skipping fetch")
            forgetPlaces(ifNot: nil)
            if listingSchedule.finished() { startListing() }
            return
        }
        // a restarted iTerm reuses window ids: places from the old run must
        // not answer for the new one
        forgetPlaces(ifNot: run)
        titleFetchGeneration += 1
        let generation = titleFetchGeneration
        Task.detached {
            let outcome = ITermFocus.fetchSessionNames()
            let codexTTYs = ProcessTree.codexCLITTYs()
            let list: ITermFocus.SessionList?
            switch outcome {
            case .success(let raw):
                list = ITermFocus.parseSessionList(raw)
                Self.appLog("titles: fetched \(list?.names.count ?? 0) session titles, "
                            + "\(list?.guidByTTY.count ?? 0) ttys, \(list?.placeByGUID.count ?? 0) places"
                            + (list?.complete == true ? "" : " (partial: kept earlier panes)"))
            case .failure(let err):
                Self.appLog("titles: fetch FAILED: \(err)")
                list = nil  // keep prior titles on failure
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { if self.listingSchedule.finished() { self.startListing() } }
                // the same iTerm before and after: a listing taken across a
                // restart can't be told apart from the new run's
                let now = Self.currentITermRun()
                guard now == run else {
                    // iTerm quit or restarted during the listing: its places
                    // are void, and the new run needs a listing of its own
                    self.forgetPlaces(ifNot: now)
                    if now != nil { _ = self.listingSchedule.request() }
                    return
                }
                guard let fetched = list, generation == self.titleFetchGeneration else { return }
                // A complete listing is authoritative, even an empty one —
                // those sessions are gone. A partial one says nothing about
                // the panes it missed (it once reported 14 of 31 and the rest
                // stopped focusing), so it's laid over the last listing, and
                // one more is asked for unless the last was partial too.
                let list: ITermFocus.SessionList
                if fetched.complete {
                    list = fetched
                } else {
                    list = fetched.merged(over: self.lastListing ?? ITermFocus.SessionList())
                    if self.lastListing?.complete != false { _ = self.listingSchedule.request() }
                }
                self.lastListing = list
                self.terminalTitles = list.names
                self.paneByTTY = list.guidByTTY
                self.placeByGUID = self.bootID.map {
                    run.places(list.placeByGUID, bootID: $0)
                } ?? [:]
                self.codexCLITTYs = codexTTYs
                self.nameAgyTabs()
                // a session opened since the last listing gets its place
                // now, not at the next reload it may not live to see. A
                // reload, not a re-record of the last one's rows: the record
                // counts a session missing twice as closed, and replaying the
                // same view would be a second miss nobody observed.
                self.reload()
            }
        }
    }

    /// Only the places: window ids mean nothing in another iTerm run. The
    /// tty map and titles stay until a listing replaces them, as before:
    /// emptying `paneByTTY` would turn a session known to run outside iTerm
    /// into an unknown one, which restore would then open in iTerm.
    private func forgetPlaces(ifNot run: ITermRun?) {
        guard iTermRun != run else { return }
        iTermRun = run
        placeByGUID = [:]
        // nothing from another run may fill a partial listing's gaps
        lastListing = nil
    }

    private func watchDirectory() {
        dirWatcher?.cancel()
        dirWatcher = nil
        let fd = open(store.directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .revoke],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            if !FileManager.default.fileExists(atPath: self.store.directory.path) {
                try? FileManager.default.createDirectory(
                    at: self.store.directory, withIntermediateDirectories: true
                )
                self.watchDirectory()
            }
            self.scheduleReload()  // debounced: hook-write storms coalesce
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        dirWatcher = source
    }

    /// Called from the sweep tick: if the watcher ever died (open() failure,
    /// dir vanished), keep trying to re-arm instead of degrading to
    /// 15s-polling forever.
    private func ensureWatching() {
        guard dirWatcher == nil, !readOnly else { return }
        try? FileManager.default.createDirectory(
            at: store.directory, withIntermediateDirectories: true
        )
        watchDirectory()
    }

    /// Run unbundled — the --render-popover harness from .build — the
    /// standard defaults are a different, stale domain named after the
    /// executable, and renders showed every finished session as
    /// unacknowledged. Read the app's own.
    private static var appDefaults: UserDefaults {
        Bundle.main.bundleIdentifier == nil
            ? (UserDefaults(suiteName: "com.tonyhoang.agentdeck") ?? .standard)
            : .standard
    }

    private func loadAcks() {
        guard let stored = Self.appDefaults.dictionary(forKey: Self.acksDefaultsKey)
        else { return }
        acks = stored.compactMapValues { value in
            (value as? Double).map { Date(timeIntervalSince1970: $0) }
        }
    }

    private func saveAcks() {
        let liveKeys = Set(sessions.map(\.key))
        acks = acks.filter { liveKeys.contains($0.key) || $0.value.timeIntervalSinceNow > -86400 }
        UserDefaults.standard.set(
            acks.mapValues { $0.timeIntervalSince1970 }, forKey: Self.acksDefaultsKey
        )
    }
}

// MARK: - Workspaces

struct MissingFolder: Identifiable, Equatable {
    var entry: WorkspaceEntry
    /// The named workspace it came from, if any.
    var workspaceID: String?
    /// The same session can be missing from two workspaces; each is its own
    /// repair, saved back to its own workspace.
    var id: String { "\(workspaceID ?? "-")|\(entry.key)" }
}

struct RestoreOffer: Identifiable, Equatable {
    var bootID: String
    var isBeforeRestart: Bool
    var closedAt: Date
    var entries: [WorkspaceEntry]
    var id: String { "\(bootID)-\(closedAt.timeIntervalSince1970)" }

    var title: String {
        let when = closedAt.formatted(
            date: Calendar.current.isDateInToday(closedAt) ? .omitted : .abbreviated,
            time: .shortened)
        return isBeforeRestart ? "Before restart, \(when)" : "Closed \(when)"
    }
}

extension SessionsModel {
    func workspaceEntry(for s: SessionSnapshot, now: Date = Date()) -> WorkspaceEntry? {
        WorkspaceCapture.entry(
            for: s,
            registry: s.provider == .claude ? claudeLiveSessions[s.sessionId] : nil,
            transcriptSessionKind: claudeSessionKinds[s.sessionId],
            transcriptEntrypoint: claudeEntrypoints[s.sessionId],
            codexName: codexNames[s.sessionId],
            parkedWindow: parkedWindows[s.key]?.entry,
            terminal: terminalLocation(of: s),
            place: paneGUID(of: s).flatMap { placeByGUID[$0] },
            now: now)
    }

    private func observeAgyPresence(listed: [AntigravityState.Presence]?, sweep: Bool) -> AgyPresence {
        guard let listed else { return .unknown }
        let held = Set(listed.map(\.conversationId))
        let directory = AgyPresence.presenceDirectory()
        func resolve() -> AgyPresence {
            var paths: [Int32: [String]?] = [:]
            for pid in agyPids ?? [] { paths[pid] = ProcessTree.agyLockPaths(of: pid) }
            return AgyPresence.resolve(held: held, lockPaths: paths, presenceDirectory: directory)
        }
        if held.isEmpty { agyPids = nil; agyHolderMisses = []; return resolve() }
        let walked = sweep || agyPids == nil
        if walked { agyPids = ProcessTree.agyPids(); agyHolderMisses = [] }
        var presence = resolve()
        // a holder the cached list doesn't know: an agy started since
        let unexplained = held.subtracting(presence.holderOf.keys).subtracting(presence.ambiguous)
        if walked {
            agyHolderMisses = unexplained
        } else if !unexplained.isEmpty, !unexplained.isSubset(of: agyHolderMisses) {
            agyPids = ProcessTree.agyPids()
            presence = resolve()
            agyHolderMisses = held.subtracting(presence.holderOf.keys)
        }
        return presence
    }

    /// The held key for this snapshot's conversation, probed now: the locked
    /// re-check before a delete mustn't rely on a scan that's a moment old.
    private func freshAgyHeldKeys(for snapshot: SessionSnapshot) -> Set<String> {
        guard snapshot.provider == .antigravity, let uuid = UUID(uuidString: snapshot.sessionId)
        else { return [] }
        let lock = AntigravityState.defaultDirectory
            .appendingPathComponent("presence/\(uuid.uuidString.lowercased()).lock")
        return AntigravityState.isLockHeld(lock) ? [snapshot.key] : []
    }

    /// Read fresh from the process's open lock files, at the moment of a
    /// click or rename: nil when it may act on this row's pane, else why not
    /// (`AgyPresence.mayAct`).
    private func agyConversationMoved(_ snapshot: SessionSnapshot) -> String? {
        guard snapshot.provider == .antigravity, let pid = snapshot.agentPid else { return nil }
        return Self.agyMayAct(pid: pid, id: snapshot.sessionId,
                              adopted: adoptedAgyPids[snapshot.key] == pid,
                              snapshotAge: Date().timeIntervalSince(snapshot.updatedAt))
            ? nil : "This agy conversation isn't open in that tab any more."
    }

    nonisolated static func agyMayAct(pid: Int32, id: String, adopted: Bool,
                                      snapshotAge: TimeInterval) -> Bool {
        let presence = AgyPresence.presenceDirectory()
        return AgyPresence.mayAct(
            pid: pid, id: id, adopted: adopted, snapshotAge: snapshotAge,
            lockPaths: ProcessTree.agyLockPaths(of: pid), presenceDirectory: presence,
            isHeld: { AntigravityState.isLockHeld(URL(fileURLWithPath: presence + "/" + $0 + ".lock")) })
    }

    /// Gives each agy tab its conversation's title, as the row shows it.
    /// The title goes to iTerm only, as an AppleScript argument: never
    /// logged, typed or stored by AgentDeck (see DECISIONS).
    private func nameAgyTabs() {
        guard !readOnly, !isNamingAgyTabs else { return }
        // forget renames for agy processes that ended; never because a pane
        // listing came back without some panes
        agyTabNames.keepOnly(pids: Set(sessions.compactMap {
            $0.provider == .antigravity ? $0.agentPid : nil
        }))
        var targets: [String: AgyTabNames.Given] = [:]
        var checkFor: [String: (pid: Int32, id: String, adopted: Bool, since: Date)] = [:]
        for row in sessions where row.provider == .antigravity {
            guard let title = agyTitles[row.sessionId], let pid = row.agentPid,
                  let pane = paneGUID(of: row) else { continue }
            targets[pane] = .init(title: title, pid: pid)
            checkFor[pane] = (pid, row.sessionId, adoptedAgyPids[row.key] == pid, row.updatedAt)
        }
        let due = agyTabNames.due(targets)
        guard !due.isEmpty else { return }
        isNamingAgyTabs = true
        Task.detached {
            // each rename checked right before it: a pane whose process
            // switched conversations shows another one now
            let named = due.filter { pane, title in
                if let c = checkFor[pane], !SessionsModel.agyMayAct(
                    pid: c.pid, id: c.id, adopted: c.adopted,
                    snapshotAge: Date().timeIntervalSince(c.since)) { return false }
                return ITermFocus.renameSession(guid: pane, to: title)
            }
            Self.appLog("agy tabs: named \(named.count) of \(due.count)")
            await MainActor.run { [weak self] in
                guard let self else { return }
                for pane in named.keys {
                    if let target = targets[pane] { self.agyTabNames.confirm(pane: pane, as: target) }
                }
                self.isNamingAgyTabs = false
            }
        }
    }

    /// The row's own iTerm pane: the one a hook recorded, else the pane on
    /// its agent's terminal. Not `focusTarget`, which also guesses (a
    /// daemon-run Codex thread matched by title). The pid isn't re-checked
    /// the way a click re-checks it: a place only groups tabs, so a reused
    /// pid costs a wrong grouping, never a wrong focus.
    private func paneGUID(of s: SessionSnapshot) -> String? {
        // the daemon's recorded pane and pid are the daemon's, not the thread's
        if isRunByCodexDaemon(s) { return nil }
        if let recorded = ITermFocus.sessionGUID(from: ownPane(of: s)) { return recorded }
        let registryPid = s.provider == .claude ? claudeLiveSessions[s.sessionId]?.pid : nil
        guard let pid = SessionPipeline.terminalPid(
                for: s, registryPid: registryPid, parkedWindows: parkedWindows),
              let tty = ProcessTree.controllingTTY(of: pid) else { return nil }
        return paneByTTY[tty]
    }

    /// iTerm if a hook recorded a pane or the agent's tty is one of
    /// iTerm's; elsewhere only when iTerm's panes are known and the tty
    /// isn't among them.
    private func terminalLocation(of s: SessionSnapshot) -> WorkspaceCapture.Terminal {
        if ownPane(of: s) != nil { return .iTerm }
        // the registry pid only for a Claude row: it describes Claude
        // sessions, and a Codex id can collide with one
        let registryPid = s.provider == .claude ? claudeLiveSessions[s.sessionId]?.pid : nil
        guard !paneByTTY.isEmpty,
              let pid = SessionPipeline.terminalPid(
                for: s, registryPid: registryPid, parkedWindows: parkedWindows),
              let tty = ProcessTree.controllingTTY(of: pid) else { return .unknown }
        return paneByTTY[tty] != nil ? .iTerm : .elsewhere
    }

    /// Sessions running by the agents' own evidence (see
    /// `RunningEvidence`), from the registry view this reload read.
    var runningEvidence: RunningEvidence {
        RunningEvidence(claudeRegistryLive: Set(claudeLiveSessions.keys).union(claudeHeadlessOnly),
                        presenceLive: presenceLiveKeys, daemonLive: codexDaemonLive,
                        agy: agyPresence)
    }

    func runningKeys(_ rows: [SessionSnapshot]) -> Set<String> {
        runningEvidence.runningKeys(rows: rows)
    }

    var liveWorkspaceEntries: [WorkspaceEntry] {
        let now = Date()
        let running = runningKeys(sessions)
        // a place this boot already recorded fills in for one the latest
        // listing hasn't given (it failed, or iTerm restarted since)
        let known = bootID.flatMap { workspaceStore.loadGeneration(bootID: $0) }
            .map { Dictionary($0.entries.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a }) } ?? [:]
        return sessions.filter { running.contains($0.key) }
            .compactMap { workspaceEntry(for: $0, now: now) }
            .map { entry in known[entry.key].map { entry.keepingPlace(of: $0) } ?? entry }
    }

    /// Called on every reload; the store writes only when something changed
    /// or a running session's sighting is a minute stale.
    func recordWorkspaceGeneration(_ rows: [SessionSnapshot]) {
        guard !readOnly, let bootID else { return }
        let now = Date()
        let running = runningKeys(rows)
        let live = rows.filter { running.contains($0.key) }
            .compactMap { workspaceEntry(for: $0, now: now) }
        do {
            // a window whose conversation moved to a background job has no
            // row, but it's open: don't record it closed
            let parked = Set(parkedWindows.values.map { SessionKey.make(.claude, $0.entry.sessionId) })
            if try workspaceStore.record(live: live, alsoRunning: parked, bootID: bootID, now: now) {
                refreshWorkspaces()
            }
            lastWorkspaceRecordError = nil
        } catch {
            // Logged when it changes, not per reload: an unreadable file
            // fails every call until someone deals with it.
            let message = "\(error)"
            if message != lastWorkspaceRecordError {
                Self.appLog("workspace: record FAILED: \(message)")
                lastWorkspaceRecordError = message
            }
        }
    }

    /// The current boot's recent closed sets, then each earlier boot's.
    /// Every retained boot stays reachable: offering only the latest meant
    /// that restoring part of a set and rebooting again hid the rest.
    func refreshWorkspaces() {
        let live = runningKeys(sessions)
        let hosted = appHostedCheck(readingTranscripts: false)
        let headless = headlessCheck(readingTranscripts: false)
        let successors = claudeContinuations.successors
        let appHosted: (WorkspaceEntry) -> Bool = { entry in
            hosted(entry) || headless(entry) || WorkspaceRestore.continuesInRunningSession(
                entry, live: live, successor: { successors[$0.sessionId] })
        }
        var offers: [RestoreOffer] = []
        var banner: RestoreOffer?
        let generations = workspaceStore.generations()
        let named = workspaceStore.named()
        // named sets too: their "N open" follows a conversation that moved
        loadContinuationsAsync(generations.flatMap(\.entries) + named.flatMap(\.entries))
        let ordered = generations.filter { $0.bootID == bootID }
            + generations.filter { $0.bootID != bootID }
        for generation in ordered {
            let finished = generation.bootID != bootID
            func offer(_ set: RestoreSet) -> RestoreOffer {
                .init(bootID: generation.bootID, isBeforeRestart: finished,
                      closedAt: set.closedAt, entries: set.entries)
            }
            offers += generation.restoreSets(
                live: live, finished: finished, excluding: appHosted).map(offer)
            // The banner picks from every set of the latest earlier boot,
            // not just the few the menu shows.
            if finished, banner == nil {
                banner = generation.restoreSets(
                    live: live, finished: true, limit: .max, excluding: appHosted)
                    .max { $0.entries.count < $1.entries.count }
                    .map(offer)
            }
        }
        if offers != restoreOffers { restoreOffers = offers }
        if banner != bannerOffer { bannerOffer = banner }
        if named != namedWorkspaces { namedWorkspaces = named }
    }

    /// Transcript reads, so off the main thread; refreshes the offers when
    /// they found something new.
    private func loadContinuationsAsync(_ entries: [WorkspaceEntry]) {
        guard !readOnly else { return }
        guard !isLoadingContinuations else {
            queuedContinuationEntries = entries
            return
        }
        isLoadingContinuations = true
        var continuations = claudeContinuations
        Task.detached {
            continuations.update(entries)
            let result = continuations
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isLoadingContinuations = false
                let changed = result.successors != self.claudeContinuations.successors
                    || result.headless != self.claudeContinuations.headless
                self.claudeContinuations = result
                if changed { self.refreshWorkspaces() }
                if let queued = self.queuedContinuationEntries {
                    self.queuedContinuationEntries = nil
                    self.loadContinuationsAsync(queued)
                }
            }
        }
    }

    /// The largest set from the most recent earlier boot, offered at the
    /// top of the list until restored or dismissed — once per boot. The
    /// largest, not the newest: a quick session after quitting iTerm and
    /// before rebooting is newer than the thirty that matter.
    var launchRestoreOffer: RestoreOffer? {
        guard UserDefaults.standard.string(forKey: Self.dismissedRestoreOfferKey) != bootID
        else { return nil }
        return bannerOffer
    }

    /// Whether a remembered session runs inside an app, from the evidence
    /// at hand: the live row's host, a transcript entrypoint already read,
    /// the folder. `readingTranscripts` also reads the entry's transcript
    /// when nothing cached says — done at restore time only, not for every
    /// offer refresh; an offer can still list a non-scratch Desktop session
    /// captured by an older build, which the restore then skips.
    func appHostedCheck(readingTranscripts: Bool) -> (WorkspaceEntry) -> Bool {
        let hosts = Dictionary(
            sessions.map { ($0.key, effectiveHost(for: $0)) }, uniquingKeysWith: { a, _ in a })
        let entrypoints = claudeEntrypoints
        return { entry in
            let entrypoint = entrypoints[entry.sessionId]
            if ClaudeDesktop.isAppHosted(
                entry, liveHost: hosts[entry.key], transcriptEntrypoint: entrypoint) {
                return true
            }
            guard readingTranscripts, entry.provider == .claude, entrypoint == nil,
                  hosts[entry.key] == nil,
                  let url = ClaudeTranscript.url(sessionId: entry.sessionId, projectPath: entry.cwd)
            else { return false }
            // a short tail: any recent assistant turn carries the entrypoint
            let read = ClaudeTranscript.latest(at: url, tailBytes: 64 * 1024)?.entrypoint
            return ClaudeDesktop.isAppHosted(entry, liveHost: nil, transcriptEntrypoint: read)
        }
    }

    /// Whether a remembered session last ran headless (see `HeadlessRun`),
    /// from the transcripts already read for continuations and the Codex
    /// originators. `readingTranscripts` reads a Claude transcript nothing
    /// has read yet, at restore time only, as `appHostedCheck` does.
    func headlessCheck(readingTranscripts: Bool) -> (WorkspaceEntry) -> Bool {
        let claudeHeadless = claudeContinuations.headless
        let originators = codexOriginators
        let read = claudeContinuations.headless.union(claudeContinuations.successors.keys)
        return { entry in
            if HeadlessRun.isHeadless(entry, claudeHeadless: claudeHeadless,
                                      codexOriginators: originators) {
                return true
            }
            guard readingTranscripts, entry.provider == .claude, !read.contains(entry.sessionId),
                  let url = ClaudeTranscript.url(sessionId: entry.sessionId, projectPath: entry.cwd)
            else { return false }
            let reading = ClaudeTranscript.latest(at: url, tailBytes: 64 * 1024)
            return HeadlessRun.isHeadless(entrypoint: reading?.entrypoint,
                                          sessionKind: reading?.sessionKind)
        }
    }

    func dismissLaunchRestoreOffer() {
        UserDefaults.standard.set(bootID, forKey: Self.dismissedRestoreOfferKey)
        objectWillChange.send()
    }

    func openCount(of entries: [WorkspaceEntry]) -> Int {
        let live = runningKeys(sessions)
        let successors = claudeContinuations.successors
        return entries.filter {
            WorkspaceRestore.isOpen($0, live: live, successor: { successors[$0.sessionId] })
        }.count
    }

    /// One entry, read fresh from disk — for use off the main thread, right
    /// before a launch and in the confirmation after it.
    nonisolated static func isRunning(_ entry: WorkspaceEntry) -> Bool {
        RunningEvidence.reading(
            for: entry.provider,
            claudeLive: { Set(ClaudeSessionRegistry.liveSessions().keys) },
            agy: { AgyPresence.observe(pids: ProcessTree.agyPids()) },
            codexDaemonThreads: { ProcessTree.codexDaemonOpenThreads() }
        ).isRunning(entry, snapshot: SnapshotStore().load(key: entry.key))
    }

    /// A reservation ends when its session is seen running. Nothing expires
    /// it on a timer: a tab stuck at a trust prompt for an hour is still a
    /// tab that will start this conversation once answered, so launching
    /// it again would make two.
    func releaseConfirmedRestores(_ rows: [SessionSnapshot]) {
        guard !readOnly else { return }
        let reserved = workspaceStore.reservations()
        guard !reserved.isEmpty || !pendingRestores.isEmpty else { return }
        // a Codex session resumed by a restore runs no hook until its first
        // message; its process is the evidence. Scanned only while one is
        // reserved, not on every reload.
        let running = runningEvidence.runningKeys(rows: rows, scanning: Set(reserved.keys))
        let confirmed = Set(reserved.keys).intersection(running)
        do {
            try workspaceStore.releaseReservations(confirmed)
        } catch {
            Self.appLog("restore: releasing reservations FAILED: \(error)")
        }
        let pending = reserved.keys.filter { !running.contains($0) }.sorted()
        if pending != pendingRestores { pendingRestores = pending }
    }

    /// The user's say-so that the pending sessions aren't coming: they
    /// checked iTerm. Clears the reservations so they can be restored.
    func clearPendingRestores() {
        do {
            try workspaceStore.releaseReservations(Set(pendingRestores))
        } catch {
            installMessage = "Couldn't clear: \(error.localizedDescription)"
        }
        pendingRestores = []
        refreshWorkspaces()
    }

    /// Brings forward the tab of the first pending session whose process is
    /// running, which is usually sitting at a prompt (folder trust, sign-in)
    /// that keeps the session from starting. Its process carries the id
    /// (`claude --resume <id>`), so it's found before any hook reports it.
    func showPendingRestore() {
        let pending = pendingRestores.compactMap(SessionKey.split)
        let panes = paneByTTY
        // agy by the lock holder: the id it was started with can go stale
        let agyHolders = agyPresence.holderOf
        Task { @MainActor in
            let guid = await Task.detached { () -> String? in
                let byProvider = Dictionary(grouping: pending.filter { $0.provider != .antigravity },
                                            by: \.provider)
                    .mapValues { Set($0.map { $0.sessionId.lowercased() }) }
                var pids: [String: pid_t] = [:]
                for (provider, id) in pending where provider == .antigravity {
                    if let holder = agyHolders[id.lowercased()] {
                        pids[SessionKey.make(provider, id.lowercased())] = holder
                    }
                }
                for (provider, ids) in byProvider {
                    for (id, pid) in ProcessTree.sessionPids(provider: provider, ids: ids) {
                        pids[SessionKey.make(provider, id)] = pid
                    }
                }
                for (provider, id) in pending {
                    guard let pid = pids[SessionKey.make(provider, id.lowercased())],
                          let tty = ProcessTree.controllingTTY(of: pid),
                          let guid = panes[tty] else { continue }
                    return guid
                }
                return nil
            }.value
            guard let guid else {
                installMessage = "None of them is running in an iTerm tab. "
                    + "Clear them to be able to restore them again."
                return
            }
            onRequestClose?()
            let result = await Task.detached { ITermFocus.focusViaAppleScript(guid: guid) }.value
            if result != "focused" { focusProblem = SessionsModel.describeFocusFailure(result) }
        }
    }

    /// Labels for the pending keys, from whatever offer or workspace knows them.
    var pendingRestoreLabels: [String] {
        let known = restoreOffers.flatMap(\.entries) + namedWorkspaces.flatMap(\.entries)
            + launchedRestoreEntries
        return pendingRestores.map { key in
            known.first { WorkspaceRestore.canonical($0).key == key }?.label ?? key
        }
    }

    func restore(_ entries: [WorkspaceEntry], fromWorkspace workspaceID: String? = nil,
                 dismissesLaunchOffer: Bool = false) {
        guard !readOnly else { return }
        guard !isRestoring else {
            installMessage = "A restore is already running."
            return
        }
        guard iTermInstalled else {
            installMessage = "Restore opens sessions in iTerm2, which isn't installed."
            return
        }
        let threads = codexThreads
        let facts = WorkspaceRestore.Facts(
            live: runningKeys(sessions),
            inFlight: Set(workspaceStore.reservations().keys),
            conversationExists: { entry in
                // Codex's display cache answers a hit for free; it can be
                // stale, so a miss is checked against the database itself
                if entry.provider == .codex, threads[entry.sessionId] != nil { return true }
                return entry.provider.spec.conversationExists(entry)
            },
            refusedPermissionModes: claudePolicy.refusedPermissionModes,
            appHosted: appHostedCheck(readingTranscripts: true),
            headless: headlessCheck(readingTranscripts: true),
            successor: { entry in
                ClaudeTranscript.url(sessionId: entry.sessionId, projectPath: entry.cwd)
                    .flatMap { ClaudeTranscript.continuedIn(at: $0) }
            }
        )
        let plan = WorkspaceRestore.plan(entries, facts: facts)
        if !plan.launches.isEmpty { launchedRestoreEntries = plan.launches.map(\.entry) }
        // each missing folder remembers which named workspace it came from,
        // so locating it later saves into that workspace and no other
        let requested = Set(entries.map { WorkspaceRestore.canonical($0).key })
        missingFolders = missingFolders.filter {
            !(requested.contains($0.entry.key) && $0.workspaceID == workspaceID)
        } + plan.skipped.filter { $0.reason == .missingDirectory }.map {
            MissingFolder(entry: $0.entry, workspaceID: workspaceID)
        }
        for (entry, reason) in plan.skipped {
            Self.appLog("restore: skip \(entry.key) \(reason.phrase)")
        }
        guard !plan.launches.isEmpty else {
            installMessage = plan.skipped.isEmpty
                ? "Nothing to restore."
                : "Nothing to restore. " + WorkspaceRestore.describeSkips(plan.skipped)
            return
        }
        // Reserve before launching, atomically against any other copy of
        // the app: only what this call is granted gets launched.
        let granted: Set<String>
        do {
            granted = try workspaceStore.reserve(plan.launches.map(\.entry.key))
        } catch {
            installMessage = "Couldn't start the restore: \(error.localizedDescription)"
            return
        }
        var skippedAll = plan.skipped
        for launch in plan.launches where !granted.contains(launch.entry.key) {
            skippedAll.append((launch.entry, .alreadyRestoring))
        }
        let launches = plan.launches.filter { granted.contains($0.entry.key) }
        guard !launches.isEmpty else {
            installMessage = "Nothing to restore. " + WorkspaceRestore.describeSkips(skippedAll)
            return
        }
        // bumped only for a restore that launches something, so a no-op
        // click can't silence an earlier restore's confirmation
        restoreGeneration += 1
        isRestoring = true
        let generation = restoreGeneration
        let total = launches.count
        installMessage = "Restoring \(total) session\(total == 1 ? "" : "s")…"
        if popoverVisible { onRequestClose?() }
        let skipped = skippedAll
        // A thread of its own rather than a detached task: the executor
        // sleeps between launches and batches for up to a minute or two,
        // which would park one of the few threads Swift's concurrency pool
        // shares with title fetches and transcript reads.
        let worker = Thread {
            var done = 0
            let outcomes = WorkspaceRestore.execute(
                launches,
                // read fresh, right before each launch: the click may have
                // raced a session coming back some other way
                stillWanted: { !SessionsModel.isRunning($0) },
                // let each batch come up before starting the next, but
                // never wait on it for long: a tab stuck at a prompt
                // mustn't hold up the rest
                awaitBatch: { batch in
                    let deadline = Date().addingTimeInterval(10)
                    while Date() < deadline, !batch.allSatisfy(SessionsModel.isRunning) {
                        Thread.sleep(forTimeInterval: 0.5)
                    }
                },
                progress: { entry, outcome in
                    SessionsModel.appLog("restore: \(entry.key) \(outcome)")
                    done += 1
                    let count = done
                    Task { @MainActor [weak self] in
                        guard let self, generation == self.restoreGeneration,
                              self.isRestoring else { return }
                        self.installMessage = "Restoring… \(count) of \(total)"
                    }
                }
            )
            DispatchQueue.main.async { [weak self] in
                self?.finishRestore(launches: launches, outcomes: outcomes, skipped: skipped,
                                    dismissesLaunchOffer: dismissesLaunchOffer,
                                    generation: generation)
            }
        }
        worker.name = "AgentDeck restore"
        worker.start()
    }

    private func finishRestore(
        launches: [WorkspaceRestore.Launch], outcomes: [String: WorkspaceRestore.Outcome],
        skipped: [(entry: WorkspaceEntry, reason: WorkspaceRestore.SkipReason)],
        dismissesLaunchOffer: Bool, generation: Int
    ) {
        isRestoring = false
        let report = RestoreReport(launches: launches, outcomes: outcomes, skipped: skipped)
        do {
            try workspaceStore.releaseReservations(report.release)
        } catch {
            Self.appLog("restore: releasing reservations FAILED: \(error)")
        }
        if dismissesLaunchOffer, !report.typed.isEmpty { dismissLaunchRestoreOffer() }
        installMessage = report.startedMessage
        reload()
        refreshWorkspaces()
        guard !report.typed.isEmpty else { return }
        // "Started" means the text was typed; whether each conversation is
        // actually running is only known once its registry entry appears.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            Task.detached {
                let notRunning = report.typed.filter { !SessionsModel.isRunning($0) }
                // running, but stopped at a question in its tab
                let live = ClaudeSessionRegistry.liveSessions()
                let awaiting = report.typed.filter { entry in
                    entry.provider == .claude
                        && (live[entry.sessionId]?.waitingFor?.lowercased().contains("dialog") ?? false)
                }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    Self.appLog("restore: \(report.typed.count - notRunning.count)/"
                                + "\(report.typed.count) confirmed running")
                    self.reload()
                    // a newer restore's messages win over this one's
                    guard generation == self.restoreGeneration else { return }
                    self.installMessage = report.confirmationMessage(
                        notRunning: notRunning, awaitingConfirmation: awaiting,
                        homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path)
                }
            }
        }
    }

    /// Picks where a moved project now lives and restores the session
    /// there. Resuming works from any directory — the conversation is
    /// found by id — and the session adopts the folder it's started in.
    func locateFolder(_ missing: MissingFolder) {
        if popoverVisible { onRequestClose?() }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let entry = missing.entry
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.prompt = "Restore Here"
            panel.message = "Where is the folder for “\(entry.label)” now? "
                + "It used to be \(entry.cwd)."
            panel.directoryURL = Self.nearestExistingAncestor(of: entry.cwd)
            let response = panel.runModal()
            NSApp.deactivate()
            guard response == .OK, let url = panel.url else { return }
            var moved = entry
            moved.cwd = url.path
            // changed in place under the lock, so another copy's change to
            // the same workspace isn't overwritten
            if let id = missing.workspaceID {
                do {
                    try self.workspaceStore.updateNamed(id: id) { workspace in
                        for i in workspace.entries.indices
                        where WorkspaceRestore.canonical(workspace.entries[i]).key == entry.key {
                            workspace.entries[i].cwd = url.path
                        }
                    }
                } catch {
                    Self.appLog("workspace: relocation save FAILED: \(error)")
                }
            }
            self.restore([moved], fromWorkspace: missing.workspaceID)
        }
    }

    func dismissMissingFolder(_ missing: MissingFolder) {
        missingFolders.removeAll { $0.id == missing.id }
    }

    func dismissMissingFolders() {
        missingFolders = []
    }

    nonisolated static func nearestExistingAncestor(of path: String) -> URL {
        var url = URL(fileURLWithPath: path)
        while url.path != "/" && !FileManager.default.fileExists(atPath: url.path) {
            url.deleteLastPathComponent()
        }
        return url
    }

    func promptSaveWorkspace() {
        let entries = liveWorkspaceEntries
        guard !entries.isEmpty else {
            installMessage = "No open sessions to save."
            return
        }
        if popoverVisible { onRequestClose?() }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Save \(entries.count) open session\(entries.count == 1 ? "" : "s") as a workspace"
            alert.informativeText = "Restoring it later resumes each conversation in its folder."
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
            field.placeholderString = "Workspace name"
            alert.accessoryView = field
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            let response = alert.runModal()
            NSApp.deactivate()
            guard response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            do {
                let saved = try self.workspaceStore.save(
                    NamedWorkspace(name: name, savedAt: Date(), entries: entries))
                self.installMessage = "Saved “\(saved)” (\(entries.count) sessions)."
            } catch {
                self.installMessage = "Couldn't save workspace: \(error.localizedDescription)"
            }
            self.refreshWorkspaces()
        }
    }

    func confirmDeleteWorkspace(_ workspace: NamedWorkspace) {
        if popoverVisible { onRequestClose?() }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Delete workspace “\(workspace.name)”?"
            alert.informativeText = "This removes the saved list only. No session is closed."
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            let response = alert.runModal()
            NSApp.deactivate()
            guard response == .alertFirstButtonReturn else { return }
            do {
                try self.workspaceStore.deleteNamed(id: workspace.id)
            } catch {
                self.installMessage = "Couldn't delete: \(error.localizedDescription)"
            }
            self.refreshWorkspaces()
        }
    }
}
