import Foundation

/// Turns remembered sessions into launches. Deciding is pure and tested;
/// the app only gathers the facts and runs what comes back (the
/// `SessionPipeline` precedent).
public enum WorkspaceRestore {
    public enum SkipReason: Equatable, Sendable {
        case alreadyOpen
        /// Launched by an earlier restore and not yet visible as running.
        case alreadyRestoring
        case missingDirectory
        /// Relative, or containing a control character. The command is
        /// typed into a terminal, where a control character is a keystroke
        /// — Ctrl-U erases the line — so no amount of shell quoting makes
        /// one safe.
        case unusableDirectory
        case missingConversation
        /// Not a session UUID. Resuming by anything else opens an
        /// interactive picker or searches by name, which is the failure
        /// restore exists to prevent.
        case invalidSessionId
        /// Runs inside an app (a Claude Desktop session). It has no
        /// terminal to come back to, and resuming it in iTerm would fork
        /// the conversation away from the app showing it.
        case appHosted
        /// Last ran headless (`claude -p`, `codex exec`; see HeadlessRun).
        /// Recorded by builds that didn't know; there was no tab to bring
        /// back.
        case headless

        public var phrase: String {
            switch self {
            case .alreadyOpen: return "already open"
            case .alreadyRestoring: return "already restoring"
            case .missingDirectory: return "folder missing"
            case .unusableDirectory: return "unusable folder path"
            case .missingConversation: return "conversation not found"
            case .invalidSessionId: return "no session id"
            case .appHosted: return "runs inside an app"
            case .headless: return "ran without a terminal"
            }
        }
    }

    public struct Launch: Equatable, Sendable {
        public var entry: WorkspaceEntry
        /// Typed into a fresh login shell, which does the parsing.
        public var commandLine: String
    }

    public struct Plan: Equatable, Sendable {
        public var launches: [Launch] = []
        public var skipped: [(entry: WorkspaceEntry, reason: SkipReason)] = []

        public static func == (a: Plan, b: Plan) -> Bool {
            a.launches == b.launches
                && a.skipped.map(\.entry) == b.skipped.map(\.entry)
                && a.skipped.map(\.reason) == b.skipped.map(\.reason)
        }
    }

    /// What has to be true about the machine, gathered by the caller.
    public struct Facts {
        /// Session keys running now.
        public var live: Set<String>
        public var inFlight: Set<String>
        public var directoryExists: (String) -> Bool
        /// nil = can't tell (e.g. Codex's database unreadable); the launch
        /// goes ahead rather than being refused on missing evidence.
        public var conversationExists: (WorkspaceEntry) -> Bool?
        /// Permission modes the organization's policy refuses.
        public var refusedPermissionModes: Set<String>
        /// The entry's current evidence says it runs inside an app. Asked
        /// at plan time, not only at capture: records are append-only and
        /// already hold Desktop sessions captured by older builds, and a
        /// session can be captured while its host is still unknown. The
        /// default uses the evidence an entry carries itself (its folder).
        public var appHosted: (WorkspaceEntry) -> Bool
        /// The entry's latest evidence says it ran headless. The latest,
        /// not any: a conversation continued in a terminal afterwards is an
        /// ordinary session again.
        public var headless: (WorkspaceEntry) -> Bool
        /// The session this one continued in, if any (see
        /// `ClaudeTranscript.continuedIn`).
        public var successor: (WorkspaceEntry) -> String?

        public init(
            live: Set<String>, inFlight: Set<String> = [],
            directoryExists: @escaping (String) -> Bool = WorkspaceRestore.isEnterableDirectory,
            conversationExists: @escaping (WorkspaceEntry) -> Bool?,
            refusedPermissionModes: Set<String> = [],
            appHosted: @escaping (WorkspaceEntry) -> Bool = {
                ClaudeDesktop.isAppHosted($0, liveHost: nil, transcriptEntrypoint: nil)
            },
            headless: @escaping (WorkspaceEntry) -> Bool = { _ in false },
            successor: @escaping (WorkspaceEntry) -> String? = { _ in nil }
        ) {
            self.appHosted = appHosted
            self.headless = headless
            self.successor = successor
            self.refusedPermissionModes = refusedPermissionModes
            self.live = live
            self.inFlight = inFlight
            self.directoryExists = directoryExists
            self.conversationExists = conversationExists
        }
    }

    static let maxContinuations = 8

    /// The newest session `entry`'s conversation continued in, or `entry`.
    /// A session moved to the background leaves its old id behind in every
    /// saved set; following the link here covers them all with nothing
    /// stored. The chain comes from files, so it's bounded and can't loop.
    public static func latest(_ entry: WorkspaceEntry,
                              successor: (WorkspaceEntry) -> String?) -> WorkspaceEntry {
        guard entry.provider == .claude else { return entry }
        var current = entry
        var seen: Set<String> = [entry.sessionId]
        for _ in 0..<maxContinuations {
            guard let next = successor(current), seen.insert(next).inserted else { break }
            current.sessionId = next
        }
        return current
    }

