#!/usr/bin/env bash
# ABOUTME: cs -switch and --from-handoff: the verb's refusals and pending-switch file, the
# ABOUTME: launch flag on both engines, and the relaunch under the other engine after the CLI exits.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SWITCH_TEST_CACHE_PARENT="$HOME/.cache"
source "$SCRIPT_DIR/test_lib.sh"

HANDOFF=2026-10-07-switch.md

# Stub engines record each call's argv (one per line) and the values of the
# variables a relaunch must not inherit. Behaviour comes from a one-shot plan
# file the test writes before the launch it is meant for: arm a handoff (what
# rotate's steps leave), run cs -switch from inside the run, simulate a
# /clear, exit with a status. A one-shot <engine>.fail-early file holding a
# status makes the next call exit with it before its conversation starts
# (no SessionStart): a resume Claude Code refuses, a Codex that cannot start.
_write_stubs() {
    local stub="$TEST_TMPDIR/bin"
    mkdir -p "$stub" "$CS_STUB_DIR"
    cat > "$CS_STUB_DIR/record" <<'REC'
#!/usr/bin/env bash
# record <engine> args...: argv and selected environment of one call. The
# stub passes its own parent as STUB_PPID: this script's parent is the stub.
engine="$1"; shift
n=$(( $(cat "$CS_STUB_DIR/$engine.calls" 2>/dev/null || echo 0) + 1 ))
printf '%s\n' "$n" > "$CS_STUB_DIR/$engine.calls"
printf '%s\n' "$@" > "$CS_STUB_DIR/$engine.args.$n"
{
    printf 'PPID=%s\n' "$STUB_PPID"
    printf 'UMASK=%s\n' "$(umask)"
    for v in CS_RUN_ID CS_RUN_ENGINE CS_RUN_OWNER_PID CS_LEAD_PID CS_FRESH_REBIND \
        CS_CLAUDE_SESSION_ID CS_SESSION_NAME CS_SESSION_DIR EDITOR CS_REAL_EDITOR \
        CLAUDE_CODE_TMUX_TRUECOLOR CLAUDE_CODE_TASK_LIST_ID CODEX_HOME name target mode from; do
        if [ -n "${!v+x}" ]; then printf '%s=%s\n' "$v" "${!v}"; else printf '%s unset\n' "$v"; fi
    done
} > "$CS_STUB_DIR/$engine.env.$n"
REC
    cat > "$CS_STUB_DIR/arm-handoff" <<'ARM'
#!/usr/bin/env bash
# arm-handoff <basename>: the handoff and marker rotate's steps 1-9 leave.
meta="$CS_SESSION_DIR/.cs"
if [ -d "$meta/private" ]; then
    dir="$meta/private/handoffs"; marker="$meta/private/pending-handoff"
else
    dir="$meta/handoffs"; marker="$meta/local/pending-handoff"
fi
mkdir -p "$dir"
printf -- '---\nparent: 11111111-1111-4111-8111-111111111111\ncreated: 2026-10-07T10:00:00Z\npurpose: switch test\nstatus: unconsumed\n---\n\n## 7. Next Step\nContinue the switch test.\n' > "$dir/$1"
printf '%s\n' "$1" > "$marker"
ARM
    cat > "$CS_STUB_DIR/plan" <<'PLAN'
#!/usr/bin/env bash
# plan <engine>: run the one-shot plan for this engine, if any; prints the exit status.
plan="$CS_STUB_DIR/$1.plan"
[ -f "$plan" ] || { echo 0; exit 0; }
. "$plan"
rm -f "$plan"
[ -z "${PLAN_HANDOFF:-}" ] || "$CS_STUB_DIR/arm-handoff" "$PLAN_HANDOFF"
if [ -n "${PLAN_SWITCH+x}" ]; then
    # shellcheck disable=SC2086
    "$CS_BIN" -switch $PLAN_SWITCH > "$CS_STUB_DIR/switch.out" 2>&1 || echo "switch exit $?" >> "$CS_STUB_DIR/switch.out"
fi
if [ -n "${PLAN_RAW_SWITCH:-}" ]; then
    printf '%b' "$PLAN_RAW_SWITCH" > "$CS_SESSION_DIR/.cs/local/pending-switch"
fi
# Anything else the run leaves behind (a file an open step will trip on).
[ -z "${PLAN_CMD:-}" ] || eval "$PLAN_CMD"
if [ -n "${PLAN_CLEAR:-}" ]; then
    if [ "$1" = claude ]; then
        jq -nc --arg id 99999999-9999-4999-8999-999999999999 --arg cwd "$CS_SESSION_DIR" \
            '{session_id:$id,cwd:$cwd,source:"clear",hook_event_name:"SessionStart"}' \
            | CLAUDE_PID=$PPID bash "$CS_TEST_START_HOOK" >/dev/null 2>&1
    else
        jq -nc --arg id 99999999-9999-4999-8999-999999999999 '{session_id:$id,source:"clear"}' \
            | "$CS_BIN" -codex-hook session-start >/dev/null 2>&1
    fi
fi
echo "${PLAN_EXIT:-0}"
PLAN
    cat > "$stub/claude" <<'CLAUDE'
#!/usr/bin/env bash
STUB_PPID=$PPID "$CS_STUB_DIR/record" claude "$@"
if [ -f "$CS_STUB_DIR/claude.fail-early" ]; then
    rc=$(cat "$CS_STUB_DIR/claude.fail-early"); rm -f "$CS_STUB_DIR/claude.fail-early"; exit "$rc"
fi
uuid="" source=startup
while [ "$#" -gt 0 ]; do
    case "$1" in
        --session-id) uuid="$2"; shift 2 ;;
        --resume) uuid="$2"; source=resume; shift 2 ;;
        *) shift ;;
    esac
done
if [ -n "$uuid" ]; then
    jq -nc --arg id "$uuid" --arg cwd "$CS_SESSION_DIR" --arg src "$source" \
        '{session_id:$id,cwd:$cwd,source:$src,hook_event_name:"SessionStart"}' \
        | CLAUDE_PID=$$ bash "$CS_TEST_START_HOOK" >/dev/null 2>&1
fi
exit "$("$CS_STUB_DIR/plan" claude)"
CLAUDE
    cat > "$CS_STUB_DIR/codex-turn" <<'TURN'
#!/usr/bin/env bash
# codex-turn: a turn as Codex runs one, for a plan's PLAN_CMD: into the
# thread's history, then the SessionStart handlers of each group whose
# matcher takes the launch's `resume` source.
printf 'turn-%s-%s\n' "$$" "$RANDOM" >> "$CS_STUB_DIR/codex.turns"
jq -r '.hooks.SessionStart[]?
    | select((.matcher // "") as $m | $m == "" or $m == "*" or ("resume" | test("^(?:" + $m + ")$")))
    | .hooks[].command' "${CODEX_HOME:-$HOME/.codex}/hooks.json" 2>/dev/null \
    | while IFS= read -r command; do
        jq -nc --arg id "$CS_STUB_THREAD" '{session_id:$id,source:"resume"}' | bash -c "$command" >/dev/null 2>&1
    done
TURN
    cat > "$stub/codex" <<'CODEX'
#!/usr/bin/env bash
if [ "${1:-}" = --help ]; then
    printf '      --approve-for-me\n'
    exit 0
fi
# A launch asks the version (the walk-away queue needs 0.167.0); like --help,
# that starts no run, so it is neither recorded nor planned.
if [ "${1:-}" = --version ]; then
    printf 'codex-cli 0.167.0-alpha.3.2\n'
    exit 0
fi
STUB_PPID=$PPID "$CS_STUB_DIR/record" codex "$@"
if [ -f "$CS_STUB_DIR/codex.fail-early" ]; then
    rc=$(cat "$CS_STUB_DIR/codex.fail-early"); rm -f "$CS_STUB_DIR/codex.fail-early"; exit "$rc"
fi
# cs runs: codex --no-daemon resume <thread> -C <dir> --approve-for-me [prompt]
export CS_STUB_THREAD="${3:-}"
exit "$("$CS_STUB_DIR/plan" codex)"
CODEX
    cat > "$stub/agy" <<'AGY'
#!/usr/bin/env bash
if [ "${1:-}" = --help ]; then
    printf '  %s\n' --conversation --model --effort --mode --prompt-interactive
    exit 0
fi
# A launch asks the version (rotation through /clear needs 1.5.10); like
# --help, that starts no run, so it is neither recorded nor planned.
if [ "${1:-}" = --version ]; then
    printf '1.5.10\n'
    exit 0
fi
STUB_PPID=$PPID "$CS_STUB_DIR/record" antigravity "$@"
if [ -f "$CS_STUB_DIR/antigravity.fail-early" ]; then
    if [ -f "$CS_STUB_DIR/antigravity.break-journal" ]; then
        journal=$(find "$CS_CACHE_DIR/launch-handoffs" -name intent.json | head -1)
        case "$(cat "$CS_STUB_DIR/antigravity.break-journal")" in
            permissions) chmod 777 "${journal%/*}" ;;
            entry) rm "$journal"; mkdir "$journal" ;;
            missing) rm -rf "${journal%/*}" ;;
        esac
    fi
    exit "$(cat "$CS_STUB_DIR/antigravity.fail-early")"
fi
id=$(printf '77777777-7777-4777-8777-%012d' "$(cat "$CS_STUB_DIR/antigravity.calls")")
while [ $# -gt 0 ]; do
    case "$1" in --conversation) id="$2"; shift ;; esac
    shift
done
jq -nc --arg id "$id" '{conversationId:$id}' | "$CS_BIN" -antigravity-hook pre-invocation >/dev/null
exit "$("$CS_STUB_DIR/plan" antigravity)"
AGY
    cat > "$stub/cs-codex-thread" <<'HELPER'
#!/usr/bin/env bash
# The newest turn of the thread's history, one line per turn in codex.turns.
case " $* " in
    *' --latest-turn '*) tail -n 1 "$CS_STUB_DIR/codex.turns" 2>/dev/null; exit 0 ;;
    # An encrypted session's vault home: the file-only verbs run for real.
    *' --seed-config '*|*' --has-thread '*) exec python3 -I "$CS_REAL_THREAD_BIN" "$@" ;;
    *' --vault-check '*)
        printf '%s\n' '{"sandbox_mode":null,"default_permissions":null,"sandbox_workspace_write":{},"profile_defined":false,"untrusted":[]}'
        exit 0 ;;
esac
n=$(( $(cat "$CS_STUB_DIR/helper.calls" 2>/dev/null || echo 0) + 1 ))
printf '%s\n' "$n" > "$CS_STUB_DIR/helper.calls"
printf '%s\n' "$@" > "$CS_STUB_DIR/helper.args.$n"
thread=""
while [ "$#" -gt 0 ]; do
    case "$1" in --thread-id) thread="$2"; shift 2 ;; *) shift ;; esac
