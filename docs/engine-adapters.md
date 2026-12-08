# Engine adapters

cs uses a small shell interface to route engine-specific work while keeping
session storage and launch policy in the shared command. The registry
contains the built-in `claude`, `codex`, and `antigravity` adapters. It is an internal
first-party boundary; adapters are not discovered from user files or third
party plugins.

## Registry and operations

The registry is the `CS_ENGINE_IDS` array. `cs_engine_known <engine>` succeeds
only for a name that starts with a lowercase letter, contains only lowercase
letters, digits, or underscores, and appears in that registry.
`cs_engine_call <engine> <operation> [args...]` accepts these operations:

| Operation | Contract |
| --- | --- |
| `dependencies` | Print missing dependency names, one per line. A completed probe returns success even when names are missing; a nonzero status means the probe or dispatch failed. |
| `capabilities` | Print supported capability names, one per line. |
| `prepare_workspace` | Prepare native integration for a session directory and mode (`create`, `migrate_storage`, `migrate`, or `worktree`). Return failure to abort the shared operation. Codex and Antigravity are no-ops; shared storage is already prepared, and their context is written at launch. |
| `launch` | Start the selected engine with the positional launch arguments supplied by the shared command. |
| `files_changed` | Read a native successful tool-completion JSON object on stdin; print a `files_changed` JSON event, or nothing for failed, unrelated, or malformed input. |
| `skill_dir` | Print the folder the installer puts cs's skills in for this engine: `~/.claude/skills`, `$CODEX_HOME/skills`, and the `skills/` folder of cs's Antigravity plugin. `CS_SKILLS_DIR` replaces Claude's for tests, as it does for `cs -doctor`; the installer never reads it. Antigravity's fails, naming why, unless the plugin folder is cs's and its `skills/` a folder of its own, the only place the installer deploys them. |

Each registered implementation is named
`_cs_<engine>_adapter_<operation>`. Dispatch validates both the registry entry
and operation, then forwards arguments and the handler's exit status unchanged.
It does not construct a command string or evaluate adapter data as shell code.
An unknown engine, unsupported operation, or missing implementation fails
before adapter launch side effects.

The capability check `cs_engine_supports <engine> <capability>` performs an
exact line match against `capabilities` output. The initial capabilities
describe the checked-in integration: Claude supports `launch`, `exact_resume`,
`startup_context`, `feature_finish`, `rotation`, `engine_switch`, `spawn_brief`,
`memory_index`, `mail_delivery`, `recovery_autosave`, `clear_rotation`, `task_queue`, and `unattended_run`; Codex supports `launch`, `exact_resume`,
`startup_context`, `feature_finish`, `rotation`, `engine_switch`, `spawn_brief`, `memory_index`,
`mail_delivery`, `recovery_autosave`, `clear_rotation`, and `task_queue`; Antigravity supports `launch`,
`exact_resume`, `startup_context`, `recovery_autosave`, `memory_index`, `rotation`, `engine_switch`,
`spawn_brief`, `feature_finish`, `mail_delivery` and `task_queue`, with `clear_rotation` inside a run whose launch found
`agy` 1.5.10 or later and cs's SessionStart hook, and `auto_clear` inside one whose watcher types that
`/clear` for you ([Antigravity sessions](antigravity.md)). These
names describe the integration's behavior, not a guarantee about every
installed runtime version. Shared commands should check a capability before
performing any side effect that depends on it. In particular, feature finish
must fail before session creation or adapter preparation when unsupported.

The session-manager capabilities name what the shipped skills rely on:

