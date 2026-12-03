import Foundation

/// Claude stamps the model on every assistant message in a session's
/// transcript. That record turns out to be a better answer to "what is this
/// session running" than the hook payload — see `ModelSource.claude` for the
/// evidence and the trade-off.
public enum ClaudeTranscript {
    public static var defaultProjectsDirectory: URL {
        ClaudeConfig.current.appendingPathComponent("projects", isDirectory: true)
    }

    /// Claude derives the directory name from the working directory, but the
    /// rule isn't documented (observed: `/` and `.` both become `-`), so the
    /// derived name is only a fast path — if it misses, every project
    /// directory is checked for the file, which is a handful of stats.
    public static func url(
        sessionId: String,
        projectPath: String,
        projectsDirectory: URL = defaultProjectsDirectory,
        fileManager: FileManager = .default
    ) -> URL? {
        guard !sessionId.isEmpty, !sessionId.contains("/") else { return nil }
        let file = "\(sessionId).jsonl"
        if !projectPath.isEmpty {
            let direct = projectsDirectory
                .appendingPathComponent(slug(for: projectPath))
                .appendingPathComponent(file)
            if fileManager.fileExists(atPath: direct.path) { return direct }
        }
        guard let dirs = try? fileManager.contentsOfDirectory(
            at: projectsDirectory, includingPropertiesForKeys: nil
        ) else { return nil }
        for dir in dirs {
            let candidate = dir.appendingPathComponent(file)
            if fileManager.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    static func slug(for projectPath: String) -> String {
        String(projectPath.map { $0 == "/" || $0 == "." ? "-" : $0 })
    }

    /// mtime+size, so an unchanged (often multi-megabyte) transcript is
    /// never re-read.
    public static func fingerprint(
        of url: URL, fileManager: FileManager = .default
    ) -> String? {
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path)
        else { return nil }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        return "\(mtime)-\(size)"
    }

    /// The session this conversation continued in, when it moved to a
    /// background job: Claude ends the old transcript with a `continued-in`
    /// record, and its own `/resume` follows it. nil once the conversation
    /// went on here afterwards. The same tail holds message text, so only
    /// that exact record type is believed and only its id kept.
    public static func continuedIn(at url: URL, tailBytes: Int = 64 * 1024) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil,
              let data = try? handle.readToEnd(),
              data.range(of: Data("continued-in".utf8)) != nil
        else { return nil }
        // a line cut off by the tail doesn't parse, so it's skipped here too
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            guard let record = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
            else { continue }
            switch record["type"] as? String {
            case "continued-in":
                guard let id = record["continuedInSessionId"] as? String,
                      let uuid = UUID(uuidString: id) else { return nil }
                return uuid.uuidString.lowercased()
            case "user", "assistant":
                return nil
            default:
                continue
            }
        }
        return nil
    }

    public struct Reading: Sendable, Equatable {
        public let model: String
        /// Claude's own word for how the session was launched. "bg" is a
        /// daemonized background session started from a slash command: it
        /// has no terminal and no window, so there is nothing to focus.
        /// Absent on ordinary interactive sessions.
        public let sessionKind: String?
        /// What launched the session, from the same record: "cli",
        /// "claude-desktop", … Absent means unknown, not CLI — older
        /// builds don't write it.
        public let entrypoint: String?

        public init(model: String, sessionKind: String?, entrypoint: String? = nil) {
            self.model = model
            self.sessionKind = sessionKind
            self.entrypoint = entrypoint
        }
    }

    public static func latestModel(at url: URL, tailBytes: Int = 512 * 1024) -> String? {
        latest(at: url, tailBytes: tailBytes)?.model
    }

    /// The most recent main-thread assistant message's model, and the kind
    /// of session that produced it — both read off the same entry, so this
    /// costs one backward scan rather than two.
    ///
    /// Transcripts reach megabytes, so only the tail is read and scanned
    /// backwards; a session whose last assistant turn predates that window
    /// reports nothing rather than dragging the whole file through JSON.
    public static func latest(at url: URL, tailBytes: Int = 512 * 1024) -> Reading? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        let start = end > UInt64(tailBytes) ? end - UInt64(tailBytes) : 0
        // Read one byte before the window when there is one: whether the
        // first entry is a fragment or a whole record is decided entirely
        // by that byte, and guessing from the window's own first byte gets
        // it wrong whenever the window happens to open on a record start.
        let probe = start > 0 ? start - 1 : 0
        guard (try? handle.seek(toOffset: probe)) != nil,
              var data = try? handle.readToEnd(), !data.isEmpty else { return nil }

        // The first record is whole if the window is preceded by a newline
        // OR opens on one; it is a fragment only when neither holds.
        var openedMidRecord = false
        if start > 0 {
            let newline = UInt8(ascii: "\n")
            let previous = data.first
            data = data.dropFirst()
            openedMidRecord = previous != newline && data.first != newline
        }
        var lines = data.split(
            separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true
        )
        if openedMidRecord, !lines.isEmpty { lines.removeFirst() }

        let needle = Data("\"model\"".utf8)
        for line in lines.reversed() {
            // most lines are user turns and tool results — reject without
            // parsing, and never substring-match the value itself: a
            // transcript that *discusses* model ids would match
            guard line.range(of: needle) != nil else { continue }
            guard let object = try? JSONSerialization.jsonObject(with: line)
                    as? [String: Any] else { continue }
            // a subagent's model isn't the session's model
            if object["isSidechain"] as? Bool == true { continue }
            // Only an assistant turn reports what actually ran. Without
            // this a `"type":"user"` record carrying a `model` key was
            // accepted, which would mislabel both the model and — via
            // sessionKind on the same record — the focus explanation.
            guard object["type"] as? String == "assistant",
                  let message = object["message"] as? [String: Any],
                  message["role"] as? String == "assistant",
                  let model = message["model"] as? String else { continue }
            let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
            // "<synthetic>" marks a locally generated turn, not an inference
            guard !trimmed.isEmpty, !trimmed.hasPrefix("<") else { continue }
            func field(_ key: String) -> String? {
                (object[key] as? String)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .flatMap { $0.isEmpty ? nil : $0 }
            }
            return Reading(model: trimmed, sessionKind: field("sessionKind"),
                           entrypoint: field("entrypoint"))
        }
        return nil
    }
}