done
[ -n "$thread" ] || thread=$(printf '00000000-0000-4000-8000-%012d' "$n")
printf '%s\n' "$thread"
HELPER
    # The Claude launch swaps EDITOR for this shim; a relaunch must not keep it.
    mkdir -p "$CS_HOOKS_DIR"
    printf '#!/bin/sh\nexit 0\n' > "$CS_HOOKS_DIR/prompt-rewriter.sh"
    chmod +x "$stub"/* "$CS_STUB_DIR"/* "$CS_HOOKS_DIR/prompt-rewriter.sh"
}

setup() {
    TEST_TMPDIR="$(mktemp -d)"
    export HOME="$TEST_TMPDIR/home"
    export CS_SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    export CS_TRANSCRIPTS_DIR="$TEST_TMPDIR/claude-projects"
    export CS_HOOKS_DIR="$TEST_TMPDIR/hooks"
    export CS_STUB_DIR="$TEST_TMPDIR/stub"
    export CS_NO_UPDATE_CHECK=1 CS_NO_ITERM2=1 CS_NO_FUNCTION_HOOKS=1
    export CLAUDE_CODE_BIN="$TEST_TMPDIR/bin/claude"
    export CODEX_BIN="$TEST_TMPDIR/bin/codex"
    export AGY_BIN="$TEST_TMPDIR/bin/agy"
    SWITCH_TEST_CACHE=""
    export CS_CODEX_THREAD_BIN="$TEST_TMPDIR/bin/cs-codex-thread"
    export CS_REAL_THREAD_BIN="$SCRIPT_DIR/../bin/cs-codex-thread"
    export CS_TEST_START_HOOK="$SCRIPT_DIR/../hooks/session-start.sh"
    export EDITOR=switch-test-editor
    mkdir -p "$HOME" "$CS_SESSIONS_ROOT" "$CS_TRANSCRIPTS_DIR"
    unset XDG_CONFIG_HOME VISUAL CS_REAL_EDITOR CLAUDE_CODE_TMUX_TRUECOLOR CS_ASSUME_TTY
    unset CS_DEFAULT_ENGINE CLAUDE_CODE_SESSION_ID CS_CLAUDE_SESSION_ID CLAUDE_PID
    unset CS_RUN_ID CS_RUN_ENGINE CS_RUN_OWNER_PID CS_LEAD_PID CS_FRESH_REBIND
    unset CS_SESSION_NAME CS_SESSION_DIR CS_SESSION_META_DIR
    umask 022
    _write_stubs
}

teardown() {
    rm -rf "$TEST_TMPDIR"
    [ -z "$SWITCH_TEST_CACHE" ] || rm -rf "$SWITCH_TEST_CACHE"
    unset CS_CACHE_DIR AGY_BIN
    unset CS_SESSIONS_ROOT CS_TRANSCRIPTS_DIR CS_HOOKS_DIR CS_STUB_DIR CS_NO_UPDATE_CHECK
    unset CS_NO_ITERM2 CS_NO_FUNCTION_HOOKS CLAUDE_CODE_BIN CODEX_BIN CS_CODEX_THREAD_BIN CS_REAL_THREAD_BIN
    unset CS_TEST_START_HOOK CS_ASSUME_TTY CS_SESSION_NAME CS_SESSION_DIR CS_RUN_ID CS_RUN_ENGINE
}

# --- helpers ---

_dir() { printf '%s/%s\n' "$CS_SESSIONS_ROOT" "$1"; }
_plan() {  # engine, VAR=value lines...
    local engine="$1"; shift
    printf '%s\n' "$@" > "$CS_STUB_DIR/$engine.plan"
}
_calls() { cat "$CS_STUB_DIR/$1.calls" 2>/dev/null || echo 0; }
_args() { cat "$CS_STUB_DIR/$1.args.$2" 2>/dev/null; }
_envv() { sed -n "s/^$3=//p" "$CS_STUB_DIR/$1.env.$2" 2>/dev/null; }
_state() { awk -v k="$2:" '$1 == k { print $2; exit }' "$1/.cs/local/state" 2>/dev/null; }
_has() {  # file, literal, message
    grep -qF -- "$2" "$1" 2>/dev/null && return 0
    echo "  FAIL: ${3:-$1 should contain '$2'}"
    [ -f "$1" ] && echo "    file contents: $(head -20 "$1")"
    return 1
}
_lacks() {  # file, literal, message
    grep -qF -- "$2" "$1" 2>/dev/null || return 0
    echo "  FAIL: ${3:-$1 should not contain '$2'}"
    return 1
}
_count() { grep -cF -- "$2" "$1" 2>/dev/null || true; }

_new_claude_session() { "$CS_BIN" "$1" --engine claude </dev/null >/dev/null 2>&1; }
_new_codex_session() { "$CS_BIN" "$1" --engine codex </dev/null >/dev/null 2>&1; }

# A session dir and the environment of a run inside it, without launching:
# what the verb sees from a conversation's shell.
_fake_run() {  # name, engine
    local dir
    dir=$(_dir "$1")
    mkdir -p "$dir/.cs/local"
    export CS_SESSION_NAME="$1" CS_SESSION_DIR="$dir" CS_SESSION_META_DIR="$dir/.cs"
    export CS_RUN_ID=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa CS_RUN_ENGINE="$2"
    printf '{"run_id":"%s","engine":"%s","owner_pid":1}\n' "$CS_RUN_ID" "$2" > "$dir/.cs/local/run-lease.json"
}
_arm() { "$CS_STUB_DIR/arm-handoff" "${1:-$HANDOFF}"; }

# ============================================================================
# The verb
# ============================================================================

test_verb_defaults_to_the_other_engine_and_writes_the_file() {
    local out status=0 file
    _fake_run vs claude
    _arm
    out=$("$CS_BIN" -switch 2>&1) || status=$?
    assert_eq 0 "$status" "switch failed: $out" || return 1
    file="$CS_SESSION_DIR/.cs/local/pending-switch"
    assert_eq "engine=codex
mode=fresh
handoff=$HANDOFF
run=$CS_RUN_ID
model=
effort=
approval=" "$(cat "$file")" "pending-switch includes launch options in order" || return 1
    assert_output_contains "$out" '/exit' "Claude is left with /exit" || return 1
    assert_output_contains "$out" "under\|in a fresh codex conversation" "names the target" || return 1
    assert_output_contains "$out" "$HANDOFF" "names the handoff" || return 1
    assert_eq 1 "$(printf '%s\n' "$out" | grep -c .)" "one line on success" || return 1
    assert_exists "$CS_SESSION_DIR/.cs/local/pending-handoff" "the handoff stays armed" || return 1
}

test_verb_from_codex_targets_claude_and_says_quit() {
    local out status=0
    _fake_run vc codex
    _arm
    out=$("$CS_BIN" -switch claude --resume 2>&1) || status=$?
    assert_eq 0 "$status" "switch failed: $out" || return 1
    _has "$CS_SESSION_DIR/.cs/local/pending-switch" "engine=claude" || return 1
    _has "$CS_SESSION_DIR/.cs/local/pending-switch" "mode=resume" || return 1
    assert_output_contains "$out" '/quit' "Codex is left with /quit" || return 1
}

test_verb_refuses_the_same_engine() {
    local out status=0
    _fake_run vsame claude
    _arm
    out=$("$CS_BIN" -switch claude 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: same-engine switch must refuse"; return 1; }
    assert_output_contains "$out" 'rotate skill' "points at rotate" || return 1
    assert_not_exists "$CS_SESSION_DIR/.cs/local/pending-switch" || return 1
}

# An unattended run works behind rails only Claude Code has, so the verb
# refuses to move a going run to another engine, --check included.
test_verb_refuses_while_an_unattended_run_is_going() {
    local out status arg
    _fake_run vun claude
    _arm
    mkdir -p "$CS_SESSIONS_ROOT/.unattended/vun"
    printf 'running\n' > "$CS_SESSIONS_ROOT/.unattended/vun/state"
    for arg in codex --check; do
        status=0; out=$("$CS_BIN" -switch "$arg" 2>&1) || status=$?
        [ "$status" -ne 0 ] || { echo "  FAIL: cs -switch $arg moved a going run"; return 1; }
        assert_eq "Error: cs -switch: an unattended run is going in vun, and it runs only under Claude, so it does not switch engines." \
            "$(printf '%s\n' "$out" | sed $'s/\033\\[[0-9;]*m//g')" "cs -switch $arg names the run" || return 1
    done
    assert_not_exists "$CS_SESSION_DIR/.cs/local/pending-switch" || return 1
    printf 'parked\n' > "$CS_SESSIONS_ROOT/.unattended/vun/state"
    out=$("$CS_BIN" -switch --check 2>&1) || { echo "  FAIL: a parked run must not hold the switch: $out"; return 1; }
}

test_verb_refusals_name_the_fix_and_write_nothing() {
    local out status dir
    # Outside a session.
    status=0; out=$("$CS_BIN" -switch codex 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: outside a session must refuse"; return 1; }
    assert_output_contains "$out" 'inside a cs session' || return 1
    assert_eq 1 "$(printf '%s\n' "$out" | grep -c .)" "one line" || return 1

    _fake_run vr claude
    dir="$CS_SESSION_DIR"
    _arm
    # Unknown engine.
    status=0; out=$("$CS_BIN" -switch wat 2>&1) || status=$?
    [ "$status" -ne 0 ] && assert_output_contains "$out" 'Unknown engine: wat' || return 1
    # A shell without a run.
    status=0; out=$(env -u CS_RUN_ID "$CS_BIN" -switch codex 2>&1) || status=$?
    [ "$status" -ne 0 ] && assert_output_contains "$out" 'conversation cs launched' || return 1
    # A run id no live lease names.
    status=0; out=$(CS_RUN_ID=bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb "$CS_BIN" -switch codex 2>&1) || status=$?
    [ "$status" -ne 0 ] && assert_output_contains "$out" 'No live cs run' || return 1
    # Target CLI not found.
    status=0; out=$(CODEX_BIN="$TEST_TMPDIR/no-codex" "$CS_BIN" -switch codex 2>&1) || status=$?
    [ "$status" -ne 0 ] && assert_output_contains "$out" 'not found; install it' || return 1
    # Target engine not set up by the install.
    mkdir -p "$HOME/.local/bin"
    printf 'claude\n' > "$HOME/.local/bin/.cs-install-engines"
    status=0; out=$("$CS_BIN" -switch codex 2>&1) || status=$?
    [ "$status" -ne 0 ] && assert_output_contains "$out" 'CS_INSTALL_ENGINES=claude,codex' || return 1
    rm -f "$HOME/.local/bin/.cs-install-engines"
    assert_not_exists "$dir/.cs/local/pending-switch" "no refusal writes the file" || return 1

    # No armed handoff: none at all, then a consumed one.
    rm -f "$dir/.cs/local/pending-handoff"
    status=0; out=$("$CS_BIN" -switch codex 2>&1) || status=$?
    [ "$status" -ne 0 ] && assert_output_contains "$out" 'No rotation handoff is armed' || return 1
    _arm
    sed -i.bak 's/^status: unconsumed$/status: consumed/' "$dir/.cs/handoffs/$HANDOFF" && rm -f "$dir/.cs/handoffs/$HANDOFF.bak"
    status=0; out=$("$CS_BIN" -switch codex 2>&1) || status=$?
    [ "$status" -ne 0 ] && assert_output_contains "$out" 'No rotation handoff is armed' || return 1
    assert_not_exists "$dir/.cs/local/pending-switch" "no refusal writes the file" || return 1
}

test_verb_refuses_a_second_switch_and_cancel_keeps_the_handoff() {
    local out status=0 dir
    _fake_run vp claude
    dir="$CS_SESSION_DIR"
    _arm
    "$CS_BIN" -switch codex >/dev/null 2>&1 || { echo "  FAIL: first switch failed"; return 1; }
    out=$("$CS_BIN" -switch codex 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: a second switch must refuse"; return 1; }
    assert_output_contains "$out" 'cs -switch cancel' "names the fix" || return 1
    status=0; out=$("$CS_BIN" -switch --check 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: --check must refuse while a switch is pending"; return 1; }
    out=$("$CS_BIN" -switch cancel 2>&1) || { echo "  FAIL: cancel failed: $out"; return 1; }
    assert_output_contains "$out" 'cancelled' || return 1
    assert_not_exists "$dir/.cs/local/pending-switch" "cancel removes the pending switch" || return 1
    assert_eq "$HANDOFF" "$(cat "$dir/.cs/local/pending-handoff")" "cancel leaves the handoff armed" || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "status: unconsumed" || return 1
    out=$("$CS_BIN" -switch cancel 2>&1) || { echo "  FAIL: cancel with nothing pending must succeed"; return 1; }
    assert_output_contains "$out" 'No switch is pending' || return 1
}

test_check_passes_without_a_handoff_and_writes_nothing() {
    local out status=0 before after
    _fake_run vk claude
    before=$(ls -A "$CS_SESSION_DIR/.cs/local")
    out=$("$CS_BIN" -switch --check 2>&1) || status=$?
    assert_eq 0 "$status" "--check skips the armed-handoff refusal: $out" || return 1
    assert_output_contains "$out" 'from claude to codex' || return 1
    after=$(ls -A "$CS_SESSION_DIR/.cs/local")
    assert_eq "$before" "$after" "--check writes nothing" || return 1
    status=0; out=$("$CS_BIN" -switch --check claude 2>&1) || status=$?
    [ "$status" -ne 0 ] && assert_output_contains "$out" 'rotate skill' || return 1
}

# The capability check needs an adapter that lacks rotation, which neither
# shipped adapter is; the fragments are sourced and Codex's answer replaced.
test_verb_refuses_a_target_without_rotation() {
    local out status=0
    _fake_run vcap claude
    _arm
    out=$(
        for f in "$SCRIPT_DIR"/../lib/[0-9]*-*.sh; do
            # main runs on load; everything else only defines.
            [ "${f##*/}" != 99-main.sh ] || continue
            # shellcheck disable=SC1090
            source "$f"
        done
        _cs_codex_adapter_capabilities() { printf '%s\n' launch exact_resume; }
        cmd_switch codex 2>&1
    ) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: a target without rotation must refuse"; return 1; }
    assert_output_contains "$out" 'no rotation support' || return 1
    assert_not_exists "$CS_SESSION_DIR/.cs/local/pending-switch" || return 1
}