| Capability | Means | Checked by |
| --- | --- | --- |
| `rotation` | a fresh conversation consumes the handoff and binds its exact ID: `/clear` under Claude/Codex, exit/reopen under Antigravity | the rotate skill |
| `clear_rotation` | `/clear` in the running CLI carries the armed handoff into the new conversation, which takes the binding (Claude, Codex; Antigravity per run) | the rotate skill, under Antigravity |
| `auto_clear` | cs types `/clear` and `go` itself once a turn ends with a handoff armed, once for each handoff (Antigravity, in a run whose watcher lives; Codex's count is described in its own docs) | the rotate skill, under Antigravity |
| `engine_switch` | a managed exit can relaunch under another engine from the handoff (Claude, Codex and Antigravity) | the switch skill and verb |
| `spawn_brief` | a spawned session's first turn reads `.cs/brief.md` | the feature skill |
| `task_queue` | the owning conversation's Stop hook advances the armed walk-away queue | `cs -spawn --task` and seed delivery |
| `memory_index` | `.cs/memory/MEMORY.md` loads at every session start, against a byte budget | the sweep skill |
| `mail_delivery` | `cs -msg` unread mail surfaces on the next prompt (idle wake is separate) | the feature skill |
| `unattended_run` | `cs -spawn --unattended` works a brief behind Claude Code's sandbox, its permission guard (`hooks/unattended-guard.sh`) and its hooks (Claude only) | the unattended skill, `cs -spawn --unattended` and seed delivery |

`cs -engine` gives skills and scripts the same answers without sourcing the
library. It prints `engine:`, `conversation:` (the native ID the session has
bound for that engine, through `cs_binding_read`) and `capabilities:` lines.
`cs -engine supports <capability>` prints nothing and exits 0 when the engine
declares the capability, and names both and exits 1 when it does not. The engine
is the run's own (`CS_RUN_ENGINE`, which every launch exports into the native
child); outside a run it is the session's saved preference.
`cs -engine skill-dir <skill>` prints `<skill_dir>/<skill>` for that engine
when it stands as the installer writes a skill, a folder of its own (not a
link) holding a regular `SKILL.md`, and exits 1 naming the folder otherwise.
A skill the engine handed over without its folder reaches its helpers
this way: `agy` gives a typed `/cs:finish` its text but no path, so the
finish skill asks cs instead of searching the disk for a `finish.sh` that may
belong to another install.

`check_dependencies` calls the selected adapter's probe and turns any reported
names into the established user-facing missing-dependency error. Claude keeps
its binary-plus-arguments `CLAUDE_CODE_BIN` setting, checking its first word;
Codex checks the `CODEX_BIN` executable path and `python3`; Antigravity checks
`AGY_BIN` (default `agy`) and names its install line. Each engine can be
selected without requiring another engine's executable. `cs_engine_choices`
spells the registry as a choice ("claude, codex or antigravity") for errors.

## Shared session context and bindings

The shared session identity is exported as `CS_SESSION_NAME`,
`CS_SESSION_DIR`, and `CS_SESSION_META_DIR`. During compatibility migration,
`cs_export_session_context` also exports the corresponding
`CLAUDE_SESSION_NAME`, `CLAUDE_SESSION_DIR`, and
`CLAUDE_SESSION_META_DIR` aliases with identical values. The helper replaces
all six values on each launch so a nested launch cannot retain a parent's
session identity. Shared consumers should use the `CS_SESSION_*` names;
existing hooks and commands can continue using the aliases while they are
migrated.

`cs_session_context <name> <directory> <actor> <renderer> [args...]` builds a
call-scoped inventory of the session's workspace-relative objective, summary,
memory, narrative, archive, checkpoint, and handoff paths. An empty actor is
resolved through the shared actor helper. The named shell function receives
the remaining arguments and can read the dynamically scoped `CS_CONTEXT_*`
fields while it renders engine-specific transport. The builder does not read
workspace prose or turn it into policy, and it returns renderer failures to
the caller. Claude's existing instruction template is kept byte-for-byte;
Codex and Antigravity render the same inventory through
`cs_emit_engine_context`: Codex as startup context, Antigravity as the
always-on workspace rule `.agents/rules/cs-session.md`.

