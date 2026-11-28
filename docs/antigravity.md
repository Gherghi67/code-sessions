# Antigravity CLI sessions

cs can launch a named session with Google's Antigravity CLI (`agy`) while
keeping the session's files, notes, and workspace under the same `.cs/`
directory that Claude Code and Codex use. cs starts `agy` in the session with
the session's context handed over, and a hook records the conversation so a
reopen resumes exactly that one and `agy`'s edits reach recovery. The same
plugin carries cs's skills, as `/cs:<name>`, brings `cs -msg` mail into the
conversation ([Mail](#mail)), and shows cs's status line under `agy`'s own
([Status line](#status-line)).
Engine switching uses `/cs:switch <target>`. Rotation uses an exit and a fresh managed launch.

## Launching

```bash
cs investigate --engine antigravity
```

The engine is chosen as for the other two: `--engine` on the command, then the
session's saved preference, then `CS_DEFAULT_ENGINE`, otherwise Claude. An
Antigravity launch saves `antigravity` as the session's engine just before
`agy` starts, as Codex does, so cs commands run inside it see that engine and
`cs investigate` opens it under Antigravity again.

cs runs the `agy` it finds on `PATH`. Set `AGY_BIN` to an executable path when
it is installed elsewhere (`cs -spawn` carries it into the tmux window). The
memory index in the session rule is read with Python 3, which setup already
requires. When either is missing, cs stops before creating anything and names
what to install:

```bash
curl -fsSL https://antigravity.google/cli/install.sh | bash
```

`agy` must be signed in for the current user. cs does not configure its
credentials or read its conversations under `~/.gemini/`. The one thing cs
writes there is its own plugin, with the hook and the skills (see below).

The first interactive open of each new session folder or feature worktree
shows `agy`'s folder-trust dialog, which asks
"Do you trust the contents of this project?" and keeps the answer in
`~/.gemini/antigravity-cli/settings.json` (`trustedWorkspaces`). Whether cs's
hook waits for that answer has not been checked live (see
[Recovery copies](#recovery-copies)). If the hook does not run, nothing is
bound and the next open starts a new conversation.

## What cs hands over

Claude gets the session protocol from `CLAUDE.local.md`, and Codex gets it as
startup instructions. `agy` reads workspace rules from `.agents/rules/*.md` at
the root of the folder it runs in, and keeps a rule whose front matter says
`trigger: always_on` in every turn. At each launch cs writes the session's facts
there, in `.agents/rules/cs-session.md`: the session's name, folder and actor,
where its objective, summary, memory, and narrative live, the cs executable,
and the memory index (`.cs/memory/MEMORY.md`). This is the same engine-neutral
context Codex receives.

- The file carries cs's mark (`<!-- cs:antigravity-session-context -->`). cs
  rewrites only a file with that mark. If you have your own file at that path,
  the launch stops and asks you to move it aside.
- If `.agents`, `.agents/rules`, or the rule itself is a symbolic link, the
  launch stops. cs never writes through a link out of the session.
- In a git checkout, cs adds `/.agents/rules/cs-session.md` (anchored at the
  session folder, glob characters escaped) to the checkout's `info/exclude`, so
  the file never shows in `git status`. The entry is added once the rule is
  written, so a launch refused over a rule of yours adds none. cs leaves your
  own `.agents/` files and `.gitignore` alone. The file is built beside the
  rule under a name `agy` does not load and renamed into place from inside the
  rules folder, entered by its physical path, so a folder swapped for a link
  while the rule is written gets nothing.
- While it carries the mark, the rule counts as cs's own, like a
  `CLAUDE.local.md` with cs's sentinel. Retiring a feature takes it with the
  worktree instead of moving it to the trash. `cs -rm --force` and the picker's
  delete count a session's `.agents` as cs's when it holds nothing but this
  rule. Any other file there, or the rule without the mark, is yours and is
  listed. A retire refuses over the rule without the mark, as it does over a
  `CLAUDE.local.md` of yours, because cs's exclude is what hides it from git.

Rules have a size budget in `agy`, so a very long memory index can be cut at a
line boundary. The full index stays in `.cs/memory/MEMORY.md`.

The launch also exports the session identity (`CS_SESSION_NAME`,
`CS_SESSION_DIR`, `CS_SESSION_META_DIR`), `CS_RUN_ENGINE=antigravity` and
`CS_BIN` into `agy`, so cs commands the agent runs find the session. Claude's
conversation variables are cleared so a launch from inside Claude does not leak
them.

## The cs hook

`agy` loads every folder under `~/.gemini/config/plugins/` that holds a
`plugin.json`, and runs the hooks its `hooks.json` names; a plugin is on unless
`agy plugin disable` turned it off. The installer writes cs's own plugin,
`~/.gemini/config/plugins/cs/`, wherever `agy` is on `PATH` (or `AGY_BIN`
names it) or `~/.gemini/antigravity-cli`, `agy`'s own folder, exists, whatever
engines the install chose:

- `plugin.json` and `hooks.json`, with one named hook, `cs-session`:
  `cs -antigravity-hook pre-invocation` before each model call,
  `cs -antigravity-hook post-tool-use` after each tool (matcher `*`), and
  `cs -antigravity-hook stop` when a turn's loop ends ([Mail](#mail)).
- `scripts/`, holding the recovery consumer (`autosave-commits.sh` and the
  three files it sources), as Codex gets under `$CODEX_HOME/hooks/cs/`.
- `skills/`, holding cs's skills: the same files `~/.claude/skills/` and
  `$CODEX_HOME/skills/` get (see [Skills](#skills)).

The folder is cs's whole. An install rewrites both files; it never merges into
them. A folder of that name is cs's when its `hooks.json` is cs's, or, with no
`hooks.json`, when it holds only what an install or removal of cs leaves
there: cs's own `plugin.json`, a `scripts/` and a `skills/` folder, and the
`.hooks.json.XXXXXX` and `.plugin.json.XXXXXX` temporary files of an install
cut short, each empty or holding what cs writes. Any other folder of that name
(a `hooks.json` or `plugin.json` that is not cs's, or anything else at its top
level), or one where the folder, `hooks.json` or `scripts/` is a symbolic
link, is kept as it is with a warning, and neither the hook nor the skills are
installed. Without
`jq`, which tells cs's files from yours, every folder of that name is kept.
While cs's `hooks.json` is there, `skills/` does not decide whose the folder
is. cs deploys its skills only into a `skills/` that is a folder of the
plugin's own, and its recovery scripts only into such a `scripts/`: a file of
either name, or a link at `skills/`, is kept and named, and the hook is still
installed and removed. Inside `skills/`, a skill folder that is a link and a
file where a skill folder belongs are kept and named, a skill of yours under
another name is never touched, and cs deploys the rest. With no `hooks.json`,
a `skills/` that is a link or a file keeps the folder yours, as `scripts/`
does.
`cs -uninstall` removes only the files cs wrote: a script or skill file you
changed stays and is named, a skill of yours stays, and the next install
takes the folder back. The uninstall also removes cs's `plugin.json`, and
`agy` loads no folder without one (`agy plugin list`, 1.4.12), so a skill you
left in cs's plugin stays on disk but no longer reaches `agy`. Keep your own
skills in `~/.gemini/config/skills/`, not in cs's plugin. `cs -doctor` under
Antigravity reports whether the hook is
installed, names a cs that is there, has its recovery consumer
(`scripts/autosave-commits.sh`), and is not switched off in
`~/.gemini/config/config.json` (`agy plugin enable cs` turns it back on); for
a folder holding only what cs left, or a hook without its recovery consumer,
it says to run `setup.sh` again. A launch whose hook lacks the recovery
consumer says that edits are not autosaved. Run from the checkout cs was
installed from, `cs -doctor` also compares the plugin's skill copies with the
source, as it compares Codex's, wherever an install would write them (`agy`
on `PATH` or its own folder present).

A plugin was picked over a workspace `<session>/.agents/hooks.json` because it
is written once at install, outside the folder the agent writes. It needs no
git exclude, never meets a `.agents/hooks.json` of the project's, and serves
every session and feature worktree. `agy` runs it for every `agy` run on the
machine. Outside a cs launch of an Antigravity session (no
`CS_RUN_ENGINE=antigravity`), the hook prints `{}` and exits. That costs about
50 ms per model call and tool call.

Every hook prints `{}`, which decides nothing, and exits 0, so it never blocks
or fails a turn. It acts only for the run that holds the session's lease.

## Skills

The installer copies cs's skills into the plugin's `skills/` folder: the same
`SKILL.md` files and helper scripts Claude and Codex get, never a separate
Antigravity copy of their text. `agy` names a plugin's skills after the
plugin, so they are `/cs:checkpoint`, `/cs:wrap`, `/cs:sweep` and so on, in
the `/` menu and in the list the model reads.

| Skill | Under Antigravity |
| --- | --- |
| `checkpoint`, `summary`, `sweep`, `wrap`, `store-secret`, `prose-hygiene`, `write-as-me` | Need no capability Antigravity lacks, and run as under the other engines. `write-as-me` still learns from Claude Code transcripts only. |
| `rotate` | Writes and arms the shared handoff. In a run that takes rotation through `/clear` (`agy` 1.5.10 or later with cs's SessionStart entry) it then asks you to run `/clear` and send `go`, otherwise to `/exit` and reopen with `cs <name> --from-handoff` ([Rotation through /clear](#rotation-through-clear)). |
| `feature` | Spawns the feature with its brief ([Spawn briefs](#spawn-briefs)). Its result mail shows at the next prompt, or keeps a turn going that ends after it came ([Mail](#mail)); `/cs:finish <feature>` lands it ([Finishing a feature](#finishing-a-feature)). |
| `finish`, `switch` | Run only when you type them. `switch` carries a handoff to Claude or Codex through a managed exit. `finish` lands and retires a feature ([Finishing a feature](#finishing-a-feature)). Outside a cs session, `switch` stops for want of a session, and `finish` stops when it cannot tell which folder it was loaded from, since `cs -engine skill-dir` needs a session too. |

- **Explicit-only skills.** `finish` and `switch` carry
  `disable-model-invocation: true`, the key Claude Code reads. `agy` reads it
  too and lists them with `model_invocable: false`, so the model never starts
  them on its own judgment. Codex ignores the key and needs
  `agents/openai.yaml` beside the skill; `agy` needs nothing extra.
- **Arguments.** `agy` substitutes no arguments placeholder: it hands the
  model the skill's text with your message. The skills read their arguments
  from that message, as they do under Codex (`/cs:checkpoint before the
  refactor`).
- **Why the plugin.** The global folder `agy` reads skills from,
  `~/.gemini/config/skills/`, is yours. cs already owns its plugin folder, and
  install, uninstall and doctor already handle it, so nothing cs writes can
  meet a skill of yours: your own `~/.gemini/config/skills/rotate/` stays
  yours and stays `/rotate`. The cost is the `cs:` prefix. `agy plugin
  disable cs` switches the whole plugin off in
  `~/.gemini/config/config.json`, and `agy plugin list` then shows it
  `enabled: false` with its skills still named. Whether the model still
  sees a disabled plugin's skills was not checked.
- `agy` keeps an empty `~/.gemini/antigravity-cli/plugin_data/cs/` for the
  plugin. That folder is `agy`'s, and cs leaves it alone.

This was checked against `agy` 1.4.11 on 2026-11-02, with no model call.
`agy plugin validate --strict --json` counts all 11 skills in cs's plugin and
reports nothing but its note that the plugin has no logo. One
`agy -p "/skills" --output-format json` run, which `agy` answers locally,
read a copy of the plugin in a scratch workspace (`.agents/plugins/cs/`) and
listed the skills as `cs:<name>`, with `cs:finish` and `cs:switch`
`model_invocable: false` and the others `true`. That `agy`
substitutes no placeholder comes from its binary: it holds no `$ARGUMENTS`
string, and it wraps an invoked skill's text in a `<SKILL>` block. No model
turn checked it, and no skill has yet run in a live `agy` turn. The test
suite runs the validate check whenever `agy` is on `PATH`.

## Reopening

The hook binds the session to the conversation its run works in:
`.cs/local/antigravity-conversation` holds that conversation's ID, and
`cs -engine` shows it. `agy` hands every hook the ID as `conversationId`. The
binding is written at the first model call of the run, so a run left before
any turn (with `/exit`, a sign-in that never finished, a crash at start)
records nothing.

| Open | What `agy` gets |
| --- | --- |
| `cs <name>` on a terminal, once a conversation is bound | asks `Continue previous Antigravity conversation? [Y/n]`; `y` or Enter adds `--conversation <id>`, `n` starts a new conversation |
| `cs <name>` unattended (no terminal) | `--conversation <id>` |
| `cs <name>` in the spawn's own window, its seed staged | `--conversation <id>` when one is bound, then `--prompt-interactive <kickoff>`; asks nothing ([Spawn briefs](#spawn-briefs)) |
| `cs <name> --resume` | `--conversation <id>`; requires a bound conversation or a recoverable handoff receipt |
| `cs <name> --resume-conversation <uuid>` | `--conversation <uuid>`; binds the selected conversation when its first prompt reaches the model |
| `cs <name> --fresh` | a new conversation |

- The run's first conversation to reach the model is the session's: the one a
  reopen named, a new one, or one picked with `/resume` before the first turn.
  Of the conversations the run meets later, one started with `/clear` or
  `/new` takes the session at its first model call
  ([Rotation through /clear](#rotation-through-clear)). One that held the
  session earlier in the run takes it back when you return to it with
  `/resume` and type a prompt; a subagent's, or any other opened with
  `/resume` mid-run, has its own ID and leaves the binding alone.
  The hook keeps track of this in a private directory of the run, under
  `~/.cache/cs/antigravity-runs/`, outside the session folder.
- A fresh start keeps the old binding until the new conversation reaches the
  model. Then cs rebinds and records the rotation on the session's timeline.
- The binding lies in the session folder, which the agent can write, so cs
  checks it before every launch: anything but a UUID (or the legacy word below)
  stops the launch before `agy` starts.
- Sessions bound by an earlier cs hold the word `latest`, which names no
  conversation: that cs wrote it before `agy` started, so the folder may have
  none, and `--continue` would open a parent or child folder's. Their next open
  asks nothing and starts a new conversation, and `--resume` refuses. The hook
  replaces the word with the new conversation's ID, and from then on they
  resume by ID. To go back to an older conversation of the folder, pick it with
  `/resume` before the first turn.
- `cs -conversations` lists Antigravity conversations (`antigravity:<id>`) as
  it lists Claude's and Codex's, with the bound one marked `[current]`.
- Without the hook installed, a launch says so: nothing is bound, and every
  open starts a new conversation.

### Carrying a conversation across engines

Reopening a session under Antigravity after a run under Claude or Codex offers
to carry the newer conversation over on an attended plain open (`y` carries over, `e`
resumes an earlier Antigravity conversation when one is bound, `n` starts fresh;
`r` and `d` join when a rotation handoff is pending). Reopening under Claude or
Codex after an Antigravity run offers Antigravity's newer conversation in the
same menu (a legacy `latest` binding is skipped).

- **Into Antigravity (Claude / Codex → Antigravity):** On agy 1.5.19 with an
  initialized CLI project, cs opens a new conversation with the carried user
  and assistant messages already in the scrollback. You can read them before
  sending a prompt. Tool calls and results are carried as text. Opening the
  conversation sends no model request.
  If the installed version or storage can't use native replay, agy opens an
  idle composer and cs injects the history once on your first prompt. The
  fallback uses system-message chunks bounded to 32,000 UTF-8 bytes.
  Your first prompt binds the new conversation as a transplant. Exiting before
  sending a prompt preserves the earlier binding and prints the resume command
  if a native conversation was saved. A native carry binds only when the
  imported conversation reaches the model. With fallback carry, sending the
  first prompt in a different conversation selected with `/resume` cancels
  the carry for that launch.
  A direct `-finish` open gives its kickoff priority. In an encrypted session,
  native history and fallback payloads stay in the vault. The fallback payload
  is checked against its SHA-256 digest before injection.
- **Out of Antigravity (Antigravity → Claude / Codex):** `cs-codex-thread`
  reads the imported prefix and `transcript_full.jsonl` from `agy`'s brain
  directory (or from the vault home in an encrypted session) without following
  symlinks. User prompts,
  assistant replies, tool calls (`run_command` mapped to native `Bash` /
  `CommandExecution` rows, other tools to `mcp__antigravity__*` /
  `McpToolCall` with server `antigravity`), clipped tool outputs, shell exit
  codes, errors, and compaction checkpoints (`CHECKPOINT`) cross over;
  Antigravity's thinking and internal system messages stay behind. Earlier
  carried chunks injected by cs are preserved on round-trips.

## Launch options

| cs option | `agy` flag |
| --- | --- |
| `--model MODEL` | `--model MODEL` |
| `--effort LEVEL` | `--effort LEVEL` (`agy` accepts `low`, `medium`, `high`, `xhigh`, `max`) |
| `--approve-for-me` | `--mode auto`: edits and safe commands run without asking, and irreversible actions still ask |
| `--native-approval`, or neither | no mode flag, so `agy`'s own default or saved Agent Mode applies |

As with Claude, Antigravity keeps its native approval default unless you ask
for automatic approval. In the picker (`cs -tui`, `e` on a session), the Engine
row cycles Claude, Codex, and Antigravity with Left, Right, or Space.

## Status line

Each launch hands `agy` cs's status line for that run only:

```
--settings '{"statusLine":{"command":"/Users/you/.local/bin/cs-statusline-agy","stack_with_default":true}}'
```

`agy` applies `--settings` to the run and never saves it, so
`~/.gemini/antigravity-cli/settings.json` stays as it was, and an uninstall has
nothing there to take back. The command is the install folder's
`cs-statusline-agy` (`CS_INSTALL_DIR`), quoted as one shell word when its path
needs it, as the hook's is.

`stack_with_default` keeps `agy`'s own line, with its mode, model and effort,
and draws cs's under it. cs's line shows the session, its notes and unread
mail, git, the context once the first turn has run, and the quota. It is
`cs-statusline` itself, run by a small adapter, so its layout, colors and
`CS_STATUSLINE_*` settings are the ones you use under Claude
([Status line](statusline.md)). The model and cost segments show nothing
here, since `agy`'s line already carries the model.

The quota reads as Claude's limits do: `5h` always, `wk` from 50% used, amber
at 70 and red at 90, with the time to reset once a window is tight. `agy`
reports a fraction left per bucket. Its own line showed none of them in a live
1.5.9 run with up to 12% used; it was not watched nearer a limit. On a Google
AI Pro account the buckets were `gemini-5h`, `gemini-weekly`,
`gemini-argon-wtu-weekly`, `3p-5h` and `3p-weekly`, names `agy` does not
document. Each window takes the most-used bucket ending in `-5h` or `-weekly`
of the running model's family: the `gemini-` buckets for a Gemini model, the
`3p-` buckets for any other. A bucket named for one model, such as
`gemini-argon-…`, counts for every model of its family, so a window can read
higher than the running model has used, never lower. A family with no bucket
for a window leaves that window out, buckets for any other window (a daily
one, say) are not drawn, and no quota shows until `agy` names the model.

Claude's logo and attention shade are omitted under Antigravity.
Mail and queue counts show unread messages and pending queue items.
Read mail with `cs -msg` and manage tasks with `cs -queue`.

| `agy` payload field (1.5.9) | What cs's line does with it |
| --- | --- |
| `session_id`, `cwd`, `workspace.current_dir` | the same fields Claude Code sends |
| `context_window.used_percentage` | the ctx gauge, once `context_window_size` and `total_input_tokens` are above 0; before the first turn `agy` reads 0, where Claude Code sends nothing |
| `terminal_width` | the band layout's width; the default quiet layout does not use it |
| `quota.<bucket>.remaining_fraction`, `reset_time` (`reset_in_seconds` when the time is missing) | the `5h` and `wk` windows, as Claude Code's `rate_limits` |
| `model` | which quota buckets count; not drawn |
| `cost`, `agent_state`, `plan_tier` and the rest | not used |

The band uses all reported terminal columns under Antigravity, whose frame
defaults to zero rather than Claude Code's four columns. A live agy 1.5.9
render used all 80 reported cells without an inset. `CS_STATUSLINE_FRAME`
overrides that default; `CS_STATUSLINE_COLS` sets the final width directly.

A launch passes no status line, and `agy` shows only its own, when:

- the status line is off: `cs -statusline disable` (recorded in
  `~/.config/cs/statusline-antigravity-off`, which `cs -statusline enable` and
  `cs -uninstall` remove), or `CS_STATUSLINE_DISABLE=1`;
- `agy`'s `settings.json` names a `statusLine` of yours, which a run setting
  would cover, or is not a JSON object cs can read;
- `cs-statusline-agy`, or the `cs-statusline` beside it, is not installed
  (setup installs both where `agy` is);
- the `agy` on `PATH` does not list `--settings` in its `--help`.

`cs -doctor` in an Antigravity session names which. `cs -statusline enable`
and `disable` report the Antigravity side as well; it takes effect at the next
launch. Use `cs -statusline enable antigravity` or
`cs -statusline disable antigravity` to change only Antigravity's line,
leaving Claude's registration, Codex's configuration and the installer's
decline marker untouched. These scoped commands also work when Claude's
settings file cannot be read. Antigravity deliberately keeps an independent
choice: a no to the installer's Claude status-line question
(`~/.config/cs/statusline-declined`) leaves the line on under `agy`.

Changing `CS_STATUSLINE_DISABLE` in a cs configuration file takes effect at
the next repaint if that run already has the command. If the setting was
on when agy started, cs passed no command; re-enabling then needs a relaunch.

The run override itself is not saved. Explicit agy `/statusline` commands
can still change its settings: on agy 1.5.9, `disable` saves a disabled
status line, which cs respects on later launches, and `delete` clears it.
After deletion, a later cs launch can supply cs's line again. Use
`cs -statusline disable antigravity` to keep cs from supplying it.

`agy` repaints the line on events: a state change (starting, working, idle)
or a key. It has no timer, so a mail or git change shows at the next event,
where Claude Code also repaints once a minute. The adapter tells
`cs-statusline` it draws for Antigravity, and the render then writes none of
the files Claude Code's bar keeps in `.cs/local`: `context-pct`, which the
rotation nudge and the queue's context breaker read, the `limits` stamp, and
the width record the cs mod reads. `agy` turns a custom line off after a run
of failures, so the adapter always exits 0 and prints nothing when it has
nothing to draw.

These facts come from a live `agy` 1.5.9 run with a recording command in
place of the adapter: the payload before and after one turn, the environment
the command inherits (cs's session variables reach it), repaints only on
events, colors and Powerline glyphs passed through, and a 4-second command
still drawn.

## Rotation

Run `/cs:rotate <purpose>` inside the session. The shared skill writes and
arms a lineage-stamped handoff. Then either run `/clear` and send `go`
([Rotation through /clear](#rotation-through-clear)), or run `/exit` and
reopen from your shell:

```bash
cs investigate --from-handoff
```

The saved engine remains Antigravity. You can also reopen normally and answer
`r` at the pending-handoff prompt. `--from-handoff` takes the armed handoff,
or the lexicographically last unconsumed handoff when none is armed, using
the same manager selection as Claude and Codex. A selection from another
checkout is identified in the prompt. With none pending, the launch refuses.

cs passes the shared rotation context through `agy --prompt-interactive`;
this starts the next step without an extra `go`. It never puts the handoff
into the always-on rule. On the first PreInvocation, cs binds that exact
conversation, marks the selected handoff `consumed` with `consumed_by`, clears
only its matching marker, and records a timeline event with reason `handoff`.
Repeated model calls and subagent conversations do not consume it again.
A later resume uses only `--conversation <id>`, with no handoff prompt.

Before starting agy, cs journals the launch intent in its private cache
(`launch-handoffs/<workspace identity>/antigravity/`). The first hook claims
the consumer ID separately before changing the handoff or binding. A
receipt directory must be owned by you, mode 700, and outside the session,
`/tmp`, `$TMPDIR` and configured sandbox writable roots. A receipt failure
is retried in the same conversation or repaired at the next
launch before any handoff can be offered again. Recovery refuses while state
is unwritable; repair it and reopen with `--resume` to avoid replaying work.
This also restores the first binding when its write failed: cs inspects
protected recovery state during the resume precheck and repairs it only after
acquiring the session's run lease.

A launch cancelled or failed without a consumer receipt leaves the handoff
pending and the previous binding intact, but is ambiguous: the missing hook
does not prove that no work ran. cs refuses another launch until you inspect
native agy history and repair the cached intent. Do not retry that attempt
with `--from-handoff`. Once the hook
has bound the conversation, its receipt stays spent even if agy later fails;
reopen with `--resume` to recover that conversation. A missing or disabled cs
plugin, an unavailable `--prompt-interactive` flag, or failure to create cs's
private cache directory refuses rotation and leaves the handoff pending.

`Y` or Enter at the picker resumes the previous conversation; `n` and
`--fresh` start a bare conversation. Those choices, explicit `--resume`, and
unattended ordinary opens disarm the marker while leaving the handoff pending.
`d` discards the selected handoff. Cancelling the picker leaves it armed.

Antigravity's native `/clear` (alias `/new`) resets context, and `/exit`
(alias `/quit`) closes the CLI; see the [native command reference](https://antigravity.google/docs/cli/reference).
Engine switching uses the managed exit described below.
The capabilities listed under [Capabilities and limits](#capabilities-and-limits) remain unavailable. Native approval settings and
explicit model/effort options follow the ordinary launch behavior.

### Rotation through /clear

With `agy` 1.5.10 or later and a cs plugin that has its SessionStart entry,
`/cs:rotate` can carry the handoff through `/clear`. For a manual rotation,
it ends with **Run `/clear` now, then send `go`**. Antigravity starts
no turn by itself after `/clear`, so the message is needed; any message works,
and one with its own content takes precedence over the handoff. At that
message's first model call cs points the session at the new conversation,
marks the armed handoff `consumed` with `consumed_by`, removes its marker,
records the rotation (reason `handoff`) on the timeline and hands the model
the same rotation context a `--from-handoff` launch gives. A `/clear` with
nothing armed moves the session the same way, quietly: the always-on rule
already restores the session's context in every conversation. Either way the
mail follows the session, and the next `cs <name>` resumes the new
conversation. When [automatic rotation](#automatic-clear) is available,
the final line gives the configured delay before cs types `/clear` and `go`.

cs tells the conversation `/clear` started from a subagent's by what `agy`
1.5.10 was measured to send ([below](#checked-against-agy-1510)): SessionStart
fires for a new conversation, a subagent's included, but never for one opened
with `/resume`; a prompt was typed into the new conversation (`lastUserInput`),
where a subagent's carries `""`; and its first model call starts with that
prompt (`initialNumSteps` 1), where a subagent's starts empty. All of them must
hold, at the conversation's first model call, in the run that holds the
session's lease. A conversation opened with `/resume` takes the session back
only if it held it earlier in the same run, such as the first conversation
after a `/clear` or `/new` detour: at the first prompt typed into it, the
binding, the mail and the next `cs <name>` return to it, the lineage records
the return, and an armed handoff stays armed for the next `/clear`. Any other
conversation opened with `/resume` leaves the binding alone, as under Codex.

Each launch decides whether its run takes this route: `agy --version` must
be at least 1.5.10 and the plugin must have usable SessionStart and
PreInvocation commands. Otherwise `/clear` leaves the session on its first
conversation, `cs -engine supports clear_rotation` exits 1, `/cs:rotate`
gives the exit/reopen line, and `cs -doctor` names the cause. A spend the
handoff store refuses keeps the marker, so the next `/clear` loads the same
handoff again; the new conversation is told why. In an encrypted session the
handoff and its marker are the vault's; a `.cs/private` that came mid-run in a
session launched without one is left alone. So is a marker in files git tracks, which came with a pull: the session still
moves, nothing is spent, and the new conversation is asked to tell you why,
in cs's own words. What git tracks and how to stop it stay out of the
conversation, since the model could act on them; cs refuses the next open of
the session and prints both.

#### Checked against agy 1.5.10

On 2026-11-17, in one interactive run (`agy` 1.5.10, the TUI in a private
tmux server, a temporary plugin that logged every hook's payload and
environment, removed afterwards), with one subagent started through
`invoke_subagent`, then `/clear`, `/resume <id>`, and `/new` with a second
subagent that its parent sent a follow-up:

- A subagent's conversation fired SessionStart, PreInvocation, PostToolUse
  (its `send_message` back), PostInvocation and Stop, in the same `agy`
  process, with an ID of its own; `ANTIGRAVITY_CONVERSATION_ID` in its hooks'
  environment was its own ID too.
- Its `lastUserInput` was `""` at every event, the follow-up turn included,
  and its first model call had `initialNumSteps` 0. Every main conversation's
  events carried the prompt typed last: the run's first, the ones `/clear`
  and `/new` started (`initialNumSteps` 1 at their first call), the one
  `/resume` opened, and the parent's turns its subagent's answer woke.
- `/clear` and `/new` fired nothing until the next prompt, then SessionStart
  and PreInvocation for the new ID. `/resume <id>` fired no SessionStart.
- `agy`'s own index (`conversation_summaries.db`) records a subagent's parent,
  but its row was missing at a subagent's first model call once in two, so cs
  does not read it.
- A PreToolUse handler that answered `{}` made `agy` deny the tool: its
  `decision` is required. cs registers no PreToolUse.

The route itself was then run live the same day, with this cs installed, in a
scratch session on `agy` 1.5.10: a subagent's conversation left the binding
alone; `/cs:rotate` found `clear_rotation` and ended with **Run `/clear` now,
then send `go`**; after `/clear` and `go` the session was bound to the new
conversation, the handoff was `consumed` by it and its marker gone, the
timeline recorded the rotation with reason `handoff`, and the reply began by
reading the handoff and appended its `## Successor report`. `agy`'s exit line
named the new conversation, which the next `cs <name>` resumes.

### Automatic /clear

As cs does under Codex ([Codex](codex.md)), a watcher cs runs beside `agy`
types `/clear` and then `go` into the terminal for you, at typing speed,
through the terminal's simulated-input call (TIOCSTI). It waits twenty
seconds after a turn of the session's conversation ends with a handoff armed
and nothing left running in the background. `agy`'s slash menu offers
`/clear` as the letters arrive and the Enter runs it; `go` starts the new
conversation, which takes the session and the handoff as described above.

The count runs once for each handoff. `agy`'s Stop hook cannot show you
anything, so no line announces the count at the end of each turn, as Codex
shows one: `/cs:rotate`'s last message says it is coming. A message you send
first stops it for good, and the `/clear` is then yours. Anything else that
starts a model call stops it the same way, such as a background task or a
subagent that finishes and wakes the conversation. A handoff armed later
gets its own count.

How the watcher decides when to type

- All four hook events (SessionStart, PreInvocation, PostToolUse, and Stop)
  cancel the deadline and remaining keys. A newer event also prevents an
  overlapping Stop from publishing its deadline. The typist holds the same
  lock when checking cancellation and sending each key. PreInvocation runs
  before each model call. A turn has to report `fullyIdle` to start a count.
- **Only the session's conversation counts**, only a turn that ended
  normally (`NO_TOOL_CALL`), only in the `agy` this launch started, and only
  while this run holds the session's lease. Subagents, `/btw` side questions
  and conversations opened with `/resume` that do not hold the session start
  none. Neither does an `agy` the agent starts inside the run, which inherits
  the run's environment: cs counts only a Stop whose hook `agy` itself ran
  (its parent process is the one the launch started).
- **Arming a switch** with `cs -switch` cancels the count and any keys still
  to be sent, including `go` if only `/clear` has gone in. Use `/exit` to
  take the switch.
- **The deadline is kept out of the agent's way**, in the run's own directory
  in cs's cache (`antigravity-runs/<run id>` under `CS_CACHE_DIR`, by default
  `~/.cache/cs`), made mode 700 before `agy` starts and removed when the run
  ends. When that directory lies in the session, `/tmp` or `$TMPDIR`, which
  `agy` can let the agent write without asking, the launch says the automatic
  `/clear` is off for that run. `agy` has no OS sandbox by default, so the
  agent can still write cs's cache through a command or edit that `agy`
  approves or that you approve: approving one that writes there would let it
  plant a deadline.

Where the keys land

- Approval prompts can appear even in Antigravity's Auto mode. The watcher
  sends ordinary terminal input. If an approval prompt takes focus, it can
  receive Enter. Use `CS_ANTIGRAVITY_CLEAR_GRACE=0` at launch for manual rotation.
- An unsent draft in the composer when the count ends gets
  `/clear` appended and goes to the conversation you are in; that prompt then
  stops the typing, so no `go` follows. Send or clear a draft first. An
  overlay open at that moment, such as `/tasks`, takes the keys instead of
  the composer.
- A model call that comes while cs types stops its remaining keys; the ones
  already typed stay in the composer.

`CS_ANTIGRAVITY_CLEAR_GRACE` sets the seconds (default 20, `0` turns the
count off), and `CS_ROTATE_FORCE_CTX=off` (or `0`) at launch turns it off as
under Claude and Codex. The watcher requires `clear_rotation`, four enabled
hooks from the launching cs build, and a terminal that takes simulated
input. The launch probes the terminal before `agy` starts
(`python3` with TIOCSTI; Linux refuses a user who is not root while
`dev.tty.legacy_tiocsti` is 0). Otherwise the launch prints one line saying
why, `session.log` keeps it, and the `/clear` stays yours.
`cs -engine supports auto_clear` exits 0 inside a run with a live watcher.
`cs -engine auto-clear-grace` prints the effective delay in seconds there.
The launch stops the watcher as soon as `agy` exits and flushes the
terminal's input then only when keys of cs's may still be unread (from its
first key until half a second after its last Enter), so they do not run in
your shell.

#### Checked against agy 1.5.12

On 2026-11-19, in one interactive run (`agy` 1.5.12 in a private tmux
server, a temporary plugin that logged every hook's payload, removed
afterwards): a background process in the terminal typed `/clear` at 100 ms a
key and Enter half a second later, and the slash menu ran it; `go` two
seconds later started a new conversation, whose first PreInvocation carried
`lastUserInput` `go`, `invocationNum` 0 and `initialNumSteps` 1. A turn that
left a background command running ended with `fullyIdle` false; when the
command finished, PostToolUse and then PreInvocation fired for the turn it
woke. In the mode that asks before commands, the approval prompt appeared
about two seconds after its PreInvocation with no hook in between, its
default choice running the command. A Stop answer cannot show text without
continuing the turn; a PostInvocation `errorMessage` can, but that hook does
not say which model call ends the turn.

### Forks

`/fork` copies the current Antigravity conversation. In an open cs run, the
original conversation keeps the binding, unread cs mail, and any armed
rotation. Antigravity 1.5.12 gives a fork its own conversation ID without a
SessionStart hook, and prompt history is shared by terminals in the same
workspace. To move the session to the fork, type `/exit` from the fork and
copy the UUID from agy's printed resume command. Run
`cs <name> --resume-conversation <uuid>` and send a prompt. When that prompt
reaches the model, the binding and unread mail follow the selected
conversation. The rotation stays armed. If you exit before sending a prompt,
the previous binding stays in place.

## Switching engines

Invoke `/cs:switch claude` or `/cs:switch codex` inside Antigravity. The shared
skill writes and arms a rotation handoff, then runs `cs -switch <target>`.
Type `/exit`; cs reopens the session under that target in the same terminal.
Antigravity requires an explicit target. Claude and Codex still default to
each other; name `antigravity` to switch into it.

Switches start a fresh conversation by default. Add `--resume` to deliver the
handoff as the first new prompt in the target's recorded conversation. Without
a recorded UUID (including a legacy `latest` binding), cs starts fresh instead.
Explicit model, effort and approval options apply to the target launch;
Antigravity defaults to native approval and maps `--approve-for-me` to `--mode auto`.

Both fresh and resumed Antigravity targets require the enabled binding hook
and use the protected handoff journal described above. If agy received the
prompt but no consumer was confirmed, follow the recovery instruction with
`--engine antigravity --resume` and inspect native history when needed. Never
replay an ambiguous attempt with `--from-handoff`.

`cs -switch cancel` removes the switch and keeps the handoff armed. To continue
it under Antigravity, exit and run `cs <name> --engine antigravity --from-handoff`.
An unsuccessful source exit leaves the handoff armed without relaunching.
An encrypted session switches to Antigravity like any other; the relaunch runs
on its vault home ([Encrypted sessions](#encrypted-sessions)).

## Mail

Mail sent with `cs -msg` reaches the session's conversation through the cs
hook, as it does under Claude and Codex:

- **At each prompt.** The first model call of a turn gets the unread mail as a
  system message. It holds at most five messages, each cut at 160 characters and
  wrapped in `<cs_mail>` tags, with a note that their text is not the user's.
  The mail comes back at every prompt until `cs -msg` reads it.
- **At the end of a turn.** A turn that ends on its own, with mail that no wake
  has announced yet, goes on: Stop answers `continue`, and `agy` gives the
  model the reason, `Unread cross-session mail (N), new from "<sender>". Run
  cs -msg to read it.` followed by the same advice Claude's wake gives. It
  names five senders at most, one per message, from the first JSON object of
  its file, as Claude's wake does. Each message wakes once (`woke` lists
  those announced), a session wakes at most
  `CS_MAIL_WAKE_MAX` times (5) between prompts (`wakes` counts them), and
  `CS_NO_MAIL_WAKE=1` turns the wake off. `woke` and `wakes` live in cs's
  cache, one directory per session (`~/.cache/cs/antigravity-mail/`), outside
  the session folder, which the agent can write. Only a turn that ends
  `NO_TOOL_CALL` wakes: it is the only end known to be the model's own normal
  one. A headless `agy` 1.5.8 turn that used a tool (`read_file`) ended so on
  2026-11-14, and so did every turn typed into an interactive 1.5.9 run on
  2026-11-15, none of which used a tool. Any other end stays as it is: a turn
  the user stopped, one that failed, one `agy` cut off at a limit, one a hook
  ended, an injected response, and `TERMINAL_STEP_TYPE`, a stop on a step type
  `agy` treats as terminal, whose list `agy` does not document and which may
  hand control back to the user. If an interactive turn that uses tools turns
  out to end that way, mail that came during it waits for the next prompt.
- Only the session's own conversation, in the run that holds its lease, gets
  mail. One started mid-run with `/clear` or `/new` becomes the session's at
  its first model call, before the digest is read, so the mail follows it
  ([Rotation through /clear](#rotation-through-clear)). One that held the
  session earlier in the run and that you return to with `/resume` takes it
  back at the first prompt typed into it, before the digest is read, so the
  mail follows it back. A subagent's conversation has an ID of its own, and
  so does any other opened with `/resume` after the first turn: they leave
  the binding alone and get neither the digest nor the wake. To have mail
  reach such a conversation, reopen (`/exit`, then `cs <name>`) and pick it
  with `/resume` before the first turn, which binds it
  ([Reopening](#reopening)). Mail that
  git tracks came with a pull, a merge or
  a checkout, so it is neither shown nor woken for.

`agy` has no event for a conversation sitting idle at its prompt, so mail that
comes then waits for the next prompt. Claude's idle wake (FileChanged) has no
counterpart here. An install made before the wake existed has no Stop entry:
`cs -doctor` says so, and running `setup.sh` again adds it.

Checked against `agy` 1.5.8 on 2026-11-14, with a temporary plugin and two
headless turns:

- A PreInvocation answer `{"injectSteps": [{"systemMessage": {"systemMessage":
  "..."}}]}` reached the model, and the next turn (a `--conversation` resume)
  still had it.
- `invocationNum` was 0 at the first model call of each turn and counted every
  later call, Stop continuations included. cs shows the mail at 0.
- A Stop answer `{"decision": "continue", "reason": "..."}` ran the loop again
  with the reason as a system message. `continuationActive`, which the hooks
  guide documents as the guard against a Stop hook that keeps continuing,
  stayed false at every Stop, so cs's wake guards itself. `agy` stopped after
  ten continuations on its own.

Checked again against `agy` 1.5.9 on 2026-11-15, in one interactive run with
the prompts typed into the TUI:

- `invocationNum` went back to 0 at each prompt, and the system message
  injected there reached the model each time.
- After a Stop `continue`, the next model call had `invocationNum` 1, and
  `continuationActive` was still false at the next Stop.
- `/clear` started a new conversation, with an ID of its own, and fired
  SessionStart for it. No hook payload told it from the run's first; what
  tells it from a subagent's was measured on 1.5.10
  ([Checked against agy 1.5.10](#checked-against-agy-1510)).

Mail delivery needs `agy` 1.5.9 or later, and mail after `/clear` 1.5.10;
`cs -doctor` warns below each.

## Encrypted sessions

An encrypted session (`cs -encrypt`) runs `agy` with `HOME` set to
`.cs/private/antigravity-home`, a folder in its vault. `agy` has no setting
that moves its state and resolves everything from `$HOME`, so its
conversations, brain, summaries, history, logs and caches are born in the
vault and never reach `~/.gemini/antigravity-cli` in plaintext.

Every command `agy` starts inherits that `HOME`. The home therefore holds a
link to each entry of your own home except `.gemini`, so git, gh and ssh
find their files, and macOS finds your login keychain through `Library`.
Inside `.gemini`, everything links back to your `~/.gemini` except agy's own
state (`antigravity-cli`, `antigravity`, `history`, `tmp`) and `GEMINI.md`.
In `antigravity-cli`, `hooks.json`, `bin`, `builtin`, `updater` and
`installation_id` link back. So agy's login, configuration, plugins, hooks,
skills and sandbox profiles are your own, and stay outside the session, where
agy's terminal sandbox keeps commands from changing them. A grant you give
for all projects is saved in your `~/.gemini/config/config.json` in
plaintext, as in any agy session.

`antigravity-cli/settings.json`, which holds your permission rules and the
folders you trust, cannot be a link: agy replaces the file whenever it saves
it, which replaces a link (measured on agy 1.5.10, answering a folder trust).
Each open copies yours in. What the run saves there (this folder's trust, a
rule you allow always) stays in the vault, in effect until the next open,
which copies yours in again; so agy asks to trust the folder at each open,
as Codex does. The hooks keep the copy as the run began, taken at the
run's first model call: a command that changes it gets it put back, without a
word, since agy's own saves change it too. agy did not reload the file when it
changed on disk mid-run. Each open also copies in agy's onboarding records
(`cache/onboarding.json`, `cache/nux_state.json`), without which agy runs its
onboarding again, data-use consent included.

cs run from inside the session (its hooks, the status line, a `cs` command
the agent runs) goes back to your own home first. The launch passes that home
as `CS_ANTIGRAVITY_SHARED_HOME`.

The session's context is not written to `.agents/rules/cs-session.md` in an
encrypted session, where it would sit in the session folder in plaintext. It
goes into the vault home's `.gemini/GEMINI.md`, which agy loads as a global
rule, followed by your own `~/.gemini/GEMINI.md` when you have one. The
launch removes a workspace rule of cs's that a run before the encryption
left, along with any marked temporary rule left by an interrupted write.
`cs -encrypt` removes those files too. A linked or inaccessible
`.agents/rules` path must be repaired before conversion or encrypted launch.
Handoffs, their marker, mail and the
session log are the vault's (`.cs/private`), as under Claude and Codex.

agy's terminal sandbox lets commands write anywhere in the workspace, so the
links in the vault home can be changed by them, though the files they point
to cannot. A command could swap a link for a file of its own, or plant a name
your home does not have, such as a `.zshenv` that a command you approve to
run outside the sandbox would read. cs therefore makes the home match yours
again at every open, after every tool (PostToolUse) and before every model
call (PreInvocation). Whatever does not belong is moved aside into
`.cs/private/antigravity-home.moved/<time>/`, never deleted, and its link is
restored. The open says what it moved; during a run, the next model call stops
the turn with an error line for you and a system message for the model. A new
entry in your home is linked, and a removed one unlinked, without a word. Two
cases still get through: a command that swaps a link and uses it before its
tool call ends, and a background process that races the checks; such a
process could also change the settings copy just before a `/clear`, which
matters only if agy reloads its settings for a new conversation (not
measured). `cs -doctor` names what the next open would move.

The open refuses when agy has no login in `~/.gemini`
(`jetski-standalone-oauth-token`; sign in once outside the session), when the
vault is not mounted, and when `antigravity-home` is a link or not a folder.
Encrypted launches also require enabled PreInvocation and PostToolUse hooks
from the cs build that opens the session, and a run directory in cs's
protected cache. A missing or replaced vault stops the next model call.
Native private state such as conversations and history must use regular
paths inside the vault. cs refuses links in that state, including links
inside conversation folders.
agy did not rewrite its login file when it refreshed its access token
(unchanged from 2026-11-09 to 2026-11-19 across daily use), so the link holds;
a file the next open finds in its place is moved aside like anything else,
and your login linked again.

Measured on agy 1.5.10 (2026-11-19): agy ran on such a home, listed cs's
plugin through the links and found the login keychain, and a model turn wrote
its conversation, brain, summaries and logs into the home and nothing into
`~/.gemini/antigravity-cli`. A rule linked into `.agents/rules` from outside
the folder was not loaded in that run, while `~/.gemini/GEMINI.md` was.

## Capabilities and limits

`cs -engine` under Antigravity reports `launch`, `exact_resume`,
`startup_context`, `recovery_autosave`, `memory_index`, `rotation`, `engine_switch`,
`spawn_brief`, `feature_finish`, `mail_delivery` and `task_queue`, plus `clear_rotation`
inside a run whose launch found rotation through `/clear` usable
([Rotation through /clear](#rotation-through-clear)), and `auto_clear` inside
one whose watcher types the `/clear` for you ([Automatic /clear](#automatic-clear)).
`cs -engine supports <capability>` exits 1 for everything else.
Skills that check before relying on a capability refuse cleanly
([Skills](#skills)).

| Not available under Antigravity yet | What cs does instead |
| --- | --- |
| A wake for mail that comes while the conversation sits idle at its prompt | `agy` has no event for that moment, so the mail shows at the next prompt ([Mail](#mail)). |
| Mail and the binding in a conversation the run never bound, opened with `/resume` or `/fork` after the first turn | The bound conversation keeps the digest and wake. Reopen and pick the conversation with `/resume` before the first turn ([Mail](#mail), [Forks](#forks)). `/clear` and `/new` move the session, and a conversation that held it earlier in the run takes it back when you return to it with `/resume` ([Rotation through /clear](#rotation-through-clear)). |
| `--remote` | Claude only. |

A feature worktree (`cs <base>@<feature> --engine antigravity`) launches like
any other session, with its own rule and the shared exclude entry.

## Walk-away task queue

Use `cs -spawn worker --engine antigravity --task "first" --task "second"`
to stage a task seed, or `cs <session> -queue add "task"` to stage tasks in
an existing session. cs leaves the tasks staged until it can verify that
the active Antigravity sandbox protects the native history and the queue
cache. Current agy releases expose no way to verify that policy, so
`cs <session> -queue start` refuses and the tasks stay queued. You can open
a staged spawn seed under Claude with `cs worker --engine claude`.

A queue-enabled launch also requires agy 1.5.13 or later, the current cs
hooks, and unencrypted storage. In a verified run, the main conversation
works on one task at a time and agy's approvals still apply.

cs checks the native transcript for the task and its final reply before
marking it done. The protected queue record keeps a receipt and a SHA-256
digest for checking the queued text at completion. A reported failure, too
many tool failures, or an unconfirmed reply parks the queue with the
current task still present.
After eight deliveries per arm, or when earlier continuations leave too
little room in the turn, the remainder stays queued. Context and quota
remain available on the status line when configured. The queue uses its
fixed task cap to bound the run.

Use `cs <session> -queue list` and `cs <session> -queue log` to see what
completed or parked. A spawned worker sends its spawner a notice when
it finishes the queue or parks. Re-arm from your own shell with
`cs <session> -queue start`.

## Spawn briefs

`cs -spawn <name> --engine antigravity --brief <file>`, and the `feature`
skill under `agy`, stage the brief as under the other engines and open the
session in a tmux window. That window's open writes the brief to
`.cs/brief.md`, records the spawner in `.cs/local/spawned-by`, and starts
`agy` with the kickoff as its first prompt (`--prompt-interactive`): read the
brief, begin, and report back with `cs -msg <spawner> -k result "..."`. Where
the session already has a conversation, the window resumes it with the
kickoff and asks nothing, since nobody sits at it. That holds while a rotation
handoff is pending too, as Enter would: the window disarms the rotation marker
and leaves the handoff unconsumed, and the next attended open still offers it
with `r`. Resuming with the kickoff passes `--conversation <id>` and
`--prompt-interactive` together. agy 1.5.2's `--help` lists both and states
no conflict between them, but no live run has combined them yet. cs checks
every flag it passes against that `--help`, which agy 1.5.5 prints on stderr
with status 0, so cs reads both streams.

The kickoff is sent at most once. The seed is spent before `agy` starts, so no
reopen sends it again. When a run ends before its first model call, cs cannot
tell whether `agy` did any work, as with a rotation that records no consumer.
It says so and leaves the brief in place for the agent to read at the next open.
Codex instead keeps a receipt and retries, because its thread history shows
whether a turn started.

The cs hook is that evidence, and the binding a reopen needs. Without a usable
one (missing, switched off in `~/.gemini/config/config.json`, or naming a cs
that cannot run), the brief still goes in, since cs spends the seed itself.
The open names the hook instead of doubting the kickoff, and says the next
open starts a new conversation that knows nothing of the spawn, with the brief
still in `.cs/brief.md`.

`agy` takes one first prompt. An open that carries a rotation handoff keeps
the seed staged for a later open, and so does an `agy` whose `--help` does not
list `--prompt-interactive`. A seed with tasks also stays staged when the
launch lacks the [Antigravity queue prerequisites](#walk-away-task-queue).
You can open it under Claude with `cs <name> --engine claude`. An open
outside the spawn's window shows any other seed and asks before taking it, as
under Claude and Codex. Without a terminal, it leaves the seed staged.

## Finishing a feature

Type `/cs:finish <feature>` in the base's `agy`, or open the base with
`cs <base> --engine antigravity -finish <feature>` (the TUI's merge picker
arms the same). The finish skill runs as under the other engines: it
captures the feature's commit, merges it into the base, reports the PR's
state and retires the worktree.

- **The skill's folder.** `agy` hands a typed explicit-only skill its text but
  no path: on 1.5.2, a probe skill typed as `/csprobe:where` got "The user has
  explicitly invoked the (csprobe:where) skill ... Here are its contents:" and
  could not name its folder. So the skill asks cs: `cs -engine skill-dir finish`
  prints `~/.gemini/config/plugins/cs/skills/finish`, where the installer put
  it, and the skill runs `scripts/finish.sh` from there. It never searches the
  disk for another `finish.sh`.
- **`-finish`.** The open sends one first prompt (`--prompt-interactive`)
  that names the task and that `SKILL.md`, and asks `agy` to follow it as if
  you had typed `/cs:finish <feature>`. It is prose rather than a typed
  `/cs:finish`, since whether `agy` resolves a slash command in that prompt
  was not measured. When the plugin has no `finish` skill (run `setup.sh`
  again) or the `agy` on `PATH` does not list `--prompt-interactive`, cs
  refuses before it migrates, locks or unarchives the base and before it asks
  about a pending handoff. A rotation handoff you choose with `r` takes
  the open instead, and cs prints the `-finish` command to run again. A staged
  spawn seed waits for a later open.
- **Questions.** Where the skill asks you to choose, it uses `agy`'s
  `ask_question` tool. On 1.5.5, `agy changelog` lists fixes to its prompt,
  and the instructions built into the binary tell the model to "Use the
  ask_question tool for asking questions to the user" (`strings` on the
  binary).
- **Approvals.** In Auto mode `agy` asks before a command that leaves its
  terminal sandbox or a destructive Git or file command, unless its own
  review clears it. `finish.sh` asks GitHub for the PR state, and the
  integrate and retire entries write the base's `.git` and remove the
  worktree beside it, so expect to approve them.
- **Measured.** On 2026-11-11, agy 1.5.5 (Gemini 4 Argon) landed and retired
  a feature both ways, on a scratch base with no GitHub remote. Opened with
  `-finish feat`, it read the named `SKILL.md` outside its workspace without
  asking. Typed as `/cs:finish feat2` in a new conversation, the skill first
  ran `cs -engine skill-dir finish` and took `scripts/finish.sh` from the
  folder it printed. Both times `agy` asked before every command the skill
  ran (`finish.sh prepare`, `-integrate-feature`, `finish.sh report`,
  `-retire-feature`), and one approval each was enough. The integrate and
  retire entries ran from `agy`'s terminal and passed cs's check that the
  base's lock belongs to that conversation. No question came up, so
  `ask_question` was not exercised.
- **Retiring while the feature is open.** An Antigravity base has no Stop hook
  that runs a staged retire. While the feature's own conversation is live, the
  retire refuses and says so: close that conversation, then run
  `/cs:finish <feature>` in the base again.

## Recovery copies

`agy`'s PostToolUse payload carries the call it ran. `write_file` and
`edit_file` name the file in `args.Path`, and a call that succeeded has an
empty `error`. The hook turns each such edit into the shared `files_changed`
event (`_cs_antigravity_adapter_files_changed` in `lib/25-engine-events.sh`).
The recovery consumer then snapshots it to
`refs/worktree/cs/session/<conversation id>`, as it does for Claude and Codex.
If staging outlasts the hook's 10-second limit, or the run loses its lease
before it can publish, the previous autosave remains available.
An edit a shell command makes through `run_command` names no file, so it is
not snapshotted. The same is true of shell edits under the other engines.

When you reopen the same conversation in the same worktree after an
interrupted managed run, `cs` shows the saved changes if they differ from
what is already on disk. The offer appears before `agy` starts. Press `r`
to restore to the working tree, `v` for a command to review the saved patch,
`d` to discard the recovery copy, or Enter to keep it for a later reopen.
The review command disables replacement refs, external diff tools, and text
conversion.
Noninteractive opens also keep the copy for later. A clean exit keeps the
ordinary autosave ref without creating an offer.

Restore requires the snapshot's base to match the current `HEAD`. Files
already on disk as saved are skipped. If a remaining file has staged or
conflicting working-tree changes, `cs` leaves the recovery copy available
for individual review. If `HEAD` moved, the base is unknown, or the snapshot
includes a submodule change, review the saved patch and recover individually.
Older autosaves without run information remain available for manual review.

`cs -engine` prints the bound conversation as `conversation:`. List the
recovery and ordinary autosave refs newest first, then review or restore a
file by hand using the chosen ref. The last command writes the selected
version to the working tree, so compare it with your current file first.

```bash
git -C <session> for-each-ref --sort=-committerdate refs/worktree/cs/antigravity-recovery/ refs/worktree/cs/session/
git -C <session> diff <ref> -- <file>
git -C <session> restore --source=<ref> -- <file>
```

The design was checked against `agy` 1.4.10 on 2026-10-30: two headless turns
confirmed that an always-on rule in `.agents/rules/` reaches the model and that
`--continue` reopens the folder's conversation. The hook was checked against
`agy` 1.4.11 the same day, with a temporary plugin under
`~/.gemini/config/plugins/` and two headless turns:

- The plugin loaded with no entry in `config.json`.
- Hook commands got the run's environment and ran in the plugin's folder.
- A new conversation fired SessionStart, then PreInvocation before each model
  call. A `--conversation <id>` resume fired PreInvocation with the same ID
  and no SessionStart.
- The edits arrived as `write_file` and `edit_file` with an absolute `Path`.

The `hooks.json` shapes come from the hooks guide built into `agy` 1.4.11
(`strings` on the binary, section "Lifecycle Hooks"), not from a live run:
SessionStart, PreInvocation and Stop (the latter from 1.5.8's guide) take a
flat list of handlers, PostToolUse groups them under a `matcher`, and
`timeout` is in seconds, 30 by default (cs sets 10).
`agy plugin validate --strict` accepts the file cs writes, and the test suite
runs that check whenever `agy` is on `PATH`.

Not checked live: whether cs's plugin hook runs in a folder `agy` does not
trust yet, or one whose trust the user declined (the headless runs were not
asked). What a subagent's hooks carry was measured on 1.5.10
([Checked against agy 1.5.10](#checked-against-agy-1510)), in one run, and
what tells it from a conversation `/clear` started, `lastUserInput` `""` and
`initialNumSteps` 0 at its first model call, was measured there only. cs
sets 1.5.10 as a floor, not a ceiling, so after an `agy` upgrade measure both
again before relying on the `/clear` rebind there. cs's own SessionStart
handler, which always answers `{}`, ran live on 1.5.10 only: the installer
registers it for every `agy`, and the logging plugins saw SessionStart fire
on 1.4.11 and 1.5.9, but how those versions take cs's `{}` was not checked.
Whether `agy` can
wake a conversation left with `/clear` on its own, for instance with its
subagent's answer, was not checked either; if it can, that conversation takes
the session back at that turn. The test suite uses
a fake `agy` that fires the plugin's hooks with payloads of the measured
shape.

## Follow-ups

A future change could follow the binding when `/resume` opens a conversation
the run has never bound. A conversation that held the session earlier in the
run can already take it back.
