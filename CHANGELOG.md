# Changelog

## Unreleased

### Added

- **agy's command permission prompts show as "may need you".** agy has no
  hook for them, but its hooks show a command that started and hasn't
  finished, and while agy waits for approval no command is running. Seen
  that way twice, a few seconds apart, it reads as a prompt, 15–30 s after
  it appears. Inferred, so worded as such, notification included; other
  tools' prompts are still not detected, and a long-lived process agy
  started hides one.

- **agy tabs in iTerm are named like their row.** agy sets no tab title,
  so a tab read "agy", or "cd" after a restore. AgentDeck now gives the tab
  the conversation's title, and again whenever it changes or agy is
  relaunched in that tab; a name you type into the tab stays until then.

- **Restore puts sessions back in the windows they were in.** Each session
  records its iTerm window and tab, and a restore opens one new window per
  recorded window, tabs in order, where it used to put everything in one.
  Sessions recorded before this share one window as before. Split panes
  come back as adjacent tabs; window size and position aren't kept.

- **Filter the list by provider.** The header counts (`3 CL · 1 CX · 2 AG`)
  are now buttons that hide or show that provider's sessions, in any
  combination, and the choice is remembered. Hiding narrows the list only:
  the menu-bar badge and notifications still count every session, and a
  hidden provider with a session blocked on you shows an orange dot. When
  everything left is hidden, the popover says so and offers **Show all**
  rather than "No sessions match" or a hooks message.

- **Clicking a ChatGPT-hosted Codex row opens that exact thread**
  (`codex://threads/<id>`, verified to land on the thread), instead of only
  bringing ChatGPT forward. As with any app target, the click doesn't mark
  a session that needs you as handled, since a link can't prove it landed.

- **Subscription usage under the header**, one line per subscription:
  5-hour and weekly percent used, orange from 90%, reset times in the
  tooltip. Codex comes from its rollout logs with nothing to set up.
  Claude and agy come from an opt-in status line tee (**⋯ → Usage**) that
  saves the figures and runs your existing status line behind it
  unchanged; turning it off restores the original entry. No network calls,
  no credentials. New helper commands: `statusline-install`,
  `statusline-uninstall`, `statusline-status`, `debug-usage`. With two
  Claude accounts, the line shows the one you're signed in to and the
  tooltip lists the other.

### Fixed

- **An agy conversation resumed in a new tab gets its tab named without
  waiting for its first prompt.** When a conversation moved to a new process and tab within
  one sweep (`agy --c`), its session key never left the running set, so
  AgentDeck skipped refreshing iTerm's tty-to-pane map and left the tab
  unnamed until a hook ran. `ListingSchedule` now tracks each live session's
  process as well as its key, so a new pid triggers a pane listing and tab
  rename.

- **A conversation that ended in its process no longer keeps a second row.**
  After `/clear` or `/resume` the old conversation's row was removed only
  once Claude's registry named the new one. For a session whose registry
  AgentDeck doesn't read (a second Claude config folder) that never
  happened, so two rows pointed at one tab. The old row now also goes once
  the same process has written a newer conversation's snapshot.

- **Headless runs no longer show as sessions.** An agent that runs
  `claude -p` as a command (agy does, for a review) made a row that
  couldn't be clicked, often titled "Chat", and the run was saved for
  restore. Only interactive sessions get rows now: a Claude run started with
  `-p` or from the Agent SDK (by its entrypoint), and a `codex exec` thread, get no row, count
  and notification, aren't saved, and are skipped by a restore if an older
  build saved them. They still count as running, so a restore never starts
  a conversation one of them is busy with. A `claude -p --resume` of an
  open session also no longer takes over its row or removes it when it ends.

- **A partial iTerm pane listing no longer drops the panes it missed.** One
  listing came back with 14 of 31 panes and said nothing, and AgentDeck
  took it as the whole truth: clicks to the missing tabs failed and agy
  tabs were renamed every 15 seconds until the next full listing. The
  listing now counts what it had to skip; a partial one is laid over the
  previous listing instead of replacing it, and one more is asked for.

- **agy sessions still count as agy after agy updates itself.** The update
  renames the running program to `agy.<number>.old`, and AgentDeck matched
  the name exactly, so every agy running across an update failed the
  identity check.