    /// The entry's conversation is running, under its own id or the newest
    /// one it continued in (a window whose conversation moved to a
    /// background job).
    public static func isOpen(_ entry: WorkspaceEntry, live: Set<String>,
                              successor: (WorkspaceEntry) -> String?) -> Bool {
        live.contains(entry.key) || live.contains(latest(entry, successor: successor).key)
    }

    /// `entry` isn't worth offering: its conversation is still running
    /// under a newer id.
    public static func continuesInRunningSession(_ entry: WorkspaceEntry, live: Set<String>,
                                                 successor: (WorkspaceEntry) -> String?) -> Bool {
        let newest = latest(entry, successor: successor)
        return newest.sessionId != entry.sessionId && live.contains(newest.key)
    }

    public static func plan(_ entries: [WorkspaceEntry], facts: Facts) -> Plan {
        var plan = Plan()
        var seen = Set<String>()
        // canonical ids before any lookup: "ABC…" and "abc…" resume the
        // same conversation, so they must not pass dedupe or the live
        // check as two different sessions
        let current = entries.map(canonical).map { requested -> (WorkspaceEntry, WorkspaceEntry) in
            let newest = latest(requested, successor: facts.successor)
            // the link is only worth following to a conversation that's there
            return (requested, facts.conversationExists(newest) == false ? requested : newest)
        }
        for (requested, entry) in current where seen.insert(entry.key).inserted {
            let reason: SkipReason?
            if UUID(uuidString: entry.sessionId) == nil {
                reason = .invalidSessionId
            } else if !isTypeableDirectory(entry.cwd) {
                reason = .unusableDirectory
            } else if facts.appHosted(entry) {
                reason = .appHosted
            } else if facts.live.contains(entry.key) {
                reason = .alreadyOpen
            } else if facts.inFlight.contains(entry.key) {
                reason = .alreadyRestoring
            } else if facts.headless(entry) {
                reason = .headless
            } else if !facts.directoryExists(entry.cwd) {
                reason = .missingDirectory
            } else if facts.conversationExists(entry) == false {
                reason = .missingConversation
            } else {
                reason = nil
            }
            if let reason {
                // as requested, not as followed: a skip is reported against
                // the saved set, and Locate… rewrites the entry stored there
                plan.skipped.append((requested, reason))
            } else if let line = commandLine(
                for: entry, refusedPermissionModes: facts.refusedPermissionModes) {
                plan.launches.append(Launch(entry: entry, commandLine: line))
            } else {
                plan.skipped.append((requested, .invalidSessionId))
            }
        }
        // after dedupe, so grouping can't change which duplicate is kept
        plan.launches = groupedByWindow(plan.launches)
        return plan
    }

    /// Sessions that shared a window launch together, windows in the order
    /// they first appear and the unplaced ones last, as one group. In a
    /// group: known tabs in order, then unknown, ties by position. With no
    /// places at all this is the order given.
    static func groupedByWindow(_ launches: [Launch]) -> [Launch] {
        var order: [String] = []
        var groups: [String: [(position: Int, launch: Launch)]] = [:]
        var unplaced: [Launch] = []
        for (position, launch) in launches.enumerated() {
            guard let window = launch.entry.window else {
                unplaced.append(launch)
                continue
            }
            if groups[window] == nil { order.append(window) }
            groups[window, default: []].append((position, launch))
        }
        let placed = order.flatMap { window in
            groups[window, default: []].sorted {
                let (a, b) = ($0.launch.entry.tab ?? .max, $1.launch.entry.tab ?? .max)
                return a != b ? a < b : $0.position < $1.position
            }.map(\.launch)
        }
        return placed + unplaced
    }

    /// "Skipped: knowledge-86, research (folder missing); Home-value
    /// (already open)." Names, not just counts, so the user knows which
    /// sessions to bring back by hand.
    public static func describeSkips(
        _ skipped: [(entry: WorkspaceEntry, reason: SkipReason)]
    ) -> String {
        var groups: [(SkipReason, [String])] = []
        for (entry, reason) in skipped {
            if let i = groups.firstIndex(where: { $0.0 == reason }) {
                groups[i].1.append(entry.label)
            } else {
                groups.append((reason, [entry.label]))
            }
        }
        return "Skipped: " + groups.map { reason, labels in
            let shown = labels.prefix(4).joined(separator: ", ")
                + (labels.count > 4 ? " +\(labels.count - 4) more" : "")
            return "\(shown) (\(reason.phrase))"
        }.joined(separator: "; ") + "."
    }

