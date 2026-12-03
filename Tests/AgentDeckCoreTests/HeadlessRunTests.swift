import Foundation
import Testing
@testable import AgentDeckCore

private let interactiveId = "3c1d2e4f-0000-4000-8000-000000000001"
private let headlessId = "482b30f8-0000-4000-8000-000000000002"
private let now = Date(timeIntervalSince1970: 1_795_000_000)

struct HeadlessClassifierTests {
    @Test func entrypoints() {
        #expect(HeadlessRun.isHeadless(entrypoint: "sdk-cli"))
        #expect(HeadlessRun.isHeadless(entrypoint: "sdk-ts"))
        #expect(HeadlessRun.isHeadless(entrypoint: "sdk-py"))
        for interactive in ["cli", "claude-desktop", "claude-vscode", "local-agent", "mcp", ""] {
            #expect(!HeadlessRun.isHeadless(entrypoint: interactive), "\(interactive)")
        }
        #expect(!HeadlessRun.isHeadless(entrypoint: nil), "older Claude writes none")
    }

    @Test func aBackgroundJobIsNeverHeadlessByEntrypoint() {
        for kind in ["bg", "daemon", "daemon-worker", "BG"] {
            #expect(!HeadlessRun.isHeadless(entrypoint: "sdk-cli", sessionKind: kind), "\(kind)")
        }
        #expect(HeadlessRun.isHeadless(entrypoint: "sdk-cli", sessionKind: "interactive"))
        #expect(HeadlessRun.isHeadless(entrypoint: "sdk-cli", sessionKind: nil))
    }

    @Test func hookEnvironment() {
        #expect(HeadlessRun.isHeadless(claudeEnvironment: ["CLAUDE_CODE_ENTRYPOINT": "sdk-cli"]))
        #expect(!HeadlessRun.isHeadless(claudeEnvironment: ["CLAUDE_CODE_ENTRYPOINT": "cli"]))
        #expect(!HeadlessRun.isHeadless(claudeEnvironment: [:]))
        #expect(!HeadlessRun.isHeadless(claudeEnvironment: ["CLAUDE_CODE_ENTRYPOINT": "claude-desktop"]))
        #expect(!HeadlessRun.isHeadless(
            claudeEnvironment: ["CLAUDE_CODE_ENTRYPOINT": "sdk-cli", "CLAUDE_CODE_SESSION_KIND": "bg"]))
    }

    @Test func codexOriginators() {
        #expect(HeadlessRun.isHeadless(codexOriginator: "codex_exec"))
        #expect(!HeadlessRun.isHeadless(codexOriginator: "codex-tui"))
        #expect(!HeadlessRun.isHeadless(codexOriginator: "Codex Desktop"))
        #expect(!HeadlessRun.isHeadless(codexOriginator: nil))
    }
}