- **A restored agy session can be clicked to its tab before its first
  prompt.** agy reports nothing until you send a message, so a restored
  row had no pane and a click did nothing. It's now found by the process
  holding its conversation's lock.
- **agy conversations you switch away from stop pointing at the tab.** agy
  can move one process to another conversation, and the old one's row kept
  the process: it stayed listed after it ended, its click opened the
  conversation that tab had moved to, and a restore brought it back. The
  conversation a process runs is now read from the lock it holds, so the
  old row goes a minute later, a click goes where the conversation is (or
  says it isn't open there any more), and it isn't saved as open.
- **Restored agy tabs are named after their folder,** not "cd": the shell
  titled the tab after the first word of the typed line and agy sets no
  title of its own.
- **The "not restored again" note shows every name,** says the usual cause
  (a prompt waiting in the tab, such as folder trust), and has **Show** to
  bring that tab forward.

- **"Couldn't focus the pane:" with nothing after it** after a click that
  had in fact reached iTerm. The focus script's one-word answer was taken
  off the pipe but not yet stored when AgentDeck read the result, so a
  success came back empty. Every helper command could lose its output this
  way, a timed-out one too; each chunk is now read and stored in one step
  that the final collection waits for.

- **Edge cases from review.** A waiting reason or Claude error that isn't a
  known category shows as `waiting` or `error`, since it could be text from
  the session. A reservations file that isn't JSON is moved aside instead of
  blocking every restore; one a newer build wrote is still left alone. The
  orphan sweep deletes a damaged snapshot only under its lock and never
  waits for one. `install` removes a stranded helper copy only when no sync
  is running. Your status line command no longer inherits the helper's open
  files. Status line setup gives up on a helper that doesn't answer in 10
  seconds, and Install in the app after a minute. Reading a process's
  arguments can no longer run past the end of the buffer.

- **A notification no longer names a session by its tab title or a
  generated name**, either of which can repeat the conversation. It uses a
  name you set, or the folder.

- **A session moved to the background is one row, and clicking it gets you
  there.** Claude keeps the window and the background job as two sessions,
  and AgentDeck listed both: one reached the window but its state had
  stopped, the other was live but only raised iTerm. The row now shows the
  job's state and opens the window's agents view. A waiting row stays
  flagged after the click, since the window may be on another job. A
  background session with no window now says so instead of raising iTerm,
  and one whose window can't be found says that rather than "no window".
  Restore follows Claude's link to the newest conversation, in old saved
  sets too, and doesn't offer one that's still running under its new id.
  The window isn't recorded as closed while it's open, and a named
  workspace counts the conversation as open once it moves to a job.
- **Claude's spare background workers no longer get a row.** Claude keeps a
  pre-warmed worker ready for background jobs, and it showed up as an
  unclickable row named after its id.
- **agy rows show the conversation's name** (a `/rename`, or the title agy
  generated) instead of the pane's "agy". Read from agy's annotation file
  at launch, on popover open and every 15 seconds; it's kept in memory for
  the row only, so
  notifications still use the pane title or folder.
- **Usage lines on a managed Mac, or when a source stops reporting.** A
  line no longer outlives its source: Claude's and agy's show only while
  their tee is installed and running, any line goes once every window on
  it has reset or its figures haven't moved for a week, and turning a tee
  off deletes AgentDeck's saved figures. With the Claude account
  unreadable, figures filed under an account (possibly a personal one) are
  no longer shown; Codex shows nothing when its newest record has no
  subscription figures, instead of an older one. A tee whose account has
  passed no figures for 30 minutes stops showing the old ones. A Claude policy that sets
  its own `statusLine` now counts as blocking, and a tee installed before
  a blocking policy shows as overridden, not installed, unless it has
  run in the last 10 minutes. The Usage menu
  says when an installed tee hasn't run since setup or the account reports
  no figures. Setup says when the Mac won't run the helper rather than
  calling it too old, and turning the tee off no longer needs the helper.
  "Show Claude usage…" is hidden when Claude's settings folder doesn't
  exist. `CODEX_HOME` is honoured when the app can see it.
- **Codex threads run by Codex's shared app-server daemon (0.166+)** no
  longer point at a dead iTerm pane ("That iTerm2 pane no longer exists").
  Their hooks carry the daemon's pid and the pane it was started from, so
  AgentDeck now ignores both and finds the thread's pane by its title among
  panes running `codex`; ChatGPT threads run by the daemon are recognised
  from Codex's thread records.
