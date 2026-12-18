# Platform facts

Behaviour of the agents, apps and macOS that AgentDeck depends on and that
the code alone doesn't explain. Most of it is undocumented and was found by
probing, so each fact says which version it was seen on, when, and how.
Re-check a fact before building on it if the version has moved a lot.

How it was established:
- **observed**: seen on a live system (a probe, a log, a running session).
- **docs**: read in the vendor's documentation, not observed.
- **fixture**: a recorded payload or file shape, now a test fixture.

When a probe touches hook payloads or environments, record names, types
and allow-listed values only. Payloads carry prompt text (agy's
`lastUserInput` on every event), so never dump them raw.

## Claude Code

| Fact | Seen on | How |
|---|---|---|
| Versioned binaries (`…/versions/2.1.220`) are deleted on update, so `proc_pidpath` fails for older sessions; argv[0] from `KERN_PROCARGS2` still names it. The process name (`p_comm`) is the version string, not "claude". | 2.1.2xx; found in AgentDeck 0.5.0 | observed |
| `~/.claude/sessions/<pid>.json` lists live sessions with `sessionId`, `cwd`, `pid`, `status`, `name`, `nameSource`, `startedAt`, `kind`, `entrypoint`, `version`. Files outlive their process. Not a documented interface; the docs call it crash and concurrency bookkeeping. | fields present from 2.1.206; checked 2.1.206, 2.1.219, 2.1.221 | observed, fixture |
| A registry entry with `kind:"bg"`, `spare:true`, `jobId`, and `name` equal to the id's first 8 characters is a pre-warmed worker under `ClaudeCode.app/…/claude`. It fires SessionStart and has no pane. Backgrounding a session is when one was seen: the original's entry gains `parkedJobId`, and a worker takes the job (its `jobId` equals that, it takes the name, goes `busy`, and the `spare` key is removed; its argv still says `--bg-spare`). | 2.1.319, 2026-11-06 | observed |
| Background sessions (`claude --bg-pty-host`, reparented to launchd) write no registry entry; the transcript's `sessionKind` identifies them. | found in 0.4.1; 2.1.319 writes one (`kind:"bg"`, `jobId`) | observed |
| Moving a session to the background: the conversation continues in a job under a new session id. The window's entry gains `parkedJobId` (= the job's `jobId`), its transcript ends in `{type:"continued-in", continuedInSessionId}`, and the window runs `claude agents` with that job selected (`CLAUDE_AGENTS_SELECT`); `parkedJobId` clears when that view returns. Claude's session lists skip `interactive` entries with `parkedJobId`, and `/resume` follows the link. | 2.1.310 window, 2.1.319 job, 2026-11-06 | observed + read from the binary |
| Every background worker descends from one daemon (`claude daemon run`), a child of whichever window started it, so process ancestry names that window's app for all of them. A worker's tty is a private `bg-pty-host` pty, never an iTerm pane. Registry `kind` values seen: `interactive`, `bg`. | 2.1.319, 2026-11-06 | observed |
| `claude -p` writes a registry entry with `kind:"interactive"` and `entrypoint:"sdk-cli"`, removed when it exits, and fires hooks like a session. Its transcript records carry `entrypoint:"sdk-cli"`. Started by agy as a command (`zsh -c claude … -p`), it has its own tty and inherits agy's `ITERM_SESSION_ID`. | 2.1.331, 2026-11-24 | observed |
| How Claude sets `CLAUDE_CODE_ENTRYPOINT` at startup: an inherited value is kept, except `cli` becomes `sdk-cli` when non-interactive (and `local_agent` → `local-agent`); unset, it is `mcp` for `mcp serve`, `claude-code-github-action` under `CLAUDE_CODE_ACTION`, else `sdk-cli` or `cli`. The value is written into the process environment, so its children (Bash tool, hooks) see it. Claude's own headless test is `sdk-cli`/`sdk-ts`/`sdk-py`. Background jobs are marked by `CLAUDE_CODE_SESSION_KIND`. | 2.1.331, 2026-11-24 | read from the binary (Fable, Codex Astra, checked here); a Bash-tool child of a CLI session shows `cli` |
| A Claude process started with another config folder (`CLAUDE_CONFIG_DIR`, here `~/.claude-givzey`) writes its registry entry under that folder's `sessions/<pid>.json`, not `~/.claude/sessions`, while its hooks still reach AgentDeck. After the conversation changes inside the process, the entry keeps the pid and names the new session id; the old conversation's snapshot stays, last event `SessionEnd`, with the same pid and pane. | 2.1.347, 2026-12-17 | observed: pid 76306, two snapshots with one pid and pane, one registry entry naming the newer id. The end reason (`clear` or `resume`) isn't kept in a snapshot, so which one it was is not known |
| The hook payload's `model` can name a model the session isn't running; the transcript's last assistant record is right but never carries the `[1m]` qualifier. | found in 0.4.0 | observed |
| Policy: `allowManagedHooksOnly`, or `disableAllHooks` at the managed level, stops user hooks. `CLAUDE_CONFIG_DIR` moves sessions, transcripts and settings and can be set by policy. `disableBypassPermissionsMode` / `disableAutoMode` refuse those modes. | 2026-10 | docs (code.claude.com managed-settings, settings, env-vars) |
| The status line command gets `rate_limits.five_hour` / `seven_day`, each `{used_percentage, resets_at}` (epoch seconds), omitted when unknown (API key, cloud providers). No per-model rows there; those are only in the structured `/usage` reply (SDK `get_usage`, experimental). Hook payloads carry no `rate_limits`. | 2.1.316, 2026-11-01 | read from the binary (Codex Astra); fields match what `statusline-usage.py` reads |
| Managed `disableAllHooks` stops the status line; `allowManagedHooksOnly` makes Claude use only the managed `statusLine`. | 2.1.316, 2026-11-01 | read from the binary (Codex Astra), not observed |
| Claude asks whether to trust the folder on every launch in `~`, so restored sessions there stop at that question. | 0.5.1 work, 2026-10 | observed |