    public static func canonical(_ entry: WorkspaceEntry) -> WorkspaceEntry {
        guard let uuid = UUID(uuidString: entry.sessionId) else { return entry }
        var e = entry
        e.sessionId = uuid.uuidString.lowercased()
        return e
    }

    static func isTypeableDirectory(_ path: String) -> Bool {
        path.hasPrefix("/")
            && !path.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// Claude's `--permission-mode` choices (claude --help, 2.1.302).
    /// Anything else is dropped rather than passed through.
    public static let claudePermissionModes: Set<String> = [
        "acceptEdits", "auto", "bypassPermissions", "manual", "dontAsk", "plan",
    ]

    /// Built from the session id, never from a recorded command. The id
    /// must parse as a UUID; the directory is the only free text, and it is
    /// shell-quoted. The workspace file is effectively an execution
    /// manifest, so this is the whole of what it can make a shell do.
    ///
    /// No `exec`: when the agent exits the pane drops back to a shell
    /// instead of closing. `command` runs the real executable: a shell
    /// alias or function of the same name could otherwise rewrite the
    /// line (add flags, or run something else entirely).
    /// A recorded mode the policy refuses is left off, so the session
    /// starts in the default mode instead of Claude Code refusing to start.
    public static func commandLine(
        for entry: WorkspaceEntry, refusedPermissionModes: Set<String> = []
    ) -> String? {
        switch entry.provider.spec.resume {
        case .shell(let build): return build(entry, refusedPermissionModes)
        case .none: return nil
        }
    }

    /// The safe prefix every resume line starts with: the id as a
    /// lowercased UUID and a quoted `cd`. nil if either is unusable.
    static func resumePrefix(_ entry: WorkspaceEntry) -> (cd: String, id: String)? {
        guard let uuid = UUID(uuidString: entry.sessionId),
              isTypeableDirectory(entry.cwd) else { return nil }
        return ("cd -- \(shellQuote(entry.cwd))", uuid.uuidString.lowercased())
    }

    @Sendable static func claudeCommandLine(
        _ entry: WorkspaceEntry, refusedPermissionModes: Set<String>
    ) -> String? {
        guard let (cd, id) = resumePrefix(entry) else { return nil }
        var line = "\(cd) && command claude --resume \(id)"
        if let mode = entry.permissionMode, claudePermissionModes.contains(mode),
           !refusedPermissionModes.contains(mode) {
            line += " --permission-mode \(mode)"
        }
        return line
    }

    /// Approval flags are not restored: Codex's are spread over several
    /// options with no single recorded mode to map back, and guessing wrong
    /// in the permissive direction is worse.
    @Sendable static func codexCommandLine(
        _ entry: WorkspaceEntry, refusedPermissionModes: Set<String>
    ) -> String? {
        guard let (cd, id) = resumePrefix(entry) else { return nil }
        return "\(cd) && command codex resume \(id)"
    }

    /// No mode flags: agy's hooks report no permission mode, so there is
    /// none to carry back. `command` matters most here — a common alias
    /// adds `--dangerously-skip-permissions`, which a restore must not
    /// silently apply.
    @Sendable static func antigravityCommandLine(
        _ entry: WorkspaceEntry, refusedPermissionModes: Set<String>
    ) -> String? {
        guard let (cd, id) = resumePrefix(entry) else { return nil }
        return "\(cd) && \(tabTitle(entry.cwd)) && command agy --conversation \(id)"
    }

    /// agy sets no terminal title, so a restored tab kept the one the shell
    /// gave the typed line ("cd", from oh-my-zsh's first-word title). This
    /// names it after the folder, as an agy started by hand is. The folder
    /// only: agy's conversation title would end up in shell history.
    static func tabTitle(_ cwd: String, home: String = NSHomeDirectory()) -> String {
        let folder = cwd == home ? "~" : (cwd as NSString).lastPathComponent
        return "printf '\\033]0;%s\\007' \(shellQuote(folder))"
    }

    /// POSIX single-quoting: everything literal, `'` written as `'\''`.
    public static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// `cd` needs search permission, not just existence.
    public static func isEnterableDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
            && isDir.boolValue && access(path, X_OK) == 0
    }

    // MARK: Execution

    public enum Outcome: Equatable, Sendable {
        /// The command was typed into a new pane. Not proof the session
        /// is running: the caller confirms that from the registry.
        case launched
        /// Refused before anything could happen, so retrying is safe.
        case failed(String)
        /// Timed out, or failed somewhere the pane may already exist or
        /// the text may already be typed. Retrying could start the same
        /// conversation twice.
        case uncertain(String)

        var isFailure: Bool {
            if case .failed = self { return true }
            return false
        }
    }