test_encrypted_session_keeps_the_switch_in_private_and_refuses_when_locked() {
    local out status=0 dir
    _fake_run venc claude
    dir="$CS_SESSION_DIR"
    mkdir -p "$dir/.cs/private"
    _arm
    # Codex keeps an encrypted session's handoffs and conversations in the
    # vault too, so the switch is armed, and kept there.
    out=$("$CS_BIN" -switch --check 2>&1) || { echo "  FAIL: --check: $out"; return 1; }
    assert_output_contains "$out" 'cs can switch venc from claude to codex' || return 1
    out=$("$CS_BIN" -switch codex 2>&1) || { echo "  FAIL: an encrypted switch into codex: $out"; return 1; }
    assert_file_exists "$dir/.cs/private/pending-switch" "the switch is kept in the vault" || return 1
    assert_not_exists "$dir/.cs/local/pending-switch" "nothing in plaintext .cs/local" || return 1
    # cancel finds it there.
    out=$("$CS_BIN" -switch cancel 2>&1) || return 1
    assert_output_contains "$out" 'Switch to codex cancelled' || return 1
    assert_not_exists "$dir/.cs/private/pending-switch" || return 1
    # A locked vault: .cs/private dangles.
    rm -rf "$dir/.cs/private"
    ln -s "$TEST_TMPDIR/vault-not-mounted" "$dir/.cs/private"
    status=0; out=$("$CS_BIN" -switch codex 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: a locked vault must refuse"; return 1; }
    assert_output_contains "$out" 'vault is locked' || return 1
    status=0; out=$("$CS_BIN" -switch --check 2>&1) || status=$?
    [ "$status" -ne 0 ] && assert_output_contains "$out" 'vault is locked' || return 1
}

# ============================================================================
# --from-handoff
# ============================================================================

test_claude_from_handoff_takes_r_without_asking() {
    local out status=0 dir old new
    _new_claude_session fh
    dir=$(_dir fh)
    old=$(_state "$dir" claude_session_id)
    CS_SESSION_DIR="$dir" _arm
    # An attended open with "n" waiting on stdin: were the menu shown, n would
    # start fresh without the handoff.
    out=$(printf 'n' | CS_ASSUME_TTY=1 "$CS_BIN" fh --from-handoff 2>&1) || status=$?
    assert_eq 0 "$status" "--from-handoff failed: $out" || return 1
    assert_output_not_contains "$out" 'Rotation handoff pending' "no menu" || return 1
    assert_output_contains "$out" 'from handoff' "the card says where it starts" || return 1
    assert_output_not_contains "$out" 'from another checkout' "the armed handoff is this checkout's choice" || return 1
    new=$(_state "$dir" claude_session_id)
    [ -n "$new" ] && [ "$new" != "$old" ] || { echo "  FAIL: a fresh conversation must be bound ($old -> $new)"; return 1; }
    _has "$CS_STUB_DIR/claude.args.2" "--session-id" || return 1
    _has "$CS_STUB_DIR/claude.args.2" "$new" || return 1
    _has "$CS_STUB_DIR/claude.args.2" "Continue from the pending rotation handoff: read .cs/handoffs/$HANDOFF first." || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "consumed_by: $new" "the fresh conversation consumes it" || return 1
    assert_not_exists "$dir/.cs/local/pending-handoff" || return 1
}

test_claude_from_handoff_picks_an_unarmed_pending_handoff() {
    local out status=0 dir
    _new_claude_session fh2
    dir=$(_dir fh2)
    CS_SESSION_DIR="$dir" _arm
    rm -f "$dir/.cs/local/pending-handoff"
    out=$("$CS_BIN" fh2 --from-handoff </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "manual fallback failed: $out" || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "status: consumed" || return 1
    # Unarmed, the pick is the scan's newest file, which this checkout's log
    # does not show it wrote: labelled as the menu labels it before r.
    assert_output_contains "$out" "Continuing from handoff: $HANDOFF (from another checkout)" || return 1
}

test_from_handoff_refuses_without_a_handoff_and_conflicts() {
    local out status dir
    _new_claude_session fh3
    dir=$(_dir fh3)
    status=0; out=$("$CS_BIN" fh3 --from-handoff </dev/null 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: no handoff must refuse"; return 1; }
    assert_output_contains "$out" 'No rotation handoff is pending' || return 1
    assert_output_contains "$out" 'cs fh3 --fresh' "hints at --fresh" || return 1
    assert_eq 1 "$(_calls claude)" "claude is not launched" || return 1
    assert_not_exists "$dir/.cs/session.lock" "the lock is released" || return 1

    status=0; out=$("$CS_BIN" fh3 --from-handoff --fresh </dev/null 2>&1) || status=$?
    [ "$status" -ne 0 ] && assert_output_contains "$out" '--from-handoff cannot be combined with --fresh' || return 1
    status=0; out=$("$CS_BIN" fh3 --resume --from-handoff </dev/null 2>&1) || status=$?
    [ "$status" -ne 0 ] && assert_output_contains "$out" '--from-handoff cannot be combined with --resume' || return 1
    status=0; out=$("$CS_BIN" fh3 -finish x --from-handoff </dev/null 2>&1) || status=$?
    [ "$status" -ne 0 ] && assert_output_contains "$out" 'cannot be combined with -finish' || return 1
    status=0; out=$("$CS_BIN" nosuch --from-handoff </dev/null 2>&1) || status=$?
    [ "$status" -ne 0 ] && assert_output_contains "$out" 'does not exist' || return 1
    assert_not_exists "$(_dir nosuch)" "no session is created" || return 1
    assert_eq 1 "$(_calls claude)" "no conflict launches claude" || return 1
}

test_codex_from_handoff_starts_a_thread_from_the_handoff() {
    local out status=0 dir thread
    _new_codex_session cfh
    dir=$(_dir cfh)
    thread=$(cat "$dir/.cs/local/codex-thread-id")
    CS_SESSION_DIR="$dir" _arm
    out=$(printf 'y' | CS_ASSUME_TTY=1 "$CS_BIN" cfh --from-handoff 2>&1) || status=$?
    assert_eq 0 "$status" "--from-handoff failed: $out" || return 1
    assert_output_not_contains "$out" 'Rotation handoff pending' "no menu" || return 1
    assert_output_not_contains "$out" 'from another checkout' "the armed handoff is this checkout's choice" || return 1
    _lacks "$CS_STUB_DIR/helper.args.2" "--thread-id" "a fresh thread, not a refresh" || return 1
    local new
    new=$(cat "$dir/.cs/local/codex-thread-id")
    [ "$new" != "$thread" ] || { echo "  FAIL: a new thread must be bound"; return 1; }
    assert_eq "--no-daemon
resume
$new
-C
$dir
--approve-for-me
Continue from the pending rotation handoff: read .cs/handoffs/$HANDOFF first." "$(_args codex 2)" "codex starts on the r path" || return 1
    _has "$dir/.cs/local/codex-instructions.md" "--- Conversation Rotation ---" "the rotation preamble is in the context" || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "consumed_by: $new" || return 1
    assert_not_exists "$dir/.cs/local/pending-handoff" || return 1

    status=0; out=$("$CS_BIN" cfh --from-handoff </dev/null 2>&1) || status=$?
    [ "$status" -ne 0 ] && assert_output_contains "$out" 'No rotation handoff is pending' || return 1
    assert_eq 2 "$(_calls codex)" "codex is not launched without a handoff" || return 1
}

# Codex starts an encrypted session from the handoff kept in its vault, on a
# Codex home inside the vault, and is told the vault's path.
test_codex_from_handoff_starts_an_encrypted_session_from_the_vault() {
    local out status=0 dir thread home
    _new_codex_session cenc
    dir=$(_dir cenc)
    mkdir -p "$dir/.cs/private" "$HOME/.codex"
    [ ! -f "$dir/.cs/local/session.log" ] || mv "$dir/.cs/local/session.log" "$dir/.cs/private/"
    # cs -encrypt deletes the plaintext Codex context the first open wrote.
    rm -f "$dir/.cs/local/codex-instructions.md"
    CS_SESSION_DIR="$dir" _arm
    out=$("$CS_BIN" cenc --from-handoff </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "the encrypted handoff launch failed: $out" || return 1
    assert_eq 2 "$(_calls codex)" "codex is launched" || return 1
    thread=$(cat "$dir/.cs/local/codex-thread-id")
    home="$(cd -P "$dir/.cs/private" && pwd -P)/codex-home"
    assert_eq "$home" "$(_envv codex 2 CODEX_HOME)" "Codex runs on the vault home" || return 1
    assert_eq "Continue from the pending rotation handoff: read the handoff in .cs/private/handoffs/ whose frontmatter says consumed_by: $thread first." \
        "$(_args codex 2 | tail -n 1)" "the kick names the vault path, not the handoff" || return 1
    _has "$dir/.cs/private/handoffs/$HANDOFF" "consumed_by: $thread" || return 1
    jq -e --arg to "$thread" 'select(.event == "rotated" and .to == $to)
        | .engine == "codex" and .reason == "handoff" and (has("handoff") | not)' \
        "$dir/.cs/timeline.jsonl" >/dev/null || { echo "  FAIL: no rotated event for the handoff without its name"; return 1; }
    _lacks "$dir/.cs/timeline.jsonl" "$HANDOFF" "the timeline keeps the handoff's name out" || return 1
    assert_not_exists "$dir/.cs/private/pending-handoff" "the marker is spent" || return 1
    assert_not_exists "$dir/.cs/local/codex-instructions.md" "no plaintext context" || return 1
    assert_file_exists "$dir/.cs/private/codex-instructions.md" "the context is in the vault" || return 1
}

# A Codex open of an encrypted session asks for the vault's password (its
# pre-open runs) as Claude's does, and a vault that stays locked stops it. A
# Codex worktree of an encrypted base refuses before that prompt.
test_codex_open_of_an_encrypted_session_runs_the_pre_open() {
    local out status=0 dir helper_calls
    _new_codex_session cpo
    dir=$(_dir cpo)
    helper_calls=$(_calls helper)
    rm -f "$dir/.cs/local/session.log"
    ln -s "$TEST_TMPDIR/vault-not-mounted" "$dir/.cs/private"
    printf '#!/bin/sh\ntouch "%s"\n' "$TEST_TMPDIR/pre-open-ran" > "$dir/.cs/local/pre-open"
    chmod +x "$dir/.cs/local/pre-open"
    out=$("$CS_BIN" cpo </dev/null 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: a locked vault must stop the codex open: $out"; return 1; }
    assert_file_exists "$TEST_TMPDIR/pre-open-ran" "the vault prompt runs" || return 1
    assert_output_contains "$out" 'encrypted storage not mounted' || return 1
    assert_output_not_contains "$out" '--engine claude' "Codex is not sent to Claude" || return 1
    rm -f "$TEST_TMPDIR/pre-open-ran"
    status=0; out=$(CS_DEFAULT_ENGINE=codex "$CS_BIN" cpo@feat </dev/null 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: a codex worktree of an encrypted base must refuse: $out"; return 1; }
    assert_output_contains "$out" 'cpo is encrypted, and feature worktrees of an encrypted session are not supported yet' || return 1
    assert_output_not_contains "$out" '--engine claude' "a worktree is not pointed at Claude, which refuses it too" || return 1
    assert_not_exists "$TEST_TMPDIR/pre-open-ran" || return 1
    assert_eq 1 "$(_calls codex)" "codex is not launched" || return 1
    assert_eq "$helper_calls" "$(_calls helper)" "no thread is started" || return 1
}

# ============================================================================
# The relaunch
# ============================================================================

test_switch_from_claude_relaunches_codex_from_the_handoff() {
    local out status=0 dir claude_id thread
    _new_claude_session sw
    dir=$(_dir sw)
    claude_id=$(_state "$dir" claude_session_id)
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH=codex"
    out=$("$CS_BIN" sw </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "switch run failed: $out" || return 1
    _has "$CS_STUB_DIR/switch.out" "Switch armed" "the verb ran inside the run: $(cat "$CS_STUB_DIR/switch.out" 2>/dev/null)" || return 1
    assert_eq 1 "$(_calls codex)" "codex is launched exactly once" || return 1
    thread=$(cat "$dir/.cs/local/codex-thread-id")
    assert_eq "--no-daemon
resume
$thread
-C
$dir
--approve-for-me
Continue from the pending rotation handoff: read .cs/handoffs/$HANDOFF first." "$(_args codex 1)" "codex starts on the r path" || return 1
    assert_eq 1 "$(_count "$dir/.cs/handoffs/$HANDOFF" 'consumed_by:')" "consumed once" || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "consumed_by: $thread" || return 1
    assert_eq codex "$(_state "$dir" engine)" "the session now prefers codex" || return 1
    assert_eq "$claude_id" "$(_state "$dir" claude_session_id)" "Claude's binding is untouched" || return 1
    assert_not_exists "$dir/.cs/local/pending-switch" || return 1
    assert_not_exists "$dir/.cs/local/pending-handoff" || return 1
    assert_output_not_contains "$out" 'earlier run left' "the relaunch found nothing left over" || return 1
    assert_output_contains "$out" 'Switching sw to codex' || return 1
    assert_output_not_contains "$out" 'from another checkout' "the switch's handoff is armed" || return 1
    # The relaunch is a new run of the same terminal process, and none of the
    # finished run's state rides into it.
    local claude_run codex_run
    claude_run=$(_envv claude 2 CS_RUN_ID)
    codex_run=$(_envv codex 1 CS_RUN_ID)
    [ -n "$codex_run" ] && [ "$codex_run" != "$claude_run" ] \
        || { echo "  FAIL: the relaunch must be a new run ($claude_run -> $codex_run)"; return 1; }
    assert_eq codex "$(_envv codex 1 CS_RUN_ENGINE)" || return 1
    assert_eq "$(_envv codex 1 PPID)" "$(_envv codex 1 CS_LEAD_PID)" "the lead is the relaunched cs" || return 1
    assert_eq "$(_envv codex 1 PPID)" "$(_envv codex 1 CS_RUN_OWNER_PID)" "the owner is the relaunched cs" || return 1
    assert_eq "$TEST_TMPDIR/hooks/prompt-rewriter.sh" "$(_envv claude 2 EDITOR)" "(fixture) Claude ran with the rewriter shim" || return 1
    assert_eq switch-test-editor "$(_envv codex 1 EDITOR)" "the relaunch gets the user's EDITOR back" || return 1
    _has "$CS_STUB_DIR/codex.env.1" "CS_REAL_EDITOR unset" || return 1
    _has "$CS_STUB_DIR/codex.env.1" "CLAUDE_CODE_TMUX_TRUECOLOR unset" "Claude-only exports do not ride along" || return 1
    _has "$CS_STUB_DIR/codex.env.1" "CS_FRESH_REBIND unset" || return 1
}

test_switch_from_codex_relaunches_claude_from_the_handoff() {
    local out status=0 dir thread new
    _new_codex_session swc
    dir=$(_dir swc)
    thread=$(cat "$dir/.cs/local/codex-thread-id")
    _plan codex "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH="
    out=$("$CS_BIN" swc </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "switch run failed: $out" || return 1
    _has "$CS_STUB_DIR/switch.out" "/quit" || return 1
    assert_eq 1 "$(_calls claude)" "claude is launched exactly once" || return 1
    new=$(_state "$dir" claude_session_id)
    [ -n "$new" ] || { echo "  FAIL: claude must bind a conversation"; return 1; }
    _has "$CS_STUB_DIR/claude.args.1" "--session-id" || return 1
    _has "$CS_STUB_DIR/claude.args.1" "Continue from the pending rotation handoff: read .cs/handoffs/$HANDOFF first." || return 1
    assert_eq 1 "$(_count "$dir/.cs/handoffs/$HANDOFF" 'consumed_by:')" "consumed once" || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "consumed_by: $new" || return 1
    assert_eq claude "$(_state "$dir" engine)" || return 1
    assert_eq "$thread" "$(cat "$dir/.cs/local/codex-thread-id")" "Codex's binding is untouched" || return 1
    assert_not_exists "$dir/.cs/local/pending-switch" || return 1
    assert_not_exists "$dir/.cs/local/pending-handoff" || return 1
    assert_eq 0022 "$(_envv claude 1 UMASK)" "Codex's umask 077 does not ride into the relaunch" || return 1
    [ "$(_envv claude 1 CS_RUN_ID)" != "$(_envv codex 2 CS_RUN_ID)" ] \
        || { echo "  FAIL: the relaunch must be a new run"; return 1; }
}

# C1 -> H1 -> X1 -> H2 -> C2: the relaunched Codex run switches back, and the
# second relaunch starts a fresh Claude conversation from the newer handoff.
test_round_trip_carries_each_engine_s_work_forward() {
    local out status=0 dir c1 x1 c2 back=2026-10-07-switch-back.md
    _new_claude_session rt
    dir=$(_dir rt)
    c1=$(_state "$dir" claude_session_id)
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH=codex"
    _plan codex "PLAN_HANDOFF=$back" "PLAN_SWITCH=claude"
    out=$("$CS_BIN" rt </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "round trip failed: $out" || return 1
    assert_eq 1 "$(_calls codex)" "codex runs once" || return 1
    assert_eq 3 "$(_calls claude)" "claude: the open, the first run, the return" || return 1
    x1=$(cat "$dir/.cs/local/codex-thread-id")
    c2=$(_state "$dir" claude_session_id)
    [ -n "$c2" ] && [ "$c2" != "$c1" ] || { echo "  FAIL: the return must be a fresh conversation ($c1 -> $c2)"; return 1; }
    _has "$dir/.cs/handoffs/$HANDOFF" "consumed_by: $x1" "codex took the first handoff" || return 1
    _has "$dir/.cs/handoffs/$back" "consumed_by: $c2" "the new claude took the second" || return 1
    _has "$CS_STUB_DIR/claude.args.3" "read .cs/handoffs/$back first" || return 1
    assert_eq claude "$(_state "$dir" engine)" || return 1
    assert_not_exists "$dir/.cs/local/pending-switch" || return 1
    assert_not_exists "$dir/.cs/local/pending-handoff" || return 1
}

test_failed_cli_exit_does_not_relaunch_and_names_both_ways_back() {
    local out status=0 dir
    _new_claude_session swf
    dir=$(_dir swf)
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH=codex" "PLAN_EXIT=3"
    out=$("$CS_BIN" swf </dev/null 2>&1) || status=$?
    assert_eq 3 "$status" "cs ends with the CLI's status" || return 1
    assert_eq 0 "$(_calls codex)" "no relaunch" || return 1
    assert_output_contains "$out" 'cs swf --engine codex --from-handoff' || return 1
    assert_output_contains "$out" 'cs swf --engine claude$' || return 1
    assert_not_exists "$dir/.cs/local/pending-switch" "consumed once, whatever happens" || return 1
    assert_eq "$HANDOFF" "$(cat "$dir/.cs/local/pending-handoff")" "the handoff stays armed" || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "status: unconsumed" || return 1
}

test_a_clear_that_took_the_handoff_drops_the_switch() {
    local out status=0 dir
    _new_claude_session swx
    dir=$(_dir swx)
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH=codex" "PLAN_CLEAR=1"
    out=$("$CS_BIN" swx </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "run failed: $out" || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "consumed_by: 99999999-9999-4999-8999-999999999999" "(fixture) the /clear took it" || return 1
    assert_eq 0 "$(_calls codex)" "no relaunch" || return 1
    assert_output_contains "$out" 'already taken' "one notice" || return 1
    assert_not_exists "$dir/.cs/local/pending-switch" || return 1
}

test_a_switch_another_run_wrote_is_ignored() {
    local out status=0 dir
    _new_claude_session swm
    dir=$(_dir swm)
    CS_SESSION_DIR="$dir" _arm
    _plan claude "PLAN_RAW_SWITCH='engine=codex\nmode=fresh\nhandoff=$HANDOFF\nrun=bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb\n'"
    out=$("$CS_BIN" swm </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "run failed: $out" || return 1
    assert_eq 0 "$(_calls codex)" "a switch from another run is not taken" || return 1
    _has "$dir/.cs/local/pending-switch" "run=bbbbbbbb" "and is left alone" || return 1
    # The next run starts by dropping it: nothing the next exit could take.
    out=$("$CS_BIN" swm </dev/null 2>&1) || true
    assert_output_contains "$out" 'earlier run left' || return 1
    assert_not_exists "$dir/.cs/local/pending-switch" || return 1
    assert_eq 0 "$(_calls codex)" || return 1
}

test_resume_mode_from_claude_resumes_codex_with_the_handoff() {
    local out status=0 dir thread
    _new_codex_session rsm
    dir=$(_dir rsm)
    thread=$(cat "$dir/.cs/local/codex-thread-id")
    "$CS_BIN" rsm --engine claude </dev/null >/dev/null 2>&1 || { echo "  FAIL: claude open failed"; return 1; }
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH='codex --resume'"
    out=$("$CS_BIN" rsm </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "switch run failed: $out" || return 1
    assert_eq 2 "$(_calls codex)" "codex is relaunched once" || return 1
    _has "$CS_STUB_DIR/helper.args.2" "--thread-id" "the recorded thread is refreshed" || return 1
    _has "$CS_STUB_DIR/helper.args.2" "$thread" || return 1
    assert_eq "--no-daemon
resume
$thread
-C
$dir
--approve-for-me
This conversation resumes after the session ran under claude. Read .cs/handoffs/$HANDOFF first: it carries the work done since you last ran here. Then continue from its next step." "$(_args codex 2)" "the handoff is the resume's first message" || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "consumed_by: $thread" "the resumed thread consumes it" || return 1
    assert_eq 1 "$(_count "$dir/.cs/handoffs/$HANDOFF" 'consumed_by:')" || return 1
    assert_not_exists "$dir/.cs/local/pending-handoff" "the marker does not outlive the resume" || return 1
    assert_eq "$thread" "$(cat "$dir/.cs/local/codex-thread-id")" || return 1
    assert_eq codex "$(_state "$dir" engine)" || return 1
    _lacks "$dir/.cs/local/codex-instructions.md" "--- Conversation Rotation ---" "a resume is no fresh rotation" || return 1
}

test_resume_mode_from_codex_resumes_claude_with_the_handoff() {
    local out status=0 dir claude_id
    _new_claude_session rsc
    dir=$(_dir rsc)
    claude_id=$(_state "$dir" claude_session_id)
    "$CS_BIN" rsc --engine codex </dev/null >/dev/null 2>&1 || { echo "  FAIL: codex open failed"; return 1; }
    _plan codex "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH='claude --resume'"
    out=$("$CS_BIN" rsc </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "switch run failed: $out" || return 1
    assert_eq 2 "$(_calls claude)" "claude is relaunched once" || return 1
    assert_eq "--name
rsc
--resume
$claude_id
This conversation resumes after the session ran under codex. Read .cs/handoffs/$HANDOFF first: it carries the work done since you last ran here. Then continue from its next step." "$(_args claude 2)" "the handoff is the resume's first message" || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "consumed_by: $claude_id" || return 1
    assert_not_exists "$dir/.cs/local/pending-handoff" "the marker does not outlive the resume" || return 1
    assert_output_not_contains "$out" 'Rotation marker disarmed' || return 1
    assert_eq "$claude_id" "$(_state "$dir" claude_session_id)" || return 1
    assert_eq claude "$(_state "$dir" engine)" || return 1
}

test_resume_mode_without_a_recorded_conversation_starts_fresh() {
    local out status=0 dir thread
    _new_claude_session rsf
    dir=$(_dir rsf)
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH='codex --resume'"
    out=$("$CS_BIN" rsf </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "switch run failed: $out" || return 1
    assert_output_contains "$out" 'No recorded codex conversation to resume' || return 1
    thread=$(cat "$dir/.cs/local/codex-thread-id")
    _has "$CS_STUB_DIR/codex.args.1" "Continue from the pending rotation handoff: read .cs/handoffs/$HANDOFF first." || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "consumed_by: $thread" || return 1
}

test_worktree_session_relaunches_under_its_own_name() {
    local out status=0 base wt
    base=$(create_test_session_with_git wtb)
    "$CS_BIN" wtb@feat --engine claude </dev/null >/dev/null 2>&1 || { echo "  FAIL: worktree open failed"; return 1; }
    wt=$(_dir wtb@feat)
    assert_dir "$wt" || return 1
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH=codex"
    out=$("$CS_BIN" wtb@feat </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "switch run failed: $out" || return 1
    assert_eq 1 "$(_calls codex)" || return 1
    _has "$CS_STUB_DIR/codex.args.1" "$wt" "codex opens the worktree" || return 1
    assert_eq wtb@feat "$(_envv codex 1 CS_SESSION_NAME)" || return 1
    assert_eq codex "$(_state "$wt" engine)" || return 1
    _has "$wt/.cs/handoffs/$HANDOFF" "status: consumed" || return 1
    [ "$(_state "$base" engine)" != codex ] || { echo "  FAIL: the base's preference must not change"; return 1; }
}

# A feature whose retire /finish staged in the base: the launcher mails the
# base once the conversation's lease is gone, whichever engine ran it. A
# switch relaunch takes the lease again at once, so its end mails nothing.
test_staged_feature_mails_its_base_once_after_a_switch_relaunch() {
    local out status=0 base mails
    base=$(create_test_session_with_git wtb)
    "$CS_BIN" wtb@feat --engine claude </dev/null >/dev/null 2>&1 || { echo "  FAIL: worktree open failed"; return 1; }
    local stages
    stages="$HOME/.cache/cs/retire-staged/$(stat -L -c '%d-%i' "$base" 2>/dev/null || stat -L -f '%d-%i' "$base")"
    (umask 077 && mkdir -p "$stages" && printf 'sha: %s\nforce: 0\n' "$(git -C "$base" rev-parse HEAD)" > "$stages/feat")
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH=codex"
    out=$("$CS_BIN" wtb@feat </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "switch run failed: $out" || return 1
    assert_eq 1 "$(_calls codex)" "the Codex relaunch ran" || return 1
    mails=$(cat "$base"/.cs/local/mail/new/*.json 2>/dev/null | jq -r '[.from, .kind] | join("|")')
    assert_eq "wtb@feat|notify" "$mails" "one mail, at the Codex run's end, none at the switch" || return 1
}

# The vault Codex home links its login into the shared home, so with no
# shared home the Codex open stops and names codex login; the vault handoff
# waits, armed, and a Claude launch reads it from .cs/private.
test_encrypted_codex_session_leaves_the_vault_handoff_to_claude() {
    local out status=0 dir new
    _new_codex_session swe
    dir=$(_dir swe)
    # Encrypted: .cs/private holds what .cs/local would (a real directory
    # stands in for the mounted vault), and cs -encrypt deleted the plaintext
    # Codex context the first open wrote.
    mkdir -p "$dir/.cs/private"
    [ ! -f "$dir/.cs/local/session.log" ] || mv "$dir/.cs/local/session.log" "$dir/.cs/private/"
    rm -f "$dir/.cs/local/codex-instructions.md"
    CS_SESSION_DIR="$dir" _arm
    rm -rf "$HOME/.codex"
    out=$("$CS_BIN" swe </dev/null 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: no shared Codex home must stop the open: $out"; return 1; }
    assert_output_contains "$out" "The shared Codex home $HOME/.codex does not exist" || return 1
    assert_output_contains "$out" 'codex login' "names what to do" || return 1
    assert_eq 1 "$(_calls codex)" "codex is not launched" || return 1
    assert_eq "$HANDOFF" "$(cat "$dir/.cs/private/pending-handoff")" "the handoff stays armed" || return 1
    assert_not_exists "$dir/.cs/local/session.log" "nothing in plaintext .cs/local" || return 1
    status=0; out=$("$CS_BIN" swe --engine claude --from-handoff </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "the Claude launch failed: $out" || return 1
    assert_eq 1 "$(_calls claude)" || return 1
    new=$(_state "$dir" claude_session_id)
    _has "$dir/.cs/private/handoffs/$HANDOFF" "consumed_by: $new" || return 1
    _lacks "$CS_STUB_DIR/claude.args.1" "$HANDOFF" "the topic stays out of argv" || return 1
    assert_not_exists "$dir/.cs/private/pending-handoff" || return 1
}

test_relaunch_that_cannot_start_names_both_ways_back() {
    local out status=0 dir
    _new_claude_session swd
    dir=$(_dir swd)
    # The helper fails in the relaunch: Codex never starts.
    cat > "$CS_CODEX_THREAD_BIN" <<'HELPER'
#!/usr/bin/env bash
echo 'simulated app-server failure' >&2
exit 9
HELPER
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH=codex"
    out=$("$CS_BIN" swd </dev/null 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: a failed relaunch must fail"; return 1; }
    assert_eq 0 "$(_calls codex)" || return 1
    assert_output_contains "$out" 'did not start' || return 1
    assert_eq 1 "$(printf '%s\n' "$out" | grep -c 'Reopen with either')" "said once, not by the guard as well" || return 1
    assert_output_contains "$out" 'cs swd --engine codex --from-handoff' || return 1
    assert_output_contains "$out" 'cs swd --engine claude$' || return 1
    assert_eq "$HANDOFF" "$(cat "$dir/.cs/local/pending-handoff")" "the handoff stays armed" || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "status: unconsumed" || return 1
}

# An open step of the relaunch refuses before its run begins (here a pre-open
# hook that is not executable): cs ends through error(), and the guard still
# names both ways back.
test_relaunch_refused_by_an_open_step_names_both_ways_back() {
    local out status=0 dir
    _new_claude_session swo
    dir=$(_dir swo)
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH=codex" \
        "PLAN_CMD='printf \"#!/bin/sh\\nexit 0\\n\" > \"\$CS_SESSION_DIR/.cs/local/pre-open\"'"
    out=$("$CS_BIN" swo </dev/null 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: a refused relaunch must fail: $out"; return 1; }
    assert_output_contains "$out" 'pre-open is not executable' "(fixture) the open step refused" || return 1
    assert_eq 0 "$(_calls codex)" "codex never starts" || return 1
    assert_output_contains "$out" 'The switch to codex did not start' || return 1
    assert_eq 1 "$(printf '%s\n' "$out" | grep -c 'Reopen with either')" "said once" || return 1
    assert_output_contains "$out" 'cs swo --engine codex --from-handoff' || return 1
    assert_output_contains "$out" 'cs swo --engine claude$' || return 1
    assert_eq "$HANDOFF" "$(cat "$dir/.cs/local/pending-handoff")" "the handoff stays armed" || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "status: unconsumed" || return 1
    assert_not_exists "$dir/.cs/local/pending-switch" || return 1
}

# A session.log an older Codex run left in .cs/local beside an encrypted
# session is a plaintext file every later open refuses. Codex refuses the
# session before that check, and the Claude open it names then says what to fix.
# A plaintext leftover beside the vault (a session.log an older Codex run left
# in .cs/local) stops the open under either engine, naming what to fix.
test_encrypted_leftovers_stop_the_open_under_either_engine() {
    local out status=0 dir
    _new_codex_session swl
    dir=$(_dir swl)
    mkdir -p "$dir/.cs/private" "$HOME/.codex"
    [ ! -f "$dir/.cs/local/session.log" ] || mv "$dir/.cs/local/session.log" "$dir/.cs/private/"
    CS_SESSION_DIR="$dir" _arm
    echo started >> "$dir/.cs/local/session.log"
    out=$("$CS_BIN" swl --from-handoff </dev/null 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: the plaintext leftover must stop the Codex open: $out"; return 1; }
    assert_output_contains "$out" 'session.log in plaintext' "names what to fix" || return 1
    status=0; out=$("$CS_BIN" swl --engine claude --from-handoff </dev/null 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: the plaintext leftover must stop the Claude open"; return 1; }
    assert_output_contains "$out" 'session.log in plaintext' "names what to fix" || return 1
    assert_eq 0 "$(_calls claude)" "claude is not launched" || return 1
    assert_eq 1 "$(_calls codex)" "codex is not launched" || return 1
    assert_eq "$HANDOFF" "$(cat "$dir/.cs/private/pending-handoff")" "the handoff stays armed" || return 1
    _has "$dir/.cs/private/handoffs/$HANDOFF" "status: unconsumed" || return 1
}

test_codex_from_handoff_labels_a_handoff_from_another_checkout() {
    local out status=0 dir
    _new_codex_session cfo
    dir=$(_dir cfo)
    CS_SESSION_DIR="$dir" _arm
    rm -f "$dir/.cs/local/pending-handoff"
    out=$("$CS_BIN" cfo --from-handoff </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "--from-handoff failed: $out" || return 1
    assert_output_contains "$out" "Continuing from handoff: $HANDOFF (from another checkout)" || return 1
}

# The relaunch's argv is settled before the user's environment is put back:
# variables named like its locals reach the target CLI and change nothing else.
test_relaunch_ignores_user_variables_named_like_its_locals() {
    local out status=0 dir
    _new_claude_session swv
    dir=$(_dir swv)
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH=codex"
    out=$(target=claude name=other mode=resume from=codex "$CS_BIN" swv </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "switch run failed: $out" || return 1
    assert_output_contains "$out" 'Switching swv to codex: a fresh conversation' || return 1
    assert_eq 1 "$(_calls codex)" "codex is launched exactly once" || return 1
    _has "$CS_STUB_DIR/codex.args.1" "$dir" "codex opens swv" || return 1
    assert_eq swv "$(_envv codex 1 CS_SESSION_NAME)" || return 1
    # ("name" is not checked: cs itself assigns one on a direct launch too.)
    assert_eq claude "$(_envv codex 1 target)" "the user's own variables ride along" || return 1
    assert_eq resume "$(_envv codex 1 mode)" || return 1
    assert_eq codex "$(_envv codex 1 from)" || return 1
    assert_eq codex "$(_state "$dir" engine)" || return 1
}

# Claude Code refuses the resume (a pruned transcript) before its
# conversation starts: the handoff the launch spent goes back to armed.
test_resume_relaunch_claude_refuses_puts_the_handoff_back() {
    local out status=0 dir claude_id
    _new_claude_session rrf
    dir=$(_dir rrf)
    claude_id=$(_state "$dir" claude_session_id)
    "$CS_BIN" rrf --engine codex </dev/null >/dev/null 2>&1 || { echo "  FAIL: codex open failed"; return 1; }
    _plan codex "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH='claude --resume'"
    echo 1 > "$CS_STUB_DIR/claude.fail-early"
    out=$("$CS_BIN" rrf </dev/null 2>&1) || status=$?
    assert_eq 1 "$status" "cs ends with the relaunch's status: $out" || return 1
    assert_eq 2 "$(_calls claude)" "(fixture) claude was asked to resume" || return 1
    _has "$CS_STUB_DIR/claude.args.2" "$claude_id" || return 1
    assert_output_contains "$out" 'Could not resume the recorded Claude conversation' "(fixture) the launch's own error" || return 1
    assert_output_contains "$out" "The switch to claude did not start; the handoff $HANDOFF stays armed" || return 1
    assert_eq 1 "$(printf '%s\n' "$out" | grep -c 'Reopen with either')" "said once" || return 1
    assert_output_contains "$out" 'cs rrf --engine claude --from-handoff' || return 1
    assert_output_contains "$out" 'cs rrf --engine codex$' || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "status: unconsumed" "the spend is undone" || return 1
    _lacks "$dir/.cs/handoffs/$HANDOFF" "consumed_by:" || return 1
    assert_eq "$HANDOFF" "$(cat "$dir/.cs/local/pending-handoff" 2>/dev/null)" "the handoff is armed again" || return 1
    assert_eq codex "$(_state "$dir" engine)" "the session stays on codex" || return 1
    assert_not_exists "$dir/.cs/local/pending-switch" || return 1
}

# Codex's r path spends the handoff before Codex starts; a Codex that never
# starts its thread gives it back.
test_fresh_relaunch_codex_cannot_start_puts_the_handoff_back() {
    local out status=0 dir
    _new_claude_session rcf
    dir=$(_dir rcf)
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH=codex"
    echo 1 > "$CS_STUB_DIR/codex.fail-early"
    out=$("$CS_BIN" rcf </dev/null 2>&1) || status=$?
    assert_eq 1 "$status" "cs ends with the relaunch's status: $out" || return 1
    assert_eq 1 "$(_calls codex)" "(fixture) codex was started once" || return 1
    assert_output_contains "$out" "The switch to codex did not start; the handoff $HANDOFF stays armed" || return 1
    assert_eq 1 "$(printf '%s\n' "$out" | grep -c 'Reopen with either')" "said once" || return 1
    assert_output_contains "$out" 'cs rcf --engine codex --from-handoff' || return 1
    assert_output_contains "$out" 'cs rcf --engine claude$' || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "status: unconsumed" "the spend is undone" || return 1
    _lacks "$dir/.cs/handoffs/$HANDOFF" "consumed_by:" || return 1
    assert_eq "$HANDOFF" "$(cat "$dir/.cs/local/pending-handoff" 2>/dev/null)" "the handoff is armed again" || return 1
    assert_not_exists "$dir/.cs/local/pending-switch" || return 1
}

# The relaunched Codex ran, rotated (a newer handoff armed) and exited with an
# error: nothing is put back and no switch failure is claimed.
test_relaunched_conversation_that_rotated_then_failed_keeps_its_rotation() {
    local out status=0 dir thread later=2026-10-07-later.md
    _new_claude_session rrt
    dir=$(_dir rrt)
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH=codex"
    _plan codex "PLAN_HANDOFF=$later" "PLAN_EXIT=1"
    out=$("$CS_BIN" rrt </dev/null 2>&1) || status=$?
    assert_eq 1 "$status" "cs ends with codex's status" || return 1
    assert_eq 1 "$(_calls codex)" || return 1
    thread=$(cat "$dir/.cs/local/codex-thread-id")
    assert_output_not_contains "$out" 'did not start' "codex did start" || return 1
    assert_output_not_contains "$out" 'Reopen with either' || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "consumed_by: $thread" "the thread keeps what it took" || return 1
    assert_eq "$later" "$(cat "$dir/.cs/local/pending-handoff" 2>/dev/null)" "the newer rotation stays armed" || return 1
    _has "$dir/.cs/handoffs/$later" "status: unconsumed" || return 1
}

# The relaunched Codex reached its conversation (its SessionStart logged it),
# then exited with an error: the handoff stays spent, with no notice.
test_relaunched_conversation_that_ran_then_failed_keeps_the_handoff_spent() {
    local out status=0 dir thread
    _new_claude_session rrs
    dir=$(_dir rrs)
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH=codex"
    _plan codex "PLAN_EXIT=1" \
        "PLAN_CMD='echo \"2026-10-07 10:00:00 - Session started (source: resume, ID: x)\" >> \"\$CS_SESSION_DIR/.cs/local/session.log\"'"
    out=$("$CS_BIN" rrs </dev/null 2>&1) || status=$?
    assert_eq 1 "$status" "cs ends with codex's status" || return 1
    thread=$(cat "$dir/.cs/local/codex-thread-id")
    assert_output_not_contains "$out" 'did not start' "codex did start" || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "consumed_by: $thread" || return 1
    assert_not_exists "$dir/.cs/local/pending-handoff" "nothing is re-armed" || return 1
}

# A reinstall keeps the user's matcher on the group cs's hook sits in. With
# `clear` there, the hook never sees a launch's `resume` start.
_clear_only_codex_hook() {
    mkdir -p "$HOME/.codex"
    jq -n --arg cs "'$CS_BIN' -codex-hook session-start" '{hooks: {SessionStart: [{matcher: "clear", hooks: [
        {type: "command", command: "/user/on-clear"}, {type: "command", command: $cs}]}]}}' \
        > "$HOME/.codex/hooks.json"
}

# The relaunched Codex ran a turn the log never heard of, then exited with an
# error: its thread's history shows the turn, so the handoff stays spent.
test_relaunched_codex_that_ran_behind_a_clear_only_hook_keeps_the_handoff_spent() {
    local out status=0 dir thread
    _new_claude_session rcl
    dir=$(_dir rcl)
    _clear_only_codex_hook
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH=codex"
    _plan codex "PLAN_EXIT=1" "PLAN_CMD='\"\$CS_STUB_DIR/codex-turn\"'"
    out=$("$CS_BIN" rcl </dev/null 2>&1) || status=$?
    assert_eq 1 "$status" "cs ends with codex's status: $out" || return 1
    thread=$(cat "$dir/.cs/local/codex-thread-id")
    assert_exists "$CS_STUB_DIR/codex.turns" "(fixture) the turn ran" || return 1
    _lacks "$dir/.cs/local/session.log" "ID: $thread" "(fixture) the matcher keeps the start out of the log" || return 1
    assert_output_not_contains "$out" 'did not start' "codex did start" || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "consumed_by: $thread" || return 1
    assert_not_exists "$dir/.cs/local/pending-handoff" "nothing is re-armed" || return 1
}

# The same through a resume: the thread had turns before, and one more ran.
test_resumed_codex_that_ran_behind_a_clear_only_hook_keeps_the_handoff_spent() {
    local out status=0 dir thread
    _new_codex_session rcr
    dir=$(_dir rcr)
    thread=$(cat "$dir/.cs/local/codex-thread-id")
    printf 'turn-earlier\n' > "$CS_STUB_DIR/codex.turns"
    "$CS_BIN" rcr --engine claude </dev/null >/dev/null 2>&1 || { echo "  FAIL: claude open failed"; return 1; }
    _clear_only_codex_hook
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH='codex --resume'"
    _plan codex "PLAN_EXIT=1" "PLAN_CMD='\"\$CS_STUB_DIR/codex-turn\"'"
    out=$("$CS_BIN" rcr </dev/null 2>&1) || status=$?
    assert_eq 1 "$status" "cs ends with codex's status: $out" || return 1
    assert_eq 2 "$(_calls codex)" "(fixture) codex is relaunched once" || return 1
    assert_eq 2 "$(wc -l < "$CS_STUB_DIR/codex.turns" | tr -d ' ')" "(fixture) the turn ran" || return 1
    _lacks "$dir/.cs/local/session.log" "ID: $thread" "(fixture) the matcher keeps the start out of the log" || return 1
    assert_output_not_contains "$out" 'did not start' "codex did start" || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "consumed_by: $thread" || return 1
    assert_not_exists "$dir/.cs/local/pending-handoff" "nothing is re-armed" || return 1
}

# A resumed thread's earlier turns are no sign the relaunch ran: a Codex that
# never starts adds none, and the handoff goes back.
test_resume_relaunch_codex_cannot_start_puts_the_handoff_back() {
    local out status=0 dir
    _new_codex_session rcn
    dir=$(_dir rcn)
    printf 'turn-earlier\n' > "$CS_STUB_DIR/codex.turns"
    "$CS_BIN" rcn --engine claude </dev/null >/dev/null 2>&1 || { echo "  FAIL: claude open failed"; return 1; }
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH='codex --resume'"
    echo 1 > "$CS_STUB_DIR/codex.fail-early"
    out=$("$CS_BIN" rcn </dev/null 2>&1) || status=$?
    assert_eq 1 "$status" "cs ends with the relaunch's status: $out" || return 1
    assert_eq 2 "$(_calls codex)" "(fixture) codex was asked to resume" || return 1
    assert_output_contains "$out" "The switch to codex did not start; the handoff $HANDOFF stays armed" || return 1
    _has "$dir/.cs/handoffs/$HANDOFF" "status: unconsumed" "the spend is undone" || return 1
    _lacks "$dir/.cs/handoffs/$HANDOFF" "consumed_by:" || return 1
    assert_eq "$HANDOFF" "$(cat "$dir/.cs/local/pending-handoff" 2>/dev/null)" "the handoff is armed again" || return 1
}

# The target CLI vanished between cs -switch and the exit: the settle says
# so itself, leaves the handoff armed, and the run ends with the CLI's status.
test_settle_keeps_the_handoff_when_the_target_cli_went_missing() {
    local out status=0 dir
    _new_claude_session swn
    dir=$(_dir swn)
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH=codex" "PLAN_CMD='rm -f \"\$CODEX_BIN\"'"
    out=$("$CS_BIN" swn </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "claude itself ended well: $out" || return 1
    _has "$CS_STUB_DIR/switch.out" "Switch armed" "(fixture) the switch was armed" || return 1
    assert_output_contains "$out" "Not switching to codex:" || return 1
    assert_output_contains "$out" "not found; the handoff $HANDOFF stays armed" || return 1
    assert_output_contains "$out" 'cs swn --engine codex --from-handoff' || return 1
    assert_output_contains "$out" 'cs swn --engine claude$' || return 1
    assert_eq 0 "$(_calls codex)" "no relaunch" || return 1
    assert_eq "$HANDOFF" "$(cat "$dir/.cs/local/pending-handoff")" "the handoff stays armed" || return 1
    assert_not_exists "$dir/.cs/local/pending-switch" || return 1
}

# A pending-switch naming the engine that is running, or none cs knows, is
# dropped by the settle rather than relaunched.
test_settle_refuses_a_switch_that_names_no_other_engine() {
    local out status=0 dir bad
    _new_claude_session swg
    dir=$(_dir swg)
    for bad in claude wat; do
        status=0
        _plan claude "PLAN_HANDOFF=$HANDOFF" \
            "PLAN_RAW_SWITCH=\"engine=$bad\\nmode=fresh\\nhandoff=$HANDOFF\\nrun=\$CS_RUN_ID\\n\""
        out=$("$CS_BIN" swg </dev/null 2>&1) || status=$?
        assert_eq 0 "$status" "run failed: $out" || return 1
        assert_output_contains "$out" "Not switching: the pending switch names no other engine ($bad)." || return 1
        assert_not_exists "$dir/.cs/local/pending-switch" "consumed once" || return 1
    done
    assert_eq 3 "$(_calls claude)" "the open and two runs; no relaunch" || return 1
    assert_eq 0 "$(_calls codex)" || return 1
}

# A session log left in .cs/local, which an encrypted session's
# open refuses: the verb says so before the skill writes a handoff.
test_verb_refuses_an_encrypted_session_that_would_not_reopen() {
    local out status=0 dir
    _fake_run vlo codex
    dir="$CS_SESSION_DIR"
    mkdir -p "$dir/.cs/private"
    _arm
    echo '2026-10-07 10:00:00 - Session started (source: resume, ID: x)' > "$dir/.cs/local/session.log"
    out=$("$CS_BIN" -switch claude 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: a switch the reopen would refuse must refuse now"; return 1; }
    assert_output_contains "$out" 'cs would not reopen the session' || return 1
    assert_output_contains "$out" 'session.log in plaintext' "names what to fix" || return 1
    assert_eq 1 "$(printf '%s\n' "$out" | grep -c .)" "one line" || return 1
    assert_not_exists "$dir/.cs/private/pending-switch" || return 1
    status=0; out=$("$CS_BIN" -switch --check claude 2>&1) || status=$?
    [ "$status" -ne 0 ] && assert_output_contains "$out" 'session.log in plaintext' || return 1
    mv "$dir/.cs/local/session.log" "$dir/.cs/private/session.log"
    out=$("$CS_BIN" -switch --check claude 2>&1) || { echo "  FAIL: moved into the vault, --check must pass: $out"; return 1; }
}

test_switch_keeps_selected_launch_options() {
    local out status=0
    _new_claude_session selected-options
    cat > "$CS_STUB_DIR/claude.plan" <<PLAN
PLAN_HANDOFF=$HANDOFF
PLAN_SWITCH='codex --model=provider/model --effort=xhigh --native-approval'
PLAN
    out=$("$CS_BIN" selected-options --resume </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "switch options failed: $out" || return 1
    _has "$CS_STUB_DIR/codex.args.1" '--model' || return 1
    _has "$CS_STUB_DIR/codex.args.1" 'provider/model' || return 1
    _has "$CS_STUB_DIR/codex.args.1" 'model_reasoning_effort="xhigh"' || return 1
    assert_file_not_contains "$CS_STUB_DIR/codex.args.1" '^--approve-for-me$' || return 1
}

test_switch_marker_keeps_spaces_in_selected_model() {
    _fake_run options-marker claude
    _arm
    "$CS_BIN" -switch codex --model 'model with spaces $(literal)' --effort high --approve-for-me >/dev/null 2>&1 || return 1
    _has "$CS_SESSION_DIR/.cs/local/pending-switch" 'model=model with spaces $(literal)' || return 1
    _has "$CS_SESSION_DIR/.cs/local/pending-switch" 'approval=auto' || return 1
}


# Handoff receipts deliberately reject temporary or agent-writable roots.
# Only tests exercising Antigravity create this private throwaway host cache.
_enable_antigravity() {
    use_fake_keychain
    mkdir -p "$SWITCH_TEST_CACHE_PARENT" || return 1
    SWITCH_TEST_CACHE=$(mktemp -d "$SWITCH_TEST_CACHE_PARENT/cs-switch-test.XXXXXX") || return 1
    export CS_CACHE_DIR="$SWITCH_TEST_CACHE"
    ( source "$SCRIPT_DIR/../lib/01-manifests.sh" && _antigravity_plugin_register "$CS_BIN" )
}

test_antigravity_requires_an_explicit_destination() {
    local out status=0
    _fake_run choose antigravity
    _arm
    out=$("$CS_BIN" -switch --check 2>&1) || status=$?
    assert_eq 1 "$status" || return 1
    assert_output_contains "$out" 'Choose a target explicitly' || return 1
    assert_not_exists "$CS_SESSION_DIR/.cs/local/pending-switch"
}

test_all_antigravity_engine_pairs_carry_fresh_and_resumed_handoffs() {
    local source target mode name out before saved
    _enable_antigravity || return 1
    for source in claude codex antigravity; do
        for target in claude codex antigravity; do
            [ "$source" != "$target" ] || continue
            # The existing suites cover Claude <-> Codex in depth.
            [ "$source" = antigravity ] || [ "$target" = antigravity ] || continue
            for mode in fresh resume; do
                name="$source-$target-$mode"
                "$CS_BIN" "$name" --engine "$target" </dev/null >/dev/null 2>&1 || return 1
                saved=$(cat "$(_dir "$name")/.cs/local/antigravity-conversation" 2>/dev/null || true)
                "$CS_BIN" "$name" --engine "$source" --fresh </dev/null >/dev/null 2>&1 || return 1
                before=$(_calls "$target")
                _plan "$source" "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH='$target $([ "$mode" = fresh ] || printf -- --resume) --model provider/model --effort high --native-approval'"
                out=$("$CS_BIN" "$name" --resume </dev/null 2>&1) || { echo "$out"; return 1; }
                assert_eq "$((before + 1))" "$(_calls "$target")" "$name launched target once: $out" || return 1
                assert_eq "$target" "$(_state "$(_dir "$name")" engine)" || return 1
                _has "$CS_STUB_DIR/switch.out" 'Switch armed:' || return 1
                _has "$CS_STUB_DIR/$target.args.$((before + 1))" 'provider/model' || return 1
                _has "$(_dir "$name")/.cs/handoffs/$HANDOFF" 'status: consumed' || return 1
                assert_not_exists "$(_dir "$name")/.cs/local/pending-handoff" || return 1
                assert_not_exists "$(_dir "$name")/.cs/local/pending-switch" || return 1
                if [ "$target" = antigravity ]; then
                    _has "$CS_STUB_DIR/antigravity.args.$((before + 1))" --prompt-interactive || return 1
                    _has "$CS_STUB_DIR/antigravity.args.$((before + 1))" high || return 1
                    assert_file_not_contains "$CS_STUB_DIR/antigravity.args.$((before + 1))" '^--mode$'  || return 1
                    if [ "$mode" = resume ]; then
                        _has "$CS_STUB_DIR/antigravity.args.$((before + 1))" "$saved" || return 1
                        _has "$CS_STUB_DIR/antigravity.args.$((before + 1))" 'work done since you last ran here' || return 1
                    else
                        _lacks "$CS_STUB_DIR/antigravity.args.$((before + 1))" --conversation || return 1
                        [ "$saved" != "$(cat "$(_dir "$name")/.cs/local/antigravity-conversation")" ] || { echo '  FAIL: fresh target must bind a new ID'; return 1; }
                    fi
                    assert_not_exists "$CS_CACHE_DIR/antigravity-runs/$(_envv antigravity "$((before + 1))" CS_RUN_ID)" || return 1
                else
                    _has "$CS_STUB_DIR/switch.out" /exit || return 1
                fi
            done
        done
    done
}

test_antigravity_resume_without_a_binding_falls_back_to_fresh() {
    local out
    _enable_antigravity || return 1
    _new_claude_session no-agy-binding
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH='antigravity --resume'"
    out=$("$CS_BIN" no-agy-binding --resume </dev/null 2>&1) || { echo "$out"; return 1; }
    assert_output_contains "$out" 'No recorded antigravity conversation' || return 1
    _has "$CS_STUB_DIR/antigravity.args.1" --prompt-interactive || return 1
    _lacks "$CS_STUB_DIR/antigravity.args.1" --conversation
}

test_antigravity_ambiguous_switch_is_never_replayed() {
    local out status mode name before
    _enable_antigravity || return 1
    for mode in fresh resume; do
        name="ambiguous-$mode"
        "$CS_BIN" "$name" --engine antigravity </dev/null >/dev/null 2>&1 || return 1
        "$CS_BIN" "$name" --engine claude --fresh </dev/null >/dev/null 2>&1 || return 1
        before=$(_calls antigravity)
        printf '1\n' > "$CS_STUB_DIR/antigravity.fail-early"
        _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH='antigravity $([ "$mode" = fresh ] || printf -- --resume)'"
        status=0
        out=$("$CS_BIN" "$name" --resume </dev/null 2>&1) || status=$?
        assert_eq 1 "$status" || return 1
        assert_output_contains "$out" 'needs recovery' || return 1
        assert_output_not_contains "$out" 'stays armed. Reopen with either' || return 1
        assert_output_contains "$out" 'do not replay with --from-handoff' || return 1
        rm "$CS_STUB_DIR/antigravity.fail-early"
        status=0
        out=$("$CS_BIN" "$name" --from-handoff </dev/null 2>&1) || status=$?
        assert_eq 1 "$status" || return 1
        assert_eq "$((before + 1))" "$(_calls antigravity)" "no second prompt" || return 1
    done
}

test_antigravity_unsafe_journal_never_advises_replay() {
    local out status kind name
    _enable_antigravity || return 1
    for kind in missing permissions entry; do
        name="unsafe-$kind"
        _new_claude_session "$name"
        printf '1\n' > "$CS_STUB_DIR/antigravity.fail-early"
        printf '%s\n' "$kind" > "$CS_STUB_DIR/antigravity.break-journal"
        _plan claude "PLAN_HANDOFF=$HANDOFF" 'PLAN_SWITCH=antigravity'
        status=0
        out=$("$CS_BIN" "$name" --resume </dev/null 2>&1) || status=$?
        assert_eq 1 "$status" || return 1
        assert_output_contains "$out" 'needs recovery' || return 1
        assert_output_contains "$out" 'do not replay with --from-handoff' || return 1
        assert_output_not_contains "$out" 'did not start' || return 1
        rm "$CS_STUB_DIR/antigravity.fail-early" "$CS_STUB_DIR/antigravity.break-journal"
    done
}

test_failed_antigravity_after_a_turn_keeps_the_handoff_spent() {
    local out status=0
    _enable_antigravity || return 1
    _new_claude_session agy-turn
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH=antigravity"
    _plan antigravity 'PLAN_EXIT=1'
    out=$("$CS_BIN" agy-turn --resume </dev/null 2>&1) || status=$?
    assert_eq 1 "$status" || return 1
    _has "$(_dir agy-turn)/.cs/handoffs/$HANDOFF" 'status: consumed' || return 1
    assert_output_not_contains "$out" 'did not start' || return 1
    assert_not_exists "$(_dir agy-turn)/.cs/local/pending-handoff"
}

test_antigravity_cancel_preserves_the_native_reopen_route() {
    local out
    _fake_run cancel-agy antigravity
    _arm
    "$CS_BIN" -switch claude >/dev/null 2>&1 || return 1
    out=$("$CS_BIN" -switch cancel 2>&1) || return 1
    assert_output_contains "$out" '--engine antigravity --from-handoff' || return 1
    assert_output_not_contains "$out" '/clear' || return 1
    assert_exists "$CS_SESSION_DIR/.cs/local/pending-handoff"
}

test_antigravity_preflight_and_settle_keep_unsupported_targets_safe() {
    local out status=0 dir
    _enable_antigravity || return 1
    _fake_run preflight claude
    dir="$CS_SESSION_DIR"
    # An encrypted session switches to Antigravity, which runs it on a home
    # inside its vault (lib/79-antigravity-vault.sh); --check writes nothing.
    mkdir -p "$dir/.cs/private"
    out=$("$CS_BIN" -switch antigravity --check 2>&1) || status=$?
    assert_eq 0 "$status" "an encrypted session may switch to Antigravity: $out" || return 1
    assert_output_not_contains "$out" 'this session is encrypted' || return 1
    assert_not_exists "$dir/.cs/private/pending-switch" || return 1
    rmdir "$dir/.cs/private"
    _arm
    "$CS_BIN" -switch antigravity --check >/dev/null 2>&1 || return 1
    assert_not_exists "$dir/.cs/local/pending-switch" || return 1
    # The CLI exists at arm time but disappears before exit.
    unset CS_SESSION_DIR CS_SESSION_NAME CS_SESSION_META_DIR CS_RUN_ID CS_RUN_ENGINE
    _new_claude_session lost-agy
    _plan claude "PLAN_HANDOFF=$HANDOFF" 'PLAN_SWITCH=antigravity' "PLAN_CMD='rm -f \"\$AGY_BIN\"'"
    out=$("$CS_BIN" lost-agy --resume </dev/null 2>&1) || { echo "$out"; return 1; }
    assert_eq 0 "$(_calls antigravity)" || return 1
    assert_output_contains "$out" 'Not switching to antigravity' || return 1
    _has "$(_dir lost-agy)/.cs/handoffs/$HANDOFF" 'status: unconsumed'
}

test_antigravity_source_error_leaves_the_handoff_for_reopen() {
    local out status=0
    _enable_antigravity || return 1
    "$CS_BIN" agy-error --engine antigravity </dev/null >/dev/null 2>&1 || return 1
    _plan antigravity "PLAN_HANDOFF=$HANDOFF" 'PLAN_SWITCH=codex' 'PLAN_EXIT=1'
    out=$("$CS_BIN" agy-error --resume </dev/null 2>&1) || status=$?
    assert_eq 1 "$status" || return 1
    assert_eq 0 "$(_calls codex)" || return 1
    assert_output_contains "$out" 'antigravity exited with status 1' || return 1
    _has "$(_dir agy-error)/.cs/handoffs/$HANDOFF" 'status: unconsumed'
}

test_antigravity_target_automatic_approval_is_explicit() {
    local out
    _enable_antigravity || return 1
    _new_claude_session agy-approval
    _plan claude "PLAN_HANDOFF=$HANDOFF" "PLAN_SWITCH='antigravity --approve-for-me'"
    out=$("$CS_BIN" agy-approval --resume </dev/null 2>&1) || { echo "$out"; return 1; }
    _has "$CS_STUB_DIR/antigravity.args.1" --mode || return 1
    _has "$CS_STUB_DIR/antigravity.args.1" auto
}

run_test test_antigravity_preflight_and_settle_keep_unsupported_targets_safe
run_test test_antigravity_source_error_leaves_the_handoff_for_reopen
run_test test_antigravity_target_automatic_approval_is_explicit

run_test test_antigravity_requires_an_explicit_destination
run_test test_all_antigravity_engine_pairs_carry_fresh_and_resumed_handoffs
run_test test_antigravity_resume_without_a_binding_falls_back_to_fresh
run_test test_antigravity_unsafe_journal_never_advises_replay
run_test test_antigravity_ambiguous_switch_is_never_replayed
run_test test_failed_antigravity_after_a_turn_keeps_the_handoff_spent
run_test test_antigravity_cancel_preserves_the_native_reopen_route

run_test test_verb_defaults_to_the_other_engine_and_writes_the_file
run_test test_verb_from_codex_targets_claude_and_says_quit
run_test test_verb_refuses_the_same_engine
run_test test_verb_refusals_name_the_fix_and_write_nothing
run_test test_verb_refuses_while_an_unattended_run_is_going
run_test test_verb_refuses_a_second_switch_and_cancel_keeps_the_handoff
run_test test_check_passes_without_a_handoff_and_writes_nothing
run_test test_verb_refuses_a_target_without_rotation
run_test test_encrypted_session_keeps_the_switch_in_private_and_refuses_when_locked
run_test test_claude_from_handoff_takes_r_without_asking
run_test test_claude_from_handoff_picks_an_unarmed_pending_handoff
run_test test_from_handoff_refuses_without_a_handoff_and_conflicts
run_test test_codex_from_handoff_starts_a_thread_from_the_handoff
run_test test_codex_from_handoff_starts_an_encrypted_session_from_the_vault
run_test test_codex_open_of_an_encrypted_session_runs_the_pre_open
run_test test_switch_from_claude_relaunches_codex_from_the_handoff
run_test test_switch_from_codex_relaunches_claude_from_the_handoff
run_test test_round_trip_carries_each_engine_s_work_forward
run_test test_failed_cli_exit_does_not_relaunch_and_names_both_ways_back
run_test test_a_clear_that_took_the_handoff_drops_the_switch
run_test test_a_switch_another_run_wrote_is_ignored
run_test test_resume_mode_from_claude_resumes_codex_with_the_handoff
run_test test_resume_mode_from_codex_resumes_claude_with_the_handoff
run_test test_resume_mode_without_a_recorded_conversation_starts_fresh
run_test test_worktree_session_relaunches_under_its_own_name
run_test test_staged_feature_mails_its_base_once_after_a_switch_relaunch
run_test test_encrypted_codex_session_leaves_the_vault_handoff_to_claude
run_test test_relaunch_that_cannot_start_names_both_ways_back
run_test test_relaunch_refused_by_an_open_step_names_both_ways_back
run_test test_encrypted_leftovers_stop_the_open_under_either_engine
run_test test_codex_from_handoff_labels_a_handoff_from_another_checkout
run_test test_relaunch_ignores_user_variables_named_like_its_locals
run_test test_resume_relaunch_claude_refuses_puts_the_handoff_back
run_test test_fresh_relaunch_codex_cannot_start_puts_the_handoff_back
run_test test_relaunched_conversation_that_rotated_then_failed_keeps_its_rotation
run_test test_relaunched_conversation_that_ran_then_failed_keeps_the_handoff_spent
run_test test_relaunched_codex_that_ran_behind_a_clear_only_hook_keeps_the_handoff_spent
run_test test_resumed_codex_that_ran_behind_a_clear_only_hook_keeps_the_handoff_spent
run_test test_resume_relaunch_codex_cannot_start_puts_the_handoff_back
run_test test_settle_keeps_the_handoff_when_the_target_cli_went_missing
run_test test_settle_refuses_a_switch_that_names_no_other_engine
run_test test_verb_refuses_an_encrypted_session_that_would_not_reopen

run_test test_switch_keeps_selected_launch_options
run_test test_switch_marker_keeps_spaces_in_selected_model
report_results