- **A Codex thread waiting on a prompt that fires no hook** (an MCP
  server's request, like the browser tool's "Allow Browser use to
  access …?") showed as working indefinitely. A thread whose last tool call
  has had no result for 2 minutes, with nothing else written, now shows as
  waiting ("may need you"), counts in the badge and can notify. Shell
  commands, `wait` and `sleep` are excluded, since they run long; a newer
  prompt or a thread that's no longer running clears it.
- Review fixes (Codex Astra and Fable): daemon-run Codex threads count as
  running while the daemon holds their rollout (restore capture and
  preflight, and they're no longer aged out overnight); pane matching needs
  the exact thread name in the title and never marks a guessed pane
  handled; an ordinary `codex` whose arguments mention "app-server" is no
  longer taken for the daemon; your status line command gets default
  SIGPIPE handling back and is never left running by a cancelled refresh;
  usage figures can't go backwards within a window; uninstalling the tee
  keeps edits you made to other fields and doesn't blank a refresh in
  progress; a tee installed before a managed policy stays removable from
  the menu; a dimmed usage line now means its figures haven't changed in 6
  hours.

### Docs

- **`docs/` for the reasoning behind the code:** `DECISIONS.md` (what was
  chosen, over what, and why), `platform-facts.md` (what each agent, app and
  macOS actually does, with the version, date and how it was checked, plus
  the live checks still owed) and `plans/distribution.md` (signing and
  notarization). AGENTS.md links to them, and says to update them in the
  same commit as the change.
- README corrections: a managed Claude policy doesn't affect Codex or agy;
  ChatGPT-hosted Codex threads expire after 24 quiet hours; the 15-second
  sweep is mentioned instead of "no polling".

## 0.6.0

More agents in one list: Google's Antigravity CLI (`agy`) joins Claude Code
and Codex, and sessions running inside Claude Desktop and the ChatGPT app
are recognised as app-hosted — shown live, their app brought forward on click,
never restored into iTerm. Restores now bypass shell aliases. Adds
AGENTS.md, a map of the codebase for coding agents.

Not yet verified live, as of this release: whether `codex://threads/<id>`
lands on the exact thread (clicks bring ChatGPT forward instead); agy
permission prompts (not detected); the Claude Desktop row label and tag
(covered by tests; no Desktop-hosted session has run since).


### Fixed

- **Codex threads in the ChatGPT app no longer stay forever.** Every
  thread reports the same process — ChatGPT's shared Codex server — so a
  live pid proved the app was open, not that a thread was, and a thread
  interrupted mid-turn sat at "working" for days. App-hosted Codex rows
  now follow the ordinary 24-hour idle limit (a quit app still removes
  them at once) and no longer count as running for restore checks.

### Added

- **Antigravity CLI (`agy`) sessions**, as a third provider with an AG
  badge. Install hooks adds one hook set, `agentdeck`, to
  `~/.gemini/config/hooks.json` (only when `~/.gemini/antigravity-cli`
  exists); your other sets are carried over unchanged, and a set of that
  name that AgentDeck didn't write stops the install rather than being
  replaced. Rows go working → waiting (when agy asks you a question) →
  done, or error with a category from agy's termination reason. Running
  conversations no hook has reported yet — agy reads hooks only at
  startup — are listed from agy's presence locks, without a state, and
  with a folder only when agy's own cache names one unambiguously.
  Restore resumes them with `command agy --conversation <id>`, without
  any alias's flags (no `--dangerously-skip-permissions` sneaking in).
  Permission prompts are not detected. The user's message, tool
  arguments and error text that agy sends with each hook are never
  stored or logged, and agy's prompt history and conversation databases
  are never read.

### Changed

- **Restore types `command claude …` / `command codex …`**, so a shell
  alias or function with the agent's name can't change what a restored
  tab runs.
- **A click brings the right app forward for a session running inside
  one.** The helper now records where each session runs (a terminal or an
  app, from its process ancestry). A session hosted by an app — Claude
  Code inside Claude Desktop, or a CLI in an editor's terminal — focuses
  the outermost app, even when the environment carries an iTerm pane id
  inherited from the shell that launched that app; a pane carried over
  from before is dropped once the session is seen in an app. Sessions in
  iTerm behave as before.
- **Claude Desktop sessions are recognised and never restored.** A Claude
  Code session started from Claude Desktop's Code tab — known by its
  transcript's `claude-desktop` entrypoint, a Desktop scratch-workspace
  folder, or its process ancestry — is shown as "Claude Desktop ·
  <folder>" (a scratch folder reads "scratch YYYY-MM-DD"; a name you set
  yourself wins, with a small "Desktop" tag), and a click brings
  Claude.app forward rather than Desktop's inner bundle or an inherited
  iTerm pane. Workspaces no longer record these sessions, and restore
  skips any already recorded by an earlier build ("runs inside an app")
  instead of resuming them in iTerm; scratch-folder ones are no longer
  offered at all. Sessions Desktop only lists through Remote Control are
  ordinary terminal sessions and are unchanged. Desktop's own session
  files and titles are never read.

## 0.5.1

### Compatibility

- **Two versions of AgentDeck can now run side by side** — a source
  build beside the installed app, or an older copy launched after an
  upgrade — without one destroying the other's data. Snapshots and
  workspace entries for a provider this version doesn't know are kept as
  written, never deleted or overwritten; a workspace file it can't read
  at all is left untouched instead of replaced; and an older app no
  longer downgrades the shared hook helper (it compares versions before
  replacing it, and counts a newer helper as healthy).
- **0.5.1 is the minimum for mixed versions.** 0.5.0 still deletes
  snapshots it can't decode after an hour and can overwrite a workspace
  file holding an entry it doesn't know, so don't run 0.5.0 beside a
  newer build.
- Snapshots are now schema 3 (two optional host fields, not yet written);
  older builds ignore them.

### Added

- **Works on a Mac with a managed Claude Code policy.** AgentDeck reads
  the organization's policy (never writes it). When the policy runs only
  its own hooks, AgentDeck stops offering to install hooks and leaves
  `settings.json` alone, shows Claude as "off by policy" rather than
  broken, and keeps listing sessions from Claude's own session files.
  Permission modes the policy refuses are left off restore commands.
- **`CLAUDE_CONFIG_DIR` is honoured** for session files, transcripts and
  the settings file AgentDeck edits, from the environment, the policy, or
  the user's own settings. It used to assume `~/.claude` everywhere.
- **A restore says why a session didn't start.** Claude asks whether to
  trust the home folder on every launch, so sessions in `~` always stop at
  that question after a restore; the follow-up message now names them and
  says what to answer. Sessions that started but are waiting on a question
  in their tab (usually Claude asking before resuming a long, idle
  conversation) are named too, instead of being counted as restored.
- **A restored Codex session is confirmed by its process.** Codex runs no
  hook until the first message after a resume, so it used to stay
  "not yet running" (and reserved) until you typed something in it.
- **No Codex or no iTerm2 is a state, not an error.** Without Codex the
  footer shows it as not applicable and nothing is written to `~/.codex`;
  without iTerm2, restore explains why it can't run.

## 0.5.0

Restore your agent sessions after a reboot or an iTerm restart, a list
that finally shows every live Claude session, and a round of fixes from
three rounds of independent review.

Not yet run live, as of this release: the banner after a reboot (covered
by unit tests; restoring after quitting iTerm and from the menu has been
used), **Locate…** for a moved folder, and the new single-quoted hook
command under Codex (verified under Claude Code).

### Added
- **Bring sessions back after a reboot or an iTerm restart.** AgentDeck
  remembers the agent sessions running in each boot and can resume each
  conversation in its folder: a banner after a restart offers the
  previous boot's sessions; the footer menu offers groups of sessions
  that closed together ("Closed 11:05 — 30 sessions") and every boot it
  still remembers; and **Save open sessions as workspace…** keeps a named
  set to restore any time. Each session comes back as
  `cd <folder> && claude --resume <id>` (or `codex resume <id>`) typed
  into a new iTerm tab, with Claude's permission mode when a hook
  recorded it.

  What it stores is a folder, a session id, the permission mode and a
  name you set yourself — never the command a session was started with,
  which can carry a prompt or a credential. Restore builds its command
  from the id, which must be a UUID, and refuses folder paths that are
  relative or contain control characters. Sessions already running,
  folders that moved (with a Locate… to point at the new one) and
  missing conversations are skipped by name. Launches go five at a time
  once iTerm answers, and a session launched — or possibly launched — is
  not launched again until it is seen running, across relaunches.

  Limits: the default iTerm profile must start a POSIX shell; a session
  found only through Claude's registry has no recorded permission mode
  and comes back in your default; the window/tab layout isn't restored.
- **Rows found through Claude's registry can be clicked to their pane.**
  They had no recorded pane id, so a click said the session wasn't in a
  terminal AgentDeck could focus. The pane is now found from the agent's
  controlling terminal.
- **Every live Claude session is listed, not just the ones hooks saw.**
  Hooks only report sessions running when they fire, so a session
  started before the hooks were installed — or one whose snapshot aged
  out while it sat idle — was invisible. The development machine showed
  **15 rows for 36 live sessions**, and two of the missing ones were
  blocked waiting on the user, one of them for 72 days.

  AgentDeck already read Claude's registry
  (`~/.claude/sessions/<pid>.json`) on every reload but only consulted
  it through a snapshot's pid, so sessions without a snapshot fell
  through. It now also treats that registry as a discovery source,
  filtered to live processes whose start time is consistent with the
  session's — enough to reject an obviously recycled pid, though not a
  proof of identity, so a stale row remains possible.

  A snapshot always wins where both exist; `done` and `error` are never
  inferred from a registry status. No subprocess is involved:
  `claude agents --json` returned exactly this set when compared on a
  36-session machine, but shelling out from a GUI app would mean finding
  a binary at a version-named path that gets pruned on update. Codex has
  no equivalent registry and stays hook-only.

  Clicking a row now only marks it handled when it can actually take you
  to the session. Discovered rows have no recorded pane, so otherwise a
  click would clear a blocked session's badge and leave you elsewhere.

  Sessions already blocked when this first runs don't all fire a
  notification at once — the backlog starts its cooldown instead.

### Changed
- **Row order is simpler.** Sessions that need you still sort first;
  everything else is now newest first, whatever its state. It used to be
  grouped as working, then ready, then acknowledged — and since a done
  session is acknowledged automatically half an hour after finishing, one
  that finished an hour ago sorted below sessions idle for two months.

### Fixed
- **A session blocked all evening was notified again every hour.** One
  refresh where it briefly didn't read as waiting ended the "episode", so
  the hourly cooldown re-armed it (seen in the log: the same session at
  19:56 and 20:56 with no restart between). An episode now ends only
  after two refreshes in a row, and a newer wait that arrives without a
  gap is recognised as a new one.
- **A session that moved to a new process kept its old pane.** If a
  session resumed elsewhere and its hook was missed, a click could focus
  the old tab and mark the session handled. The live process from
  Claude's registry now replaces the recorded one, and the stale pane is
  dropped.
- **`/clear` left the old conversation's row behind for as long as the
  process ran.** It is removed once the registry names the new session
  for that process.
- **Two copies of AgentDeck could delete a lock file a hook was holding**
  while tidying old ones. Cleanup now only removes the file it locked.
- **Reinstalling hooks with an apostrophe in the helper path added a
  duplicate hook each time**, and installing into a symlinked config
  replaced the link with a regular file. Both fixed.
- **Codex conversations weren't checked before restoring**, though the
  docs said they were. Restore now asks Codex's database, and skips a
  conversation it doesn't have — on the development machine, six Codex
  sessions that were opened and closed without a message had no saved
  thread to resume.
- **Workspace files could store a name you didn't set.** Claude builds
  before about 2.1.248 don't record whether a name was generated; those
  are no longer stored.
- A node/bun process counts as Claude only if it is running Claude.
- **A second wait could stay hidden behind the first one's
  acknowledgement.** If a session was answered and blocked again with no
  hook in between, both sources still said "waiting", so the new wait
  kept the old one's time and an acknowledgement of the first covered
  it. A newer registry wait now counts as a new wait.
- **A reused pid could hide a session's real registry entry.** The
  registry was looked up by the snapshot's pid first; if that pid now
  belonged to another session, the right entry was never consulted.
- **Restarting AgentDeck re-announced long-blocked sessions** and
  re-applied the first-run quieting, so a session blocked at startup
  could stay silent as long as AgentDeck kept being restarted.
  Notification cooldowns and already-announced waits now survive a
  relaunch.
- **A live but quiet Codex session lost its row after seven days.**
  Verified-live agents are no longer expired for being quiet.
- **Hook commands double-quoted the helper path**, which still lets the
  shell expand `$(…)` and backticks in it. They are single-quoted now;
  existing installs stay healthy and are rewritten on the next install.
- **The installer and snapshot locks failed open**, proceeding unlocked
  when the lock couldn't be taken. Both now fail closed, the snapshot lock
  also re-checks that the file it locked is still the one at its path,
  and the installer re-checks the config immediately before replacing it.
- **A timed-out subprocess could block forever** if it ignored SIGTERM or
  something else held its output open. It is now killed with SIGKILL and
  its output is read without waiting for end-of-file.
- Session counts in the menu-bar badge were computed before duplicate
  rows were removed, so a doubled session could be counted twice.
- **The 0.4.1 Codex model-freshness fix was inert.** `modelObservedAt`
  was set on every hook event but left out of `CodingKeys`, and since an
  explicit `CodingKeys` also drives the synthesized encoder, it was
  dropped on write. The reader therefore always saw nil and fell back to
  ranking by the snapshot's write time — the exact behaviour the field
  was added to replace. The tests passed because they called the
  decision function directly and never went through the store; there is
  now a round-trip assertion over a populated snapshot covering today's
  fields. (It is not automatic: a future optional field left nil in the
  fixture could still slip through.)
- **Long-running sessions disappeared from the list.** Claude Code
  installs each release as `~/.local/share/claude/versions/<version>` and
  prunes old ones on update, so a session that has been running a while
  is executing a binary that no longer exists — and `proc_pidpath`
  returns ENOENT for it. That cost the snapshot its pid, which dropped it
  from the 7-day live cap to the 24-hour idle one, so any session quiet
  for a day was deleted. The effect was backwards from what you'd want:
  the longer a session ran, the more likely it was to vanish. Observed on
  a session running since July, on a build pruned in October. The
  executable path now falls back to argv[0] (`KERN_PROCARGS2`), which is
  copied at exec time and survives the binary being replaced or removed.
- **Prompt text could appear in a row title and a notification.** Codex
  fills `threads.title` with the user's first message unless the thread
  was renamed, and nothing in its schema distinguishes the two. AgentDeck
  displayed any such title under 60 characters, on the theory that short
  text is a label — but length is not provenance, and "Help me research
  this problem" is a prompt at 29 characters. The column is no longer
  selected at all, so prompt text never enters the process; a Codex row is
  named only by an explicit `/rename`. This contradicted the README's
  metadata-only promise, which is now accurate and notes the old
  behaviour.
- **Editing your CLI config could lose a concurrent save, and could skip
  its own backup.** The installer read the whole config, modified it in
  memory and wrote it back with no check that it hadn't changed meanwhile,
  so a save by Claude or an editor in that window was overwritten —
  atomic replacement prevents a torn file, not a lost update. The backup
  was taken with `try?`, so a failure to write it didn't stop the edit,
  and old backups were pruned before the new write succeeded. Now: edits
  abort if the file changed, a backup must succeed first, pruning happens
  only after the edit commits, a failed edit strands neither a temp file
  nor a misleading backup, concurrent AgentDeck installs are serialized by
  a lock, and the staging file is created private so a copy of a `0600`
  config is never briefly world-readable.
- **A session's lock could be deleted while held.** Neither `open()` nor
  `flock()` updates mtime, so a long-lived session's lock file aged past
  the one-hour sweep and got unlinked underneath its holder; the next
  helper then created the same path, got a different inode, and locked
  that — two writers each believing they were serialized. Acquiring a lock
  now refreshes it, and the sweep only reclaims locks it can prove are
  unheld.
- **The app could delete a snapshot a helper had just written.** Its
  re-read-then-delete ran outside the lock the helper writes under, so an
  event arriving in that gap was discarded — losing a live session's row.
  Both steps now happen under that lock.
- **`--version` did nothing.** The README documented it, but the app
  binary never handled it: the flag fell through to "run the app". So did
  every unrecognised `--flag`, which meant a typo silently started a
  second menu-bar instance racing the live one over the same state files.
  Both now exit — `--version`/`-v` print, `--help`/`-h` print usage, and
  an unknown long option exits 64. Single-dash arguments still launch
  normally, since LaunchServices and Xcode pass their own (`-psn_…`).

## 0.4.1

Patch release for 0.4.0, whose row-model feature shipped with a
provenance bug: once the two sources for a Codex model disagreed, the
stale one kept winning. Found by an adversarial review of the 0.4.0 code,
along with four more in the same area.

### Fixed

- **A blocked background session no longer reports a dead end.** A Claude
  session started from a slash command runs as `claude --bg-pty-host`
  reparented to launchd: no terminal pane, no window, nothing to focus.
  Clicking it said so — accurately, and uselessly, while the session sat
  on a permission prompt. Those rows now say where the prompt is actually
  answered: the agents panel of the session that spawned it. Detected via
  the `sessionKind` Claude records in the transcript, read off the same
  entry the model already comes from.
- **A stale model could outrank a fresher one indefinitely.** Ranking the
  hook payload against Codex's sqlite used the snapshot's write time, but
  an event that omits the model still advances that while carrying the old
  model forward — so once the two disagreed, the stale value kept winning
  for as long as the session stayed active. Snapshots now record when the
  model was actually *reported*, and the sqlite read is timestamped before
  it runs rather than after, so a hook landing mid-read can't be ranked
  older than the cache that missed it.
- **Transcript facts refresh while the popover is open**, not only when it
  opens — a `/model` switch, or a background session appearing, used to
  stay wrong until the popover was reopened.
- **Only an assistant turn can report the model.** A transcript record of
  another type carrying a `model` key was accepted, which would have
  mislabelled both the model and (via `sessionKind` on the same record)
  the focus explanation. Verified against 48,694 real records.
- **The oldest entry in the read window could be dropped.** The tail read
  assumed it always began mid-record and discarded the first one; when the
  window opened on a record boundary that threw away a real turn, and a
  window holding only that turn came back empty.
- The README described stale `waiting` as a Codex-only limitation. It
  applies to Claude background sessions too — they write no
  `~/.claude/sessions/<pid>.json`, so there's no registry entry to
  reconcile against.

## 0.4.0

### Added

- **Each row shows the model it's running** — "Opus 5.5", "Opus 5.5 1M",
  "Fable 5.1", "Astra 6", "Sol 6.1" — instead of hiding it in the tooltip,
  which still carries the raw identifier. Names are derived by rule rather
  than from a lookup table, so a model that ships tomorrow still renders
  sensibly, and an id in a shape the rules don't cover is passed through
  untouched rather than mangled.

  Picking the model turned out to be the hard part, because each available
  source is wrong in a different way. Measured across 23 live sessions:
  Claude's hook payload and its transcript agreed 19 times; of the rest,
  one payload reported `claude-fable-5-1` for a session whose transcript
  was 160 of 160 `claude-opus-5-5` (confirmed wrong by the person running
  it), and three payloads carried a `[1m]` long-context qualifier the
  transcript never records. So the transcript names the model and the
  payload contributes the qualifier when both agree on which model it is.
  For Codex, `state_5.sqlite` is read when the popover opens, so a hook
  event that lands after that read wins over the cache.
- **GUI-hosted sessions are now first-class.** Agents launched by an app
  rather than a terminal — e.g. a Codex session running inside ChatGPT.app —
  have no iTerm pane, so clicking their row used to just say so. It now
  brings the owning application to the front, and the tooltip says which
  ("Click to bring ChatGPT to the front"). Terminal panes still win when
  present; the apology message is reserved for sessions with neither.

## 0.3.0

Deep-review round (three evidence streams + an adversarial plan review).

### Fixed

- **Snapshots could be wrongly deleted or wrongly kept.** Liveness now uses
  process identity — a live pid is trusted only if that process started at or
  before the snapshot's last update — so a recycled pid is detected directly.
  This replaces a `KERN_BOOTTIME` guard that drifts forward across sleep/NTP
  and could delete a session started right after login (which, if waiting,
  never came back).
- **Registry reconciliation silently no-op'd** when Claude omitted
  `statusUpdatedAt`, resurrecting the 13h-stale-`waiting` bug. It now falls
  back to the registry file's mtime, using one value for both the comparison
  and the corrected timestamp (so an unchanged entry can't re-arm an ack).
- **`idle_prompt` no longer counts as waiting** — an idle agent isn't blocked
  on you, and counting it inflated the badge.
- Old snapshots with no `schemaVersion` decode instead of being swept as
  corrupt. Concurrent `Stop`/`SessionEnd` for one session can no longer
  resurrect a removed snapshot (per-key lock). A tab closing mid-enumeration
  no longer aborts the whole title/focus fetch.
- Focus-failure and status messages set during popover close are now actually
  shown (they were cleared before first display).

### Changed

- **Notifications: at most one per session per hour**, even across separate
  blocks (183 banners in 26 days, one session 20×, drove this). Two-phase so
  an acknowledged session's suppressed alert no longer disarms the episode.
- **Done sessions auto-acknowledge after 30 minutes** — they stay in the list
  but leave the attention count and sink in the sort.
- Empty-state messages are provider-specific and put filter-no-match first.
- Reloads are debounced (250ms) and hook-install health is cached by file
  mtime, cutting repeated full parses of settings.json/hooks.json under load.
- The helper installs itself atomically, ignores `AGENTDECK_STATE_DIR` from
  the inherited environment (only the app/tests honor it), and `status`
  reports `helperPresent` (not an implied SHA match).

### Added

- Error rows show the failure kind (rate limit, billing, server); row
  tooltips show model / effort / tokens.
- Compatibility verified against Claude Code 2.1.266 and Codex CLI 0.147.0.

## 0.2.0

### Fixed

- **Live sessions were silently forgotten.** The 24-hour idle cap ran before
  the liveness check, so any running session that went a day without a hook
  event had its row deleted — and because a session blocked on the user emits
  no events at all, it could never come back. Observed in production: five
  live Claude sessions with no rows. Live processes now get a 7-day backstop
  (kept only for same-user pid reuse); pid-less snapshots keep the 24h cap.
- **`waiting` rows went stale and real blocks were missed.** No hook fires
  when a permission prompt is answered, so rows sat at `waiting` for hours
  after the block cleared — and a block that arrived without a hook never
  showed at all. AgentDeck now reconciles against Claude's own session
  registry (`~/.claude/sessions/<pid>.json`), preferring whichever
  observation is newer, and shows *why* a session is blocked.

### Changed

- **The menu-bar badge counts only blocking states** (waiting/error).
  Finished sessions used to be counted too, so the badge was never zero and
  stopped being a signal; `done` is now a muted secondary count you can clear
  in one click.
- The menu-bar glyph reflects the most urgent state instead of being static.
- Row titles prefer each provider's own session name (Claude's registry,
  Codex's `/rename`), so they no longer depend on iTerm being readable.
- Paths are abbreviated (`~/…/parent/leaf`) instead of eating half the row.

### Added

- Notification when a session is genuinely blocked (permission prompt,
  elicitation, subagent input) longer than a threshold
  (default 5 minutes; set `waitAlertMinutes` to 0 to disable).
- Keyboard navigation: ↑/↓ to move, Return to focus, ⌘1–9 to jump.
- Filter field once more than 8 sessions are listed.
- Right-click a row: focus, dismiss without focusing, copy path, reveal in Finder.
- A warning marker on sessions running unsupervised (`bypassPermissions` /
  `dontAsk` for Claude, sandbox-disabled or approval-never for Codex).
- Codex rows read model, effort, tokens, branch and approval mode from
  `~/.codex/state_5.sqlite` (read-only).
- Failures that used to be silent are now visible: no iTerm pane recorded,
  iTerm not running, and denied Automation permission (with a settings link).
- Health-aware empty state, "Copy diagnostics" button, and the version is
  shown in the UI, in `agentdeck-hook status`, and via `--version`.
- Accessibility: VoiceOver labels on rows, health shown by symbol as well as
  colour.

### Packaging

- The app bundle is signed with a stable identifier, so macOS no longer
  revokes Automation/Notification grants on every upgrade.
- `NSAppleEventsUsageDescription` explains the iTerm2 prompt.

## 0.1.0

Initial public release: menu-bar monitor for Claude Code and Codex sessions
via lifecycle hooks, with click-to-focus for iTerm2 panes.