## Claude Desktop

| Fact | Seen on | How |
|---|---|---|
| Runs Claude Code from an inner bundle, `~/Library/Application Support/Claude/claude-code/<ver>/<hash>/claude.app` (bundle id `com.anthropic.claude-code`). The real host is `/Applications/Claude.app`. | 2026-10-26 | observed |
| Its sessions use the same `~/.claude/sessions` registry. Transcript records carry `entrypoint: "claude-desktop"` (CLI: `"cli"`). Scratch sessions use a cwd under `…/Claude/scratch-workspaces/…`. | 2026-10-26 | observed |
| `claude-code-sessions/…/local_<id>.json` holds content (`title`, summaries, prompt snapshots). AgentDeck never reads it. | 2026-10-26 | observed (keys only) |
| Sessions in Desktop's sidebar can be iTerm CLI sessions shown through Remote Control, not Desktop-hosted ones. | 2026-10-27 | observed |
| Cowork runs inside a VM; its sessions aren't visible to the host. | 2026-10-26 | observed (process list) |
| URL routes `claude://code/continue?session=last`, `code/needs-input`, `code/new` exist; a per-session form is unknown. | 2026-10-26 | read from the app bundle, not run |

## Codex

| Fact | Seen on | How |
|---|---|---|
| Hooks in `~/.codex/hooks.json` (same schema as Claude's): SessionStart, UserPromptSubmit, PermissionRequest, Stop, SessionEnd fire. No StopFailure, so no error state. | cli 0.145.0–0.147.0 | observed, fixture |
| Hooks are trusted per file, event and index in `~/.codex/config.toml` (`[hooks.state]`); the CLI asks once after a change. | 2026-10 | observed |
| After `codex resume`, no hook runs until the first message, so a restored session is confirmed by its process instead. | 2026-10 | observed |
| `threads.title` in `state_5.sqlite` is the first user message unless renamed; a `/rename` lands in `session_index.jsonl`. | 0.145.0 | observed |
| The single-quoted hook command fires. | 2026-10-28 | observed |
| Threads run in a shared app-server daemon (`~/.codex/packages/app-server-daemon/releases/<ver>/bin/codex app-server`, 0.166.0 seen), used by the CLI and ChatGPT.app alike; the `codex` in a terminal is a client connected over a Unix socket, its argv naming no thread. Hooks run as the daemon's children, so they carry the daemon's pid and the `ITERM_SESSION_ID` it inherited from whatever pane started it. | cli 0.165.0 client, daemon 0.166.0, 2026-11-02 | observed |
| An MCP server's elicitation (e.g. the browser tool's "Allow Browser use to access …?" form) fires no hook: no PermissionRequest, so the row stays `working` while Codex waits on you (AgentDeck now infers it: see `CodexStall`). The rollout shows only a function call without output, then a token usage record; Codex's log records the answer (`McpServerElicitationRequest` response, `serverRequest/resolved`), not the request. | daemon 0.166.0, 2026-11-02 | observed |
| The daemon holds open the rollout of each thread it is running and not of finished ones: two live CLI threads ↔ exactly two open rollouts; finished `codex exec` threads not held. Its pid-update-loop process (`codex app-server daemon pid-update-loop`) shares the install path and holds none. ChatGPT also runs its own `ChatGPT.app/Contents/Resources/codex app-server --listen stdio://`. | daemon 0.166.0, 2026-11-02 | observed (`lsof`, one moment) |
| `threads.originator` in `state_5.sqlite`: `codex-tui` (CLI, including via the daemon), `Codex Desktop` (ChatGPT.app), `codex_exec` (`codex exec`). The CLI titles its iTerm pane with the thread name (`<user> \| <thread name> (codex)`). | 2026-11-02 | observed |
| Rollout `event_msg` / `token_count` records carry `rate_limits`: `limit_id`, `primary`/`secondary` `{used_percent, window_minutes 300/10080, resets_at}` (epoch), `plan_type`. A `limit_id: "premium"` record with null windows can follow the `codex` one. No account id. Single lines reach 2.6 MB; active rollouts can sit in older date folders. | cli 0.165.0, 2026-11-01 | observed, fixture |