/// Which remembered Claude sessions continued elsewhere, read from their
/// transcripts. Each is read again only when its transcript changes, so a
/// long restore history costs a stat per session.
public struct ClaudeContinuations: Sendable, Equatable {
    public private(set) var successors: [String: String] = [:]
    /// Sessions whose latest assistant turn ran headless (`claude -p`; see
    /// HeadlessRun), read from the same transcript tail. A conversation
    /// continued in a terminal afterwards drops out on its next turn.
    public private(set) var headless: Set<String> = []
    private var fingerprints: [String: String] = [:]

    public init() {}

    /// Follows each link too: a session between two saved ones is in no
    /// saved set, and the chain must not stop at it. A transcript that's
    /// gone takes its link with it, as a fresh restore wouldn't find it.
    public mutating func update(_ entries: [WorkspaceEntry],
                                projectsDirectory: URL = ClaudeTranscript.defaultProjectsDirectory) {
        var seen = Set<String>()
        for entry in entries where entry.provider == .claude {
            var current = entry
            for _ in 0..<WorkspaceRestore.maxContinuations {
                guard seen.insert(current.sessionId).inserted else { break }
                refresh(current, projectsDirectory: projectsDirectory)
                guard let next = successors[current.sessionId] else { break }
                current.sessionId = next
            }
        }
    }

    private mutating func refresh(_ entry: WorkspaceEntry, projectsDirectory: URL) {
        let id = entry.sessionId
        guard let url = ClaudeTranscript.url(sessionId: id, projectPath: entry.cwd,
                                             projectsDirectory: projectsDirectory),
              let fingerprint = ClaudeTranscript.fingerprint(of: url).map({ "\(url.path)-\($0)" })
        else {
            fingerprints[id] = nil
            successors[id] = nil
            headless.remove(id)
            return
        }
        guard fingerprints[id] != fingerprint else { return }
        fingerprints[id] = fingerprint
        successors[id] = ClaudeTranscript.continuedIn(at: url)
        let reading = ClaudeTranscript.latest(at: url, tailBytes: 64 * 1024)
        if HeadlessRun.isHeadless(entrypoint: reading?.entrypoint, sessionKind: reading?.sessionKind) {
            headless.insert(id)
        } else {
            headless.remove(id)
        }
    }
}