struct HeadlessRegistryTests {
    /// The metadata shape of a real 2.1.331 `claude -p` registry file
    /// (values replaced): it says "interactive" too.
    private func file(pid: Int32, id: String, entrypoint: String?, kind: String = "interactive",
                      started: Double) -> Data {
        let ep = entrypoint.map { #","entrypoint":"\#($0)""# } ?? ""
        return Data(#"""
        {"pid":\#(pid),"sessionId":"\#(id)","cwd":"/Users/x","startedAt":\#(started),
         "version":"2.1.331","kind":"\#(kind)"\#(ep),"status":"busy","statusUpdatedAt":\#(started)}
        """#.utf8)
    }

    @Test func parsesTheEntrypoint() {
        let headless = ClaudeSessionRegistry.parse(file(pid: 1, id: headlessId, entrypoint: "sdk-cli", started: 1))
        #expect(headless?.entrypoint == "sdk-cli")
        #expect(headless?.kind == "interactive")
        #expect(headless?.isHeadless == true)
        let cli = ClaudeSessionRegistry.parse(file(pid: 2, id: interactiveId, entrypoint: "cli", started: 1))
        #expect(cli?.isHeadless == false)
        let none = ClaudeSessionRegistry.parse(file(pid: 3, id: interactiveId, entrypoint: nil, started: 1))
        #expect(none?.isHeadless == false)
        let job = ClaudeSessionRegistry.parse(file(pid: 4, id: headlessId, entrypoint: "sdk-cli", kind: "bg", started: 1))
        #expect(job?.isHeadless == false)
    }

    private func dir(_ files: [String: Data]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-headless-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, data) in files { try data.write(to: dir.appendingPathComponent(name)) }
        return dir
    }

    @Test func theListSeesOnlyInteractiveEntries() throws {
        let d = try dir([
            "1.json": file(pid: 101, id: interactiveId, entrypoint: "cli", started: 1_000_000),
            "2.json": file(pid: 102, id: headlessId, entrypoint: "sdk-cli", started: 2_000_000),
        ])
        defer { try? FileManager.default.removeItem(at: d) }
        let probe = Liveness.ProcessProbe { _ in Date(timeIntervalSince1970: 0) }
        let view = ClaudeSessionRegistry.liveView(from: d, probe: probe)
        #expect(Set(view.interactive.keys) == [interactiveId])
        #expect(view.headlessOnly == [headlessId])
        #expect(view.runningIds == [interactiveId, headlessId], "a headless run still counts as running")
        // running evidence reads every entry
        #expect(Set(ClaudeSessionRegistry.liveSessions(from: d, probe: probe).keys) == [interactiveId, headlessId])
    }

    @Test func aHeadlessResumeOfAnOpenSessionDoesNotTakeItsPlace() throws {
        // `claude -p --resume <id>` started later than the open session
        let d = try dir([
            "1.json": file(pid: 101, id: interactiveId, entrypoint: "cli", started: 1_000_000),
            "2.json": file(pid: 102, id: interactiveId, entrypoint: "sdk-cli", started: 2_000_000),
        ])
        defer { try? FileManager.default.removeItem(at: d) }
        let probe = Liveness.ProcessProbe { _ in Date(timeIntervalSince1970: 0) }
        let view = ClaudeSessionRegistry.liveView(from: d, probe: probe)
        #expect(view.interactive[interactiveId]?.pid == 101)
        #expect(view.headlessOnly.isEmpty, "the session has an interactive process")
    }
}

struct HeadlessPipelineTests {
    private func snapshot(_ provider: Provider, _ id: String, pid: Int32? = nil,
                          pane: String? = "w0t1p0:PANE") -> SessionSnapshot {
        SessionSnapshot(provider: provider, sessionId: id, projectPath: "/p", state: .working,
                        event: "UserPromptSubmit", updatedAt: now.addingTimeInterval(-30),
                        terminalSessionId: pane, agentPid: pid)
    }

    private func entry(pid: Int32, id: String, entrypoint: String) -> ClaudeSessionRegistry.Entry {
        ClaudeSessionRegistry.Entry(pid: pid, sessionId: id, status: "busy", kind: "interactive",
                                    statusUpdatedAt: now.addingTimeInterval(-60), entrypoint: entrypoint)
    }

    private func run(_ snapshots: [SessionSnapshot], view: ClaudeSessionRegistry.LiveView,
                     originators: [String: String] = [:]) -> SessionPipeline.Output {
        SessionPipeline.run(snapshots: snapshots, registry: [:], liveSessions: view.interactive,
                            headlessClaude: view.headlessOnly, codexOriginators: originators,
                            acks: [:], frozenOrder: nil, popoverVisible: false, now: now)
    }

    @Test func aHeadlessRunGetsNoRowWithOrWithoutASnapshot() {
        let view = ClaudeSessionRegistry.view(of: [
            entry(pid: 1, id: interactiveId, entrypoint: "cli"),
            entry(pid: 2, id: headlessId, entrypoint: "sdk-cli"),
        ])
        let discoveredOnly = run([], view: view)
        #expect(discoveredOnly.rows.map(\.sessionId) == [interactiveId])
        // a snapshot an older helper wrote for it
        let withSnapshot = run([snapshot(.claude, headlessId, pid: 2)], view: view)
        #expect(withSnapshot.rows.map(\.sessionId) == [interactiveId])
        #expect(withSnapshot.alertCount == 0)
    }

    @Test func interactiveAndUnknownEntrypointsKeepTheirRows() {
        let view = ClaudeSessionRegistry.view(of: [
            ClaudeSessionRegistry.Entry(pid: 3, sessionId: headlessId, status: "busy", kind: "interactive",
                                        statusUpdatedAt: now),
        ])
        #expect(run([], view: view).rows.map(\.sessionId) == [headlessId])
    }

    @Test func aBackgroundJobWithAnSdkEntrypointKeepsItsRow() {
        let job = ClaudeSessionRegistry.Entry(pid: 4, sessionId: headlessId, status: "busy", kind: "bg",
                                              jobId: "j1", statusUpdatedAt: now, entrypoint: "sdk-cli")
        let view = ClaudeSessionRegistry.view(of: [job])
        #expect(run([], view: view).rows.map(\.sessionId) == [headlessId])
    }

    @Test func aHeadlessResumeLeavesTheOpenSessionsPidAndPane() {
        let interactive = entry(pid: 1, id: interactiveId, entrypoint: "cli")
        var resumed = entry(pid: 2, id: interactiveId, entrypoint: "sdk-cli")
        resumed.startedAt = now
        let view = ClaudeSessionRegistry.view(of: [interactive, resumed])
        let rows = run([snapshot(.claude, interactiveId, pid: 1)], view: view).rows
        #expect(rows.count == 1)
        #expect(rows.first?.agentPid == 1)
        #expect(rows.first?.terminalSessionId == "w0t1p0:PANE")
    }

    @Test func codexExecThreadsGetNoRow() {
        let exec = "019a0000-0000-7000-8000-00000000e0ec"
        let tui = "019a0000-0000-7000-8000-0000000000f1"
        let out = run([snapshot(.codex, exec), snapshot(.codex, tui)],
                      view: .init(), originators: [exec: "codex_exec", tui: "codex-tui"])
        #expect(out.rows.map(\.sessionId) == [tui])
        // originators unread: nothing is hidden on missing evidence
        #expect(run([snapshot(.codex, exec)], view: .init()).rows.map(\.sessionId) == [exec])
    }

    @Test func anAgySnapshotIsNeverJudgedByClaudesSets() {
        let agy = snapshot(.antigravity, headlessId)
        let out = run([agy], view: .init(headlessOnly: [headlessId]),
                      originators: [headlessId: "codex_exec"])
        #expect(out.rows.map(\.sessionId) == [headlessId])
    }
}

final class HeadlessHookTests {
    let dir: URL
    let store: SnapshotStore

    init() {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-headless-hook-\(UUID().uuidString)")
        store = SnapshotStore(directory: dir)
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    private func send(_ provider: Provider, _ event: String, id: String = interactiveId,
                      env: [String: String], ancestor: pid_t? = 4243) -> HookAction {
        let payload = try! JSONSerialization.data(withJSONObject: [
            "session_id": id, "hook_event_name": event, "cwd": "/p",
        ])
        return HookProcessor.process(
            provider: provider, payloadData: payload, environment: env, parentPid: 4242,
            store: store, host: .unknown, isAppServer: { _ in false },
            findAncestor: { _, _ in ancestor })
    }

    @Test func theEnvironmentDecidesWhenNoAgentProcessIsFound() {
        #expect(send(.claude, "UserPromptSubmit", env: sdk, ancestor: nil) == .ignore)
        #expect(store.loadAll().isEmpty)
        #expect(send(.claude, "UserPromptSubmit", env: cli, ancestor: nil) == .set(.working))
    }

    private let cli = ["CLAUDE_CODE_ENTRYPOINT": "cli", "ITERM_SESSION_ID": "w0t1p0:OPEN"]
    private let sdk = ["CLAUDE_CODE_ENTRYPOINT": "sdk-cli", "ITERM_SESSION_ID": "w0t9p0:AGY"]

    @Test func aHeadlessRunWritesNothing() {
        #expect(send(.claude, "UserPromptSubmit", env: sdk) == .ignore)
        #expect(store.loadAll().isEmpty)
    }

    @Test func aHeadlessResumeLeavesTheOpenSessionAlone() {
        #expect(send(.claude, "UserPromptSubmit", env: cli) == .set(.working))
        for event in ["UserPromptSubmit", "Stop", "Notification", "SessionEnd"] {
            #expect(send(.claude, event, env: sdk) == .ignore, "\(event)")
        }
        let snap = store.load(key: SessionKey.make(.claude, interactiveId))
        #expect(snap?.state == .working)
        #expect(snap?.terminalSessionId == "w0t1p0:OPEN")
        #expect(snap?.agentPid == 4243)
        // and the open session still updates
        #expect(send(.claude, "Stop", env: cli) == .set(.done))
    }

    @Test func aBackgroundJobStillWrites() {
        let job = ["CLAUDE_CODE_ENTRYPOINT": "sdk-cli", "CLAUDE_CODE_SESSION_KIND": "bg"]
        #expect(send(.claude, "UserPromptSubmit", env: job) == .set(.working))
        #expect(store.load(key: SessionKey.make(.claude, interactiveId)) != nil)
    }

    @Test func otherProvidersIgnoreClaudesVariable() {
        // an agent started from inside a headless Claude inherits it
        #expect(send(.codex, "UserPromptSubmit", env: sdk) == .set(.working))
        #expect(store.load(key: SessionKey.make(.codex, interactiveId)) != nil)
    }
}

struct HeadlessRestoreTests {
    private func projects() throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentdeck-headless-proj-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent(ClaudeTranscript.slug(for: "/p"), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (root, folder)
    }

    private func turn(_ entrypoint: String, kind: String? = nil) -> String {
        let k = kind.map { #","sessionKind":"\#($0)""# } ?? ""
        return #"{"type":"assistant","entrypoint":"\#(entrypoint)"\#(k),"message":{"role":"assistant","model":"claude-fable-5-2","content":[]}}"#
    }

    private let entry = WorkspaceEntry(provider: .claude, sessionId: headlessId, cwd: "/p", lastSeen: now)

    @Test func theLatestTurnDecides() throws {
        let (root, folder) = try projects()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = folder.appendingPathComponent("\(headlessId).jsonl")
        try Data((turn("sdk-cli") + "\n").utf8).write(to: url)
        var continuations = ClaudeContinuations()
        continuations.update([entry], projectsDirectory: root)
        #expect(continuations.headless == [headlessId])
        // continued in a terminal afterwards: an ordinary session again
        try Data((turn("sdk-cli") + "\n" + turn("cli") + "\n").utf8).write(to: url)
        continuations.update([entry], projectsDirectory: root)
        #expect(continuations.headless.isEmpty)
        // a background job's turn isn't judged by its entrypoint
        try Data((turn("sdk-cli", kind: "bg") + "\n").utf8).write(to: url)
        continuations.update([entry], projectsDirectory: root)
        #expect(continuations.headless.isEmpty)
        try Data((turn("sdk-cli") + "\n").utf8).write(to: url)
        continuations.update([entry], projectsDirectory: root)
        try FileManager.default.removeItem(at: url)
        continuations.update([entry], projectsDirectory: root)
        #expect(continuations.headless.isEmpty, "a deleted transcript takes its verdict with it")
    }

    @Test func recordedEntriesByProvider() {
        let codex = WorkspaceEntry(provider: .codex, sessionId: "019a-exec", cwd: "/p", lastSeen: now)
        let agy = WorkspaceEntry(provider: .antigravity, sessionId: headlessId, cwd: "/p", lastSeen: now)
        let originators = ["019a-exec": "codex_exec"]
        #expect(HeadlessRun.isHeadless(entry, claudeHeadless: [headlessId], codexOriginators: [:]))
        #expect(!HeadlessRun.isHeadless(entry, claudeHeadless: [], codexOriginators: [:]))
        #expect(HeadlessRun.isHeadless(codex, claudeHeadless: [], codexOriginators: originators))
        #expect(!HeadlessRun.isHeadless(codex, claudeHeadless: [], codexOriginators: [:]))
        #expect(!HeadlessRun.isHeadless(agy, claudeHeadless: [headlessId], codexOriginators: [:]))
    }

    @Test func theRestorePlanSkipsAHeadlessEntry() {
        let e = WorkspaceEntry(provider: .claude, sessionId: "a0000000-0000-4000-8000-000000000001",
                               cwd: "/tmp", lastSeen: now)
        let other = WorkspaceEntry(provider: .claude, sessionId: "a0000000-0000-4000-8000-000000000002",
                                   cwd: "/tmp", lastSeen: now)
        let plan = WorkspaceRestore.plan([e, other], facts: .init(
            live: [], directoryExists: { _ in true }, conversationExists: { _ in true },
            appHosted: { _ in false }, headless: { $0.sessionId == e.sessionId }))
        #expect(plan.launches.map(\.entry.sessionId) == [other.sessionId])
        #expect(plan.skipped.map(\.reason) == [.headless])
        #expect(WorkspaceRestore.SkipReason.headless.phrase == "ran without a terminal")
        // open now: that's the reason given, not how it last ran
        let open = WorkspaceRestore.plan([e], facts: .init(
            live: [e.key], directoryExists: { _ in true }, conversationExists: { _ in true },
            appHosted: { _ in false }, headless: { _ in true }))
        #expect(open.skipped.map(\.reason) == [.alreadyOpen])
    }
}
