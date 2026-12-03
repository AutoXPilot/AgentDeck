import Foundation

/// A run with no one at a terminal: `claude -p`, an Agent SDK program,
/// `codex exec`. Agents start these as commands (agy runs `claude -p` for
/// a review), and so do scripts. Each looks like a session to the hooks and
/// the registry, but there is no pane to focus and nobody to answer it, so
/// it gets no row, no count, no notification and no workspace entry. It
/// still counts as running, so a restore never starts a second process on
/// a conversation one of these is busy with.
public enum HeadlessRun {
    /// Claude's `entrypoint`, from the registry, a transcript record or the
    /// `CLAUDE_CODE_ENTRYPOINT` its processes (hooks included) inherit.
    /// Claude's own headless set is `sdk-cli` (`-p`), `sdk-ts` and `sdk-py`.
    /// Interactive values (`cli`, `claude-desktop`, `claude-vscode`, …)
    /// and a missing one are not headless.
    public static func isHeadless(entrypoint: String?) -> Bool {
        entrypoint?.hasPrefix("sdk-") == true
    }

    /// Claude's background supervisor and its jobs (`bg`, `daemon`,
    /// `daemon-worker`) are told apart by session kind, and AgentDeck keeps
    /// their own rules (a spare gets no row, a job keeps its parked
    /// window's). Their entrypoint was never observed, so it must not
    /// decide for them.
    static let backgroundKinds: Set<String> = ["bg", "daemon", "daemon-worker"]

    /// A Claude session is headless by its entrypoint, unless its session
    /// kind is one of the background ones.
    public static func isHeadless(entrypoint: String?, sessionKind: String?) -> Bool {
        guard let kind = sessionKind?.lowercased(), backgroundKinds.contains(kind) else {
            return isHeadless(entrypoint: entrypoint)
        }
        return false
    }

    /// The hook's view: the environment Claude hands its hook commands.
    /// `CLAUDE_CODE_SESSION_KIND` is how Claude marks a background job's
    /// process.
    ///
    /// Not the process's own `-p`, though it can't be inherited: a `-p`
    /// started from a Desktop or VS Code session keeps that entrypoint, but
    /// whether those apps start their own sessions with `--print` isn't
    /// known, and if they do, that rule would drop every hook of a real
    /// Desktop session.
    public static func isHeadless(claudeEnvironment env: [String: String]) -> Bool {
        isHeadless(entrypoint: env["CLAUDE_CODE_ENTRYPOINT"],
                   sessionKind: env["CLAUDE_CODE_SESSION_KIND"])
    }

    /// Codex records which client started each thread; `codex exec` is the
    /// headless one (see `CodexThreads.originatorQuery`).
    public static let codexExecOriginator = "codex_exec"

    public static func isHeadless(codexOriginator: String?) -> Bool {
        codexOriginator == codexExecOriginator
    }

    /// A remembered entry that last ran headless, which builds before this
    /// rule recorded: Claude's by its transcript's latest turn
    /// (`claudeHeadless`, see `ClaudeContinuations.headless`), Codex's by
    /// its thread's originator. Unknown evidence keeps it.
    public static func isHeadless(_ entry: WorkspaceEntry, claudeHeadless: Set<String>,
                                  codexOriginators: [String: String]) -> Bool {
        switch entry.provider {
        case .claude: return claudeHeadless.contains(entry.sessionId)
        case .codex: return isHeadless(codexOriginator: codexOriginators[entry.sessionId])
        case .antigravity: return false
        }
    }
}