`cs_binding_read <session-directory> <engine>` and
`cs_binding_write <session-directory> <engine> <id>` provide shared access to
the existing machine-local formats. A missing file or absent Claude binding key
reads as an empty value. An unreadable or non-file binding fails; an empty or
multiline Codex or Antigravity binding file also fails. Writes use a
temporary file and rename, preserve the other engine's binding and existing
local-state fields, and reject values that the selected storage format cannot
round-trip. Native ID shape validation remains in the engine launch code.
Claude's `claude_session_id` key stays in `.cs/local/state`; Codex's ID stays
in `.cs/local/codex-thread-id`. Antigravity's binding,
`.cs/local/antigravity-conversation`, holds a conversation ID that cs's hook
writes under the run lease at the run's first model call (`cs -antigravity-hook
pre-invocation`), when it also records the `started` event; the adapter stages
no candidates. A binding an older cs wrote holds the word `latest`, which the
launch treats as no binding: it starts a new conversation, and the hook
replaces the word with that conversation's ID. The storage formats remain compatible. A staged replacement lives in
`local/pending-binding-<engine>.json` until the adapter acknowledges its ID.
A failed preparation preserves the previous binding; an abandoned candidate is
retained locally when another attempt supersedes it. A repeated acknowledgement
in the same run can finish an interrupted commit without duplicating lineage.
A candidate left by a previous failed run is recovery evidence; a later launch
does not silently choose that abandoned candidate.

The Codex adapter verifies that refresh returns the already-bound thread ID
and keeps the binding on refresh failure; it will not silently create another
thread. Claude also preserves a failed resume binding: the former quick-failure
fallback has been removed. `--fresh` explicitly requests a replacement;
`--resume` requires an existing binding. Claude commits a staged candidate when
the owning SessionStart acknowledges it; Codex commits after its helper confirms
the persistent thread ID. Process exit alone does not acknowledge a conversation.
Switching engines leaves the other engine's binding alone.

A carry-over (`lib/47-transplant.sh`) is offered on an attended reopen under
Claude, Codex, or Antigravity when the session's last run was under one of the
other two engines. `cs-codex-thread` converts across all six directed pairs:
`--export-claude` writes a Codex thread or Antigravity conversation as a Claude
transcript, `--history-from-claude` and `--history-from-antigravity` start a
new Codex thread carrying the source conversation, and `--export-antigravity`
stages a Claude or Codex conversation for Antigravity. A converted Claude
transcript waits for the answer in Claude Code's projects dir under a dot
name without `.jsonl`, never in the
agent-writable `.cs/local`, and `y` renames it to the conversation's name; a
staged name that is no longer a plain file is refused. An Antigravity carry-over
waits in the private run cache or inside `.cs/private` for encrypted sessions.
With agy 1.5.19 and compatible storage, the imported messages are visible when
the conversation opens. Otherwise the `PreInvocation` hook injects chunked
steps once on the first typed prompt. Encrypted fallback pins the staged
payload with a SHA-256 digest in the run cache. Each target records the
`rotated` event with reason `transplant` and a `carried_from` field,
`<engine>:<native id>`, even when the target engine had no conversation before.

Engine selection retains this order: an explicit `--engine`, then the saved
session preference, then `CS_DEFAULT_ENGINE`, then a sole installed Codex adapter, otherwise Claude. The selected engine
preference is recorded only after the launch path accepts the choice. Claude remains the default on legacy and dual-adapter installations.

## Adding a built-in adapter

Add its identifier to `CS_ENGINE_IDS`, and implement the handler functions for
the operations it supports. Keep native executable discovery, IDs, protocol,
and native event formats inside those handlers. Report only verified
capabilities. The shared dispatcher invokes functions already included in the
assembled command; there is no runtime module loading or adapter registration
from the environment.

Test handlers with a fake adapter so the shared contract can be exercised on a
machine that has neither native runtime installed. Contract coverage should
check exact argument forwarding and exit-status preservation, unknown engine
and operation rejection without invocation, capability matching, dependency
isolation, and early rejection of unsupported features. For shell-source
changes, edit `lib/` fragments and run `./build.sh`; `bin/cs` and installer
outputs are generated from those sources.

## Source ownership

The standalone distribution still assembles numbered `lib/` fragments; this
iteration does not move the entire source tree or migrate storage formats.

| Shared core | First-party adapter fragments |
| --- | --- |
| `24-engine-adapters.sh`: registry and operation dispatch | `35-claudemd.sh`: Claude auto-memory and native instructions |
| `34-narrative-storage.sh`, `36-context.sh`: portable memory and context inventory | `42-claude-state.sh`: Claude transcript identity discovery and fresh invocation |
| `40-state.sh`, `41-bindings.sh`: local state and engine-qualified bindings | `46-claude-workspace.sh`: Claude workspace preparation and native migrations |
| `30-worktree.sh`, `45-migrate.sh`: shared worktree/scaffold/migration operations | `75-launch.sh`: existing Claude launch adapter and its orchestration |
| CLI commands consume `CS_SESSION_*`, falling back to legacy aliases | `76-codex.sh`, `bin/cs-codex-thread`: Codex launch, context renderer, and protocol |
| `78-switch.sh`: `cs -switch`, `pending-switch`, and the relaunch under the other engine | `79-antigravity.sh`: Antigravity launch, its always-on context rule, and the hook that binds its conversation |
| `47-transplant.sh`: the carry-over offer on a reopen under the other engine | |

Create/adopt/migrate/worktree paths dispatch `prepare_workspace` after preparing
portable storage. They allocate no native conversation IDs themselves. Claude adoption appends its
protocol to an existing user-owned `CLAUDE.local.md` and preserves its content. On reopen, `migrate_storage` imports native memory before core writes the shared
index; `migrate` then handles native instructions and identity after legacy
README fields are moved to machine-local storage without discarding existing
Claude bindings even when Codex is selected. Claude native migration/discovery
runs only when Claude is selected; returning from Codex keeps an existing valid
Claude binding. Core workspace preparation can be tested with a fake adapter
without native helper functions or executables.

The installer selects first-party adapter payloads with `CS_INSTALL_ENGINES`.
Codex-only installations omit Claude hooks, mods, statuslines,
and settings. Skills deploy to every selected engine: the same files go to
`~/.claude/skills/` and to `$CODEX_HOME/skills/` (default `~/.codex/skills/`),
and uninstall removes only the names cs ships from either. Wherever `agy` is,
whatever engines were selected, they also go to `skills/` in cs's Antigravity
plugin, `~/.gemini/config/plugins/cs/`, which uninstall removes file by file
with the rest of the plugin. Shared CLI identity resolution and cs-secrets prefer neutral
variables and accept older callers. Exported Claude aliases remain during the
migration for shipped native hooks and commands.

## Shared run ownership

`cs_launch_session` owns the run lease and cleanup around adapter launch.
Adapters invoke native programs through `cs_run_child`; both fresh and resumed
Claude conversations remain children of the launcher. `CS_RUN_ID`,
`CS_RUN_ENGINE`, and `CS_RUN_OWNER_PID` identify the invocation. The numeric
`.cs/session.lock` remains compatible with existing consumers, while
`.cs/local/run-lease.json` identifies its owning run.

Ownership changes and binding acknowledgements use the same filesystem guard
(`lockf` on macOS, `flock` on Linux). A forced replacement prevents the old
run from releasing or rebinding the successor. Claude hooks additionally check
the native process PID or direct parent; inheriting the run environment alone
never grants lead ownership. SessionEnd does not release a supervised run,
including during `/clear`: launcher cleanup owns that operation. Normal
termination reaps the native child before releasing ownership; a child that
ignores termination is killed after a bounded grace period. If the launcher is
killed abruptly while its native child survives, the recorded child PID and
process start time keep command-line collision checks active until it exits.

New conversation records include `engine` and `run_id`. `cs -conversations`
labels each engine, counts resumes separately, and treats older records without
an engine as Claude records. Each engine retains its own current binding.

## Switching engines

`cs -switch` (lib/78-switch.sh) moves a session to a target engine through a
rotation handoff; no transcript crosses engines. Claude and Codex default to
each other; Antigravity requires an explicit target. The `switch` skill writes and
arms the handoff by the `rotate` skill's steps, then runs
`cs -switch [claude|codex|antigravity] [--resume]` from inside the conversation. The verb
refuses, naming the fix, outside a session or a live run of it (its
`CS_RUN_ID` must match `.cs/local/run-lease.json`), for an unknown engine or the
current one, for a target the install did not set up or whose CLI is missing,
for a source or target adapter without `engine_switch` or `rotation`, for a switch already pending, for an
encrypted session whose vault is locked
or whose open would refuse the relaunch
(`_refuse_unmounted_meta`, for example a plaintext `.cs/local/session.log` an
older Codex run left there), and when no unconsumed handoff is armed.
`--check` runs every refusal except the last and writes nothing; the skill
calls it before writing a handoff. On success the verb writes
`pending-switch` atomically to the session's private directory (`.cs/local/`,
or `.cs/private/` when encrypted):

```
engine=<target>
mode=fresh|resume
handoff=<basename of the armed handoff>
run=<CS_RUN_ID of the run that wrote it>
```

and prints how to leave the CLI (`/exit` for Claude or Antigravity, `/quit` for Codex).
`cs -switch cancel` removes it and leaves the handoff armed. Under Claude the
`cs` mod reads the same file: its forced-rotation countdown runs `/exit`
instead of `/clear` while a switch is pending.

Antigravity targets require a usable enabled PreInvocation hook. Fresh and
resumed targets receive `--prompt-interactive`; the protected launch journal
records intent before agy starts and claims the first consumer. An ambiguous
attempt requires recovery with `--engine antigravity --resume`, never replay
with `--from-handoff`. Cancel under Antigravity leaves the handoff armed for an
exit/reopen with `--from-handoff`, or for the next `/clear` in a run that claims
`clear_rotation`.

`cs_launch_session` settles the switch after the CLI exits, while the run
still holds its lease and an encrypted session's vault is mounted. Only the
run named by `run=` takes it, once: the file is removed first. A non-zero CLI
exit, a handoff a `/clear` already consumed, a missing target CLI, or a session
the relaunch's open would refuse ends the switch there, with the handoff left
armed and, except for the consumed case, both reopen commands printed. A switch
file found as a run starts belongs to an earlier run that ended without
settling it, and is dropped.

Otherwise `main` re-execs `cs <name> --engine <target>` once
`cs_launch_session` returns: with `--from-handoff` for `mode=fresh`, or with
`--resume` for `mode=resume` when the target has a recorded conversation (a
notice and a fresh start otherwise). The exec restores the environment, umask
and working directory `main` started from and clears `CS_RUN_ID`,
`CS_RUN_ENGINE`, `CS_RUN_OWNER_PID`, `CS_LEAD_PID`, `CS_FRESH_REBIND` and
`CS_CLAUDE_SESSION_ID`, so the target's own open steps run (dependencies,
migration or the worktree path, the adapter's launch) under a new run that
records `state engine <target>`. The previous engine's binding is untouched.
The process id survives the exec, so an encrypted session's vault stays
mounted and the relaunch joins it. A relaunch that fails before its CLI starts
prints both reopen commands, from its settle or from an exit trap `main` sets
for it. The settle looks at the handoff the relaunch came to carry, which it
notes as the run starts. When the CLI exits non-zero and that handoff is still
unconsumed, or the launch spent it (the resume path, Codex's `r` path) with no
session start logged since, it is marked unconsumed and armed again. A
relaunched conversation that did run, or that armed a newer handoff, keeps what
it took, and nothing is printed.

Launch intent `handoff` (`--from-handoff`) is the `r` answer taken without the
prompt on all three adapters, from `_pending_handoff_pick`. Claude and
Codex's relaunch resume mode spends the handoff in the launch, just before the CLI starts: it marks it
consumed by the resumed conversation, removes the marker once that write lands
so a later `/clear` cannot rotate into it again, and passes a prompt pointing
at it (Claude's launch prompt, Codex's `codex resume <id> -C <dir> <prompt>`).
An encrypted session's prompt names `.cs/private/handoffs/` and the
`consumed_by` value rather than the handoff, whose name is the session's topic.
A write the handoff store refuses keeps the marker armed, so the next start or
`/clear` retries it; the terminal names the store's refusal, and the prompt
carries a warning that says so (with the refusal on a plaintext session; an
encrypted one's prompt points at the marker instead, since no `consumed_by`
line was written). Codex's `r` path and its SessionStart hook after `/clear`
spend a handoff the same way (`_handoff_spend` in `lib/75-launch.sh`). In an
encrypted session the `r` path's prompt, Codex's argv, is worded as the resume
prompt is: `.cs/private/handoffs/` and the `consumed_by` value, or the marker
after a refused write. The `rotated` event the `r` path or a `/clear` records
there carries reason `handoff` and no handoff name, as Claude's does; the
context the `/clear` hook returns may name the file, since Codex keeps it in
the vault home.

## Deferred boundaries

Usage and TUI runtime observations retain their Claude
integration. Most hooks are not a normalized
core event bus yet. A full move to
`core/` and `adapters/` directories should follow these behavior boundaries.
Codex has native session, prompt and stop hooks and a Stop-driven walk-away
queue. Idle mail wake remains separate work.
Codex runs an encrypted session on a `CODEX_HOME` inside its vault
(lib/76-codex-vault.sh): `_export_session_codex_home` links and seeds it and
exports it for the run, `_codex_vault_check` refuses what cs cannot confine, and
`_codex_vault_profile_args` adds the permissions profile that keeps the agent
out of it ([Codex: encrypted sessions](codex.md#encrypted-sessions)).
Antigravity runs one on a `$HOME` inside its vault
(lib/79-antigravity-vault.sh), since agy resolves everything from `$HOME`:
`_antigravity_vault_home_prepare` links it back to the user's home at each
open, the launch passes it to agy alone, and the PreInvocation and
PostToolUse hooks check it during the run
([Antigravity: encrypted sessions](antigravity.md#encrypted-sessions)).
Antigravity has a launch, one hook and cs's skills, all in cs's plugin under
`~/.gemini/config/plugins/cs/`, and cs's status line, which each launch passes with
`agy --settings` for that run only. The same hook brings `cs -msg` mail into the
session's conversation (see `docs/antigravity.md`, Mail). Rotation uses `/clear` then `go` in a
run that claims `clear_rotation`, otherwise `/exit` then a fresh managed launch with
`--from-handoff`. `cs -switch` refuses to leave an engine without
`rotation` and `engine_switch`, as it refuses to enter one. Before staging a
seed, `cs -spawn` requires `spawn_brief`. A seed with tasks also requires `task_queue`.
Antigravity stages those seeds until cs can verify that the native history
and queue cache are protected by agy's sandbox.
Antigravity takes a brief through the shared reader and sends the
kickoff once with `--prompt-interactive`. Its
`files_changed` reads the payload of `agy`'s PostToolUse hook and keeps
`write_file` and `edit_file` calls that succeeded. Its rule `.agents/rules/cs-session.md` counts as cs's own
bookkeeping while it carries cs's mark (`_antigravity_rule_is_cs`,
`_session_agents_only_cs`, and the picker's twin in `tui/src/session.rs`), so
retire and `cs -rm` treat it as they treat a marked `CLAUDE.local.md`. A main
open refuses `--from-handoff` for an engine without `rotation` before it
migrates or unarchives anything.
The shipped skills deploy to Claude, Codex and Antigravity alike. Each one
reaches its helpers through its own directory and checks `cs -engine supports`
before an adapter feature. Both adapters declare `rotation`, `spawn_brief`, `memory_index`
and `mail_delivery`; Codex uses shared index/mail readers and seed delivery, with
native thread history acknowledging its brief kickoff.
Codex ignores `disable-model-invocation`, so `finish` also ships
`agents/openai.yaml` with `allow_implicit_invocation: false`, which keeps it out
of the skill list Codex gives the model. Antigravity reads the key itself
(`agy` 1.4.11 lists such a skill with `model_invocable: false`).

Codex rotation runs through one hook. The installer registers
`cs -codex-hook session-start` in `$CODEX_HOME/hooks.json`, after any groups
already there, and writes its `trusted_hash` under `[hooks.state."<hooks.json
path>:session_start:<group>:0"]` in `config.toml` in the same step: Codex skips an
untrusted hook without a word, and keys trust by the group's position. The hash
is the sha256 of the group as compact sorted-key JSON with Codex's defaults
(`async: false`, `timeout: 600`). Codex fires SessionStart on a thread's first
turn, before the model call: `resume` for every cs launch, because cs creates
the thread and then resumes it, and `clear` for the first message after `/clear`,
carrying the new thread's id. On `clear`, under the run lease, the hook rebinds
`.cs/local/codex-thread-id`, records `rotated` and `started` events, consumes an
armed handoff and returns the rotation context; on every source it logs the
`Session started` line the rotate skill and the launch prompt read. The launch
owns the other way in: `r` at the `[Y/n/r/d]` prompt (or `--from-handoff`, or an
explicit `--fresh` with a rotation armed) adds the handoff to the new thread's
context, consumes it, and starts the thread with `codex resume <id> <prompt>`.
In an encrypted session these paths are `.cs/private/handoffs` and
`.cs/private/pending-handoff`, as `cs_handoff_dir` and `cs_private_dir` decide,
and the handoff's name, the session's topic, stays out of the plaintext: the
`r` prompt names `.cs/private/handoffs/` and `consumed_by` instead of the file,
and the `rotated` event either path records leaves the name out.

## Completed file changes and recovery copies

The adapters normalize completed file edits in `lib/25-engine-events.sh`.
Claude translates each successful `Write` or `Edit`. Codex translates a
successful `apply_patch` PostToolUse report into one event containing every
added, updated, deleted, and moved path (both sides of a rename). Antigravity
translates each successful `write_file` or `edit_file` PostToolUse report.

```json
{"type":"files_changed","engine":"codex","session_id":"<native UUID>","cwd":"/workspace","files":["login.ts","users.ts"]}
```

The shared `hooks/autosave-commits.sh` consumer accepts this event through
`--event`. Claude's existing hook calls its adapter first; the installed
`cs -codex-hook files-changed` PostToolUse handler calls Codex's adapter and
then the same consumer. The consumer validates the conversation UUID and
requires a changed path inside the checkout before saving the whole working
tree to `refs/worktree/cs/session/<UUID>`. It preserves HEAD and the user's
index, records the base HEAD, excludes vault storage, and skips identical
snapshots. Failed tools and non-file operations create no recovery copy.

The installer deploys the consumer and its libraries to
`$CODEX_HOME/hooks/cs/` even in a Codex-only installation, registers and trusts
the PostToolUse handler, and removes only its own handler and files on
uninstall. Where `agy` is installed it deploys the same files to the
`scripts/` folder of cs's Antigravity plugin, whose PostToolUse hook
(`cs -antigravity-hook post-tool-use`) feeds them. Build generates `hooks/cs-engine-events.sh` from the adapter registry
and translators so standalone hooks and the assembled command use one contract.
Claude offers recovery during SessionStart. Codex autosaves can be inspected
through their shadow ref. Antigravity offers a recovery copy on interactive reopen
of the same conversation in the same worktree after an interrupted managed run.
See [Antigravity recovery copies](antigravity.md#recovery-copies).