## Codex in ChatGPT.app

| Fact | Seen on | How |
|---|---|---|
| ChatGPT.app bundles its own `codex` (0.155.0-alpha seen) and fires `~/.codex/hooks.json`. It accepts changed hooks without asking. | 2026-10-28 | observed |
| Every thread reports the same pid: ChatGPT's shared Codex server. | 2026-10-28 | observed |
| `codex://threads/<thread id>` opens that exact thread. | 2026-11-01 | observed |
| Threads have `originator = "Codex Desktop"` in `state_5.sqlite`, cwd under `~/Documents/Codex/<date>/<slug>`. | 2026-10-26 | observed |

## Antigravity CLI (`agy`)

| Fact | Seen on | How |
|---|---|---|
| Hooks load from named hook sets in `~/.gemini/config/hooks.json` (and a project's `.agents/hooks.json`). A running agy didn't see new hooks (1.4.7); in 1.5.10 a process started before a hook change recorded the new hooks in a conversation it began afterwards, so a new conversation picks them up. | 1.4.7, 2026-10-28; 1.5.10, 2026-11-19 | docs + observed |
| A permission prompt ("Requesting permission for: … Run this command?") left `PreToolUse` (`run_command`) as the last hook, with no `PostToolUse`, for 4+ minutes, and agy had no child process; an approved command runs as a child (`zsh -c …`). | 1.5.10, 2026-11-19 | observed (one live prompt) |
| The payload is camelCase and names no event, so the event goes on the command line. Every payload carries `lastUserInput` (prompt text); tool events carry `toolCall.args`. | 1.4.7, 2026-10-28 | observed (metadata-only probe) |
| No SessionStart, even on `--continue`: the first event is PreInvocation. One turn runs several PreInvocation/PostInvocation pairs and one `Stop{fullyIdle:true, terminationReason:"NO_TOOL_CALL", error:""}`. | 1.4.7, 2026-10-28 | observed |
| A question to the user is the tool `ask_question` (PreToolUse/PostToolUse). A command's permission prompt has no hook of its own; see the 1.5.10 rows below. | 1.4.7, 2026-10-28; 2026-11-19 | observed |
| Hook commands inherit `ITERM_SESSION_ID`; `ANTIGRAVITY_CONVERSATION_ID` is set. | 1.4.7, 2026-10-28 | observed (names only) |
| `presence/<conversation>.lock` is `flock`-held while the session runs; the file stays afterwards with an unchanged mtime. | 1.4.7, 2026-10-28 | observed |
| `/rename <name>` writes `title:"…"` to `annotations/<conversation>.pbtxt`; agy writes its generated title to the same field, and `last_user_view_time` can sit beside it. `conversation_summaries.db` `title` can lag it. The file name is the id hooks report. agy doesn't put the name in the terminal title by default (`/title [on\|off]` is a separate custom title, untested). A `/rename` before the conversation has an id wasn't found in any file. | 1.4.12–1.5.2, 2026-11-06 | observed (field names and matches only) |
| `agy --bg-updater` is a child process also named `agy`. | 1.4.7 | observed |
| agy can switch one process to another conversation: a process reported one conversation, then another, from the same pane. Each agy process keeps exactly one `presence/<id>.lock` open, the conversation it runs now (5 processes, 4 held locks, each with one holder; none held two; no non-agy holder; the `--bg-updater` child held none). A conversation can also be open in a second agy that holds no lock and still runs turns. Unknown: whether a lock fd is inherited by tool subprocesses, whether the lock is taken before the first hook, whether a lockless agy re-takes a freed lock. | 2026-11-17 | observed (lsof, flock probe, hook snapshots) |
| agy's hook events are `SessionStart`, `PreToolUse`, `PostToolUse`, `PreInvocation`, `PostInvocation`, `Stop`; none for a permission prompt. Tool matchers are regexes (`.*` for all). A `PreToolUse` hook can answer `"decision": "ask"`, so it runs before agy decides whether to prompt. Project hooks load from `<project>/.agents/hooks.json`. | 1.5.10, 2026-11-17 | agy's built-in docs |
| Every tool call fires `PreToolUse` before it runs and `PostToolUse` when it finishes (a 20 s `sleep`: 785.96 → 807.35); a running command is a child of agy (`zsh -c <command>`). A `PreToolUse` hook that prints `{}` denies the call ("tool call denied by pre-tool hook"), with no `PostToolUse`; one that prints nothing doesn't. In auto mode `git -C` outside the project, `touch`/`rm` outside it and `echo` ran without a prompt; when a prompt shows relative to the hooks, and whether agy has a child while one waits, aren't observed yet. | 1.5.10, 2026-11-17 | observed in a scratch project |
| A self-update renames the running binary to `~/.local/bin/agy.<nanoseconds>.old` and installs the new `agy` beside it; the kernel then reports a running session's path under the `.old` name (its command name stays `agy`). | 2026-11-16 | observed |
| Resume: `agy --conversation <uuid>`; modes `--mode accept-edits|auto|plan`. | 1.4.9 | `agy --help` |
| Custom status line: `/statusline <command>` writes `statusLine: {type:"command", command}` to `~/.gemini/antigravity-cli/settings.json` (dropping `enabled`); `/statusline` alone writes `{type:"", command:"", enabled:true}`; `/statusline delete` removes the key. The payload (refreshed every few seconds) has `quota` keyed by bucket id (`gemini-5h`, `gemini-weekly`, `3p-5h`, `3p-weekly`, model-specific ones) → `{remaining_fraction, reset_time, reset_in_seconds}`, plus `cwd`, `conversation_title`, `transcript_path`, `email`, `plan_tier`. `stack_with_default` exists in the settings schema; with it and an empty custom line, the built-in line still shows. | 1.4.9–1.4.12, 2026-11-01 | observed (metadata-only probe) |
| `agy -p /usage --output-format json` (or `/quota`) prints the same buckets grouped (`Gemini Models`, `Claude and GPT models`) without starting a turn or creating a conversation (~2 s). A `remaining_fraction` of 0 is omitted there. | 1.4.9, 2026-11-01 | observed |
| Loads `AGENTS.md` / `GEMINI.md` from the working folder up to the repository root. | 1.4.9, 2026-11-01 | docs embedded in the binary, not observed |

## iTerm2

| Fact | Seen on | How |
|---|---|---|
| AppleScript `tty of session` and `id of session` (a GUID) identify panes; `ITERM_SESSION_ID` carries the same GUID. | 3.7.0 | observed |
| `create window` can hang while the screen is locked. | 3.7.0, 0.5.0 work | observed |
| The `command` parameter of `create window`/`create tab` runs the program without a shell; restore uses `write text` into a login shell instead. | 3.7.0, 0.5.0 work | observed |
| The `iterm2:///reveal` URL can stop working without an error, so it is only a fallback. | before 0.4 | observed |
| Inside `tell application` blocks, constants like `tab` can be shadowed by the app's dictionary. | before 0.4 | observed |
| AppleScript `id of w` (read as text inside the window loop) gives a per-window integer, and `tabs of w` iterates in the window's visual tab order (checked against the selected tab-bar button, and again after a tab closed); split panes are several sessions of one tab, so they share a tab number. Windows list newest first. | 3.7.0, 2026-11-16 | observed in a scratch window |
| `set name of s` to the name the session already holds is ignored, even after an OSC 1 from the shell changed what the tab shows; setting `""` first, then the name, restores it. oh-my-zsh retitles the tab (OSC 1/2) for each command it runs, including relaunching `agy`. | 3.7.0, 2026-11-17 | observed in a scratch window (and by another session on a live pane) |
| AppleScript `set name of s` renames a session at once; the tab shows it with the job appended (`<name> (-zsh)`). In two minutes it reached neither `SavedState/restorable-state.sqlite` (unwritten since iTerm started; its table is empty while running) nor iTerm's logs; whether it is saved at quit isn't known. | 3.7.0, 2026-11-16 | observed in a scratch window |
| The pane listing once returned 14 of 31 panes with no error (2026-11-17 18:22Z, between full listings); the per-window/per-tab `try` blocks swallowed whatever failed. Cause unknown; the listing now counts skipped windows, tabs and sessions (`#skipped`). | 3.7.0, 2026-11-17 | observed once in app.log |
| Tabs can't be reordered from AppleScript: `move` of a tab errors (-10008) or does nothing, and the sdef marks a window's tabs read-only. Plain `index of tab` fails (-1728); `«property Indx»` works and is 0-based. | 3.7.0, 2026-11-16 | observed |
| With oh-my-zsh's auto-title (the default), a typed line titles the tab after its first word and the window after the whole line, so a restored `cd -- … && command agy …` tab read "cd (agy)". Claude replaces the title; agy doesn't. | 3.7.0, oh-my-zsh, 2026-11-16 | observed + `termsupport.zsh` |
| A Claude session resumed in a folder whose trust was never accepted (the home folder, here) waits at the trust prompt and writes no registry entry until answered. | Claude 2.1.325, 2026-11-16 | observed |

## macOS

| Fact | How |
|---|---|
| An ad-hoc-signed app can't use `UNUserNotificationCenter` (it needs a real signing identity), so AgentDeck falls back to `osascript display notification`. | observed |
| Automation and notification grants are keyed to the app's identity: keep a stable `--identifier` so grants survive rebuilds. | observed |
| Gatekeeper rejects the ad-hoc build when downloaded (quarantined); a local build runs because it was never quarantined. | observed (`spctl --assess` → rejected) |
| `syspolicyd` can segfault in its scan when an executable has been deleted, and repeated crashes take it down for up to about 20 minutes. Tests keep their executables for this reason (see `ProcessFixtures`); the one test that must delete a running binary is opt-in with `AGENTDECK_RISKY_TESTS=1`. | observed on macOS 26.6 (25G72), 2026-11-06: 21 crashes in `SecStaticCode` validation, clustered with test runs that deleted temporary executables; restart gaps grew 72s, 156s, 311s, 598s, then about 1,200s; all 54 hook runs over 5s started during a gap. The deleted-file trigger and why launches wait on it are inferred. |

## Live checks still owed

What tests can't show and nobody has yet run on a real system. Update the
row (date, version, result) when one is done.

| Check | Status |
|---|---|
| The banner after a reboot offers the previous boot's sessions | pending since 0.5.0 (unit-tested; restore after an iTerm quit and from the menu has been used) |
| **Locate…** for a moved folder | pending since 0.5.0 |
| Single-quoted hook command under Codex | done 2026-10-28 |
| `codex://threads/<id>` opens the exact thread | done 2026-11-01 |
| Claude Desktop row: label, "Desktop" tag, click brings Claude.app forward | pending (no Desktop-hosted session run since 0.6.0) |
| agy command permission prompt: the inference shows "may need you" on a live prompt, and clears when it's answered or denied | pending (built 2026-11-19; the hook trace and childless agy observed once) |
| agy print mode (`agy -p`): is there a discriminator to filter on? | not run |
| A `claude -p` run gets no row, snapshot or workspace entry, from a plain pane and from inside a Claude session; the hook process sees `CLAUDE_CODE_ENTRYPOINT` | done 2026-11-24 (2.1.331): two `-p` runs, one from inside a Claude session and one from an environment without the variable, left no snapshot; a scratch `--settings` hook recorded `entrypoint=sdk-cli` both times. Not caught live: a row while a run's registry entry exists (covered by tests and the real agy-started entry) |
| A `codex exec` thread gets no row; whether a `codex_exec` thread resumed in the Codex CLI keeps that originator | pending (one `codex_exec` snapshot seen 2026-11-24) |
| JetBrains' Claude entrypoint value | not observed |
| Do Claude Desktop or VS Code start their own sessions with `-p`/`--print`? (decides whether argv could mark a headless run, see DECISIONS) | not run |
| `claude -p --resume <id>` of an open conversation: same transcript, so its latest turn reads `sdk-cli` and restore skips it until the next interactive turn? | not run |
| An ended conversation's row goes once its process writes another, with no registry read | done 2026-12-17 (2.1.347): the stale snapshot under the second config folder was removed on the first sweep after install, the other 23 kept; the rendered popover shows one row for that tab. Not run: the handoff case (conversation continued in another process with its first hook missed) |
| A per-session `claude://` link | not run |
| agy reads this repo's `AGENTS.md` | not observed (documented) |
| Claude status line tee on a real `statusLine`: the original output unchanged, figures match `/usage`, uninstall restores the entry | done 2026-11-01 (2.1.316): the chained script kept writing its records with the same figures (76% / 18%); uninstall was JSON-equal to the backup |
| agy status line tee: the built-in line still shows with `stack_with_default`, figures match `agy -p /usage`, agy doesn't disable the status line | done 2026-11-01 (1.4.12, after a self-update from 1.4.9): figures matched, the built-in hint line still showed, uninstall was JSON-equal to the backup |
| Work Mac: no Claude usage line, Codex and agy lines shown | pending |
| A parked session's row reaches its window, and a job's prompt can be answered from the agents view | pending |
| Opening a job from the agents view: does the window take the job's `sessionId`? (`liveSessions` would then keep the later-started entry and the window's pane is lost) | not run |
| `claude --resume <job id>` after a reboot gives an interactive session | not run |
| A restored agy row, before its first prompt, clicks through to its tab | done 2026-11-16 (after an agy self-update renamed the binary): two rows focused their tabs |
| A restored agy tab is titled with its folder, not "cd" | pending (next restore) |
| **Show** in the pending-restore note brings a tab waiting at a startup prompt forward | pending (needs a pending restore) |
| A restore of a two-window set opens two windows, tabs in the original order; listed tab numbers match iTerm's visual order | partly done 2026-11-16: the launch script driven as `execute` does (group A, group B, one unplaced) opened three windows with each group's tabs in order, and tab numbers matched the tab bar, in scratch windows with `echo` commands. Not yet: a real restore through the app, the listing after a dragged tab, and an iTerm restart while AgentDeck runs |
| Work Mac: Codex rollouts under an organization plan carry `rate_limits` (and which `limit_id` / `plan_type`) | not run |
| A Claude policy `statusLine` overrides the user's `statusLine` | not observed (assumed from managed-settings precedence; AgentDeck treats it as blocking) |
| A Claude session without subscription limits (API key) omits `rate_limits` from the status line payload | not observed |
| Clicking a daemon-run Codex CLI thread focuses its pane (matched by title among panes running `codex`) | done 2026-11-02 (CLI 0.165.0, daemon 0.166.0) |
| A ChatGPT thread run by the daemon is shown as ChatGPT-hosted (originator `Codex Desktop`) | pending (no ChatGPT thread run since the daemon appeared) |
| A Codex MCP prompt (browser permission form) shows as "may need you" within about 2¼ minutes | pending (built 2026-11-02 from the travel-planning case; unit-tested on its record shapes) |
| A notarized build opens from a quarantined download | blocked on [plans/distribution.md](plans/distribution.md) |