    /// Opens a pane and types the command into its login shell. iTerm's
    /// own `command` parameter is not used: it does not run a shell
    /// (`cd X && …` produced a dead session and a hung script when tried),
    /// whereas the user's shell parses the line exactly as if typed.
    ///
    /// argv: target window id ("" for a new window), command line.
    ///
    /// Reports which side of the typing it got to, because that is what
    /// decides whether a retry is safe: "untyped <code> <message>" if it
    /// failed before anything was typed (at worst an empty tab is left),
    /// "typed <window id>" once the command was sent. Any other outcome —
    /// an error while typing, a timeout — may have sent it. Guessing that
    /// from error text instead couldn't tell which step had failed.
    public static let launchScript = """
    on run argv
        set targetWindow to item 1 of argv
        set cmd to item 2 of argv
        tell application "iTerm2"
            try
                set w to missing value
                if targetWindow is not "" then
                    try
                        set w to (first window whose id is (targetWindow as integer))
                    end try
                end if
                if w is missing value then
                    set w to (create window with default profile)
                    set s to current session of w
                else
                    tell w to set t to (create tab with default profile)
                    set s to current session of t
                end if
            on error m number n
                return "untyped " & n & " " & m
            end try
            tell s to write text cmd
            try
                return "typed " & ((id of w) as text)
            on error
                return "typed "
            end try
        end tell
    end run
    """

    static func classifyLaunch(_ result: ITermFocus.ScriptOutcome) -> (Outcome, window: String?) {
        switch result {
        case .success(let out) where out.hasPrefix("typed"):
            let id = out.dropFirst("typed".count).trimmingCharacters(in: .whitespaces)
            return (.launched, id.isEmpty ? nil : id)
        case .success(let out) where out.hasPrefix("untyped "):
            return (.failed(String(out.dropFirst("untyped ".count))), nil)
        case .success(let out):
            return (.uncertain("unexpected reply: \(out)"), nil)
        case .failure(let message):
            return (.uncertain(message), nil)
        }
    }

    public typealias ScriptRunner = @Sendable (
        _ script: String, _ args: [String], _ timeout: TimeInterval
    ) -> ITermFocus.ScriptOutcome

    /// Answers once iTerm is up and taking Apple events. Addressing iTerm
    /// launches it if needed, and a cold start — iTerm restoring its own
    /// windows after a login — can outlast a launch's timeout, which would
    /// turn the first sessions into uncertain ones and split the rest into
    /// a second window. Nothing is typed until this succeeds.
    public static let readyScript = """
    tell application "iTerm2" to count windows
    """

    /// Launches into a new window per recorded window (see
    /// `groupedByWindow`), in batches, waiting after each
    /// batch (via `awaitBatch`) so thirty sessions don't start in the same
    /// few seconds and slow every AppleScript round-trip past its timeout.
    /// Each entry is re-checked immediately before its launch. Blocking;
    /// run off the main thread.
    public static func execute(
        _ launches: [Launch],
        stillWanted: (WorkspaceEntry) -> Bool,
        batchSize: Int = 5,
        stagger: TimeInterval = 0.4,
        readyTimeout: TimeInterval = 60,
        run: ScriptRunner = { script, args, timeout in
            ITermFocus.runAppleScript(script, arguments: args, timeout: timeout)
        },
        awaitBatch: ([WorkspaceEntry]) -> Void = { _ in },
        progress: (WorkspaceEntry, Outcome) -> Void = { _, _ in }
    ) -> [String: Outcome] {
        var outcomes: [String: Outcome] = [:]
        if case .failure(let message) = run(readyScript, [], readyTimeout) {
            // nothing has been typed anywhere, so every launch is retryable
            let reason = message.hasPrefix("timed out")
                ? "iTerm2 didn't respond within \(Int(readyTimeout))s" : message
            for launch in launches {
                outcomes[launch.entry.key] = .failed(reason)
                progress(launch.entry, .failed(reason))
            }
            return outcomes
        }
        var window = ""
        // the group of the last launch attempted, not the last that opened
        // a window: a group whose first launch failed must still get its
        // own window, never the previous group's
        var group: String?? = .none
        var batch: [WorkspaceEntry] = []
        for (i, launch) in launches.enumerated() {
            guard stillWanted(launch.entry) else { continue }
            if let previous = group, previous != launch.entry.window { window = "" }
            group = .some(launch.entry.window)
            if i > 0, stagger > 0 { Thread.sleep(forTimeInterval: stagger) }
            let (outcome, newWindow) = classifyLaunch(
                run(launchScript, [window, launch.commandLine], 15))
            if let newWindow { window = newWindow }
            // an uncertain launch may be starting a session too, so it
            // counts toward the batch as much as a confirmed one
            if !outcome.isFailure { batch.append(launch.entry) }
            outcomes[launch.entry.key] = outcome
            progress(launch.entry, outcome)
            if batch.count >= batchSize, i < launches.count - 1 {
                awaitBatch(batch)
                batch = []
            }
        }
        return outcomes
    }
}
