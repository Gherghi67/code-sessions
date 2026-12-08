# ABOUTME: cs -switch: a rotate that also moves the session to another engine (Claude, Codex or Antigravity).
# ABOUTME: The verb arms pending-switch; the run settles it at exit and main re-execs cs under the target.

# The flow. The switch skill runs rotate's steps (a handoff written and armed
# in pending-handoff), then `cs -switch [engine] [--resume]` checks the target
# and writes <private dir>/pending-switch naming this run. The user exits the
# CLI. cs_launch_session settles the switch before its cleanup, while the lease
# is held and an encrypted session's vault is still mounted (_switch_settle);
# main then re-execs cs for the target from the environment this launch began
# with (_switch_relaunch): `<name> --engine <target> --from-handoff` for a fresh
# conversation, or `--resume`, which feeds the handoff to the target's recorded
# conversation as its first message. No transcript crosses engines: the handoff
# carries the work, as it does for a rotate.
#
# pending-switch is key=value lines, written atomically:
#   engine=<target>  mode=fresh|resume  handoff=<basename>  run=<CS_RUN_ID>
# The run that wrote it is the only one that consumes it, once.

# The file, in .cs/local or an encrypted session's .cs/private. Fails while
# the vault is locked, as cs_private_dir does.
_switch_file() {  # session_dir
    local private
    private=$(cs_private_dir "$1/.cs") || return 1
    printf '%s/pending-switch\n' "$private"
}

# One field of a pending switch, or nothing. The value is everything after the
# first '=', so a handoff name holding one survives.
_switch_field() {  # file, key
    awk -v key="$2" 'index($0, key "=") == 1 { print substr($0, length(key) + 2); exit }' "$1" 2>/dev/null || true
}

# Preserve the established Claude/Codex defaults. Antigravity has two
# destinations and requires an explicit choice; registry ordering is no policy.
_switch_other_engine() {  # engine
    case "$1" in
        claude) printf 'codex\n' ;;
        codex) printf 'claude\n' ;;
        *) return 1 ;;
    esac
}

# Target readiness shared by the read-only verb and the exit-time consumer.
# An older ambiguous Antigravity attempt must be recovered before sending
# another prompt, even when its binding still names the previous conversation.
_switch_target_ready() {  # target, session_dir
    if [ "$1" = antigravity ]; then
        _antigravity_rotation_hook_ready || {
            printf 'the cs Antigravity hook is missing or disabled; enable its PreInvocation hook or run setup.sh again'
            return 1
        }
        if _launch_handoff_needs_recovery "$2" antigravity; then
            printf 'an Antigravity handoff attempt needs recovery; reopen with --engine antigravity --resume and inspect native history if no consumer was recorded; do not replay with --from-handoff'
            return 1
        fi
    fi
    return 0
}

# How the user leaves each CLI. /clear cannot change engines; only an exit
# hands control back to the cs that relaunches.
_switch_quit_command() {  # engine
    case "$1" in
        claude|antigravity) printf '/exit\n' ;;
        codex) printf '/quit\n' ;;
        *) printf 'its own exit command\n' ;;
    esac
}

# The approval a switch's relaunch starts with: the one it recorded, or the
# target's own default when it recorded none, as _cs_native_launch_options
# applies them: Codex reviews automatically, Claude keeps its own settings.
_switch_target_approval() {  # target, recorded
    case "$2" in
        auto|native) printf '%s\n' "$2" ;;
        *) if [ "$1" = codex ]; then printf 'auto\n'; else printf 'native\n'; fi ;;
    esac
}

# The relaunch a switch would start, in words: engine, model, effort when one
# was asked for, and approval. Codex's count names it before it acts.
_switch_target_summary() {  # file
    local target model effort words
    target=$(_switch_field "$1" engine)
    model=$(_switch_field "$1" model)
    effort=$(_switch_field "$1" effort)
    if [ -n "$model" ]; then words="model $model"; else words="its default model"; fi
    [ -z "$effort" ] || words="$words, effort $effort"
    if [ "$(_switch_target_approval "$target" "$(_switch_field "$1" approval)")" = auto ]; then
        words="$words, automatic approval"
    else
        words="$words, native approval"
    fi
    printf '%s (%s)\n' "$target" "$words"
}

# The installer records which engines it set up (skills, hooks). No record is
# an install from before the choice existed, which set up both.
_switch_engine_installed() {  # engine
    local engines
    engines=$(cat "${CS_INSTALL_DIR:-$HOME/.local/bin}/.cs-install-engines" 2>/dev/null) || return 0
    [ -n "$engines" ] || return 0
    [[ ",$engines," == *",$1,"* ]]
}

# The two ways back, for every outcome that leaves the handoff armed.
_switch_reopen_hint() {  # session_name, target, previous_engine
    printf '  cs %s --engine %s --from-handoff\n  cs %s --engine %s\n' "$1" "$2" "$1" "$3"
}

# An encrypted session keeps its handoffs and marker in .cs/private (linked
# into the vault), as cs_private_dir and cs_handoff_dir decide.
_switch_session_encrypted() {  # session_dir
    [ -e "$1/.cs/private" ] || [ -L "$1/.cs/private" ]
}

# Every engine starts from a handoff kept in the vault, and keeps its
# conversations there (.cs/claude-config, .cs/private/codex-home,
# .cs/private/antigravity-home).
_switch_engine_reads_vault() {  # engine
    case "$1" in claude|codex|antigravity) return 0 ;; esac
    return 1
}

_switch_usage() {
    error "Usage: cs -switch [--check] [claude|codex|antigravity] [--resume] [--model MODEL] [--effort LEVEL] [--approve-for-me|--native-approval], or cs -switch cancel"
}

# cs -switch [--check] [claude|codex|antigravity] [--resume] | cancel
# Run from inside the conversation, after the handoff is written and armed.
# Every refusal is one line naming the fix. --check runs all of them except the
# armed-handoff one and writes nothing: the skill asks before writing a handoff.
cmd_switch() {
    local target="" mode=fresh check="" arg model="" effort="" approval=""
    if [ "${1:-}" = cancel ]; then
        [ $# -eq 1 ] || _switch_usage
        _switch_cancel
        return $?
    fi
    while [ $# -gt 0 ]; do
        arg="$1"
        case "$arg" in
            --check) check=1 ;;
            --resume) mode=resume ;;
            --model|--effort)
                [ $# -ge 2 ] || _switch_usage
                _cs_launch_option_value "$arg" "$2"
                if [ "$arg" = --model ]; then model="$2"; else effort="$2"; fi
                shift
                ;;
            --model=*|--effort=*)
                _cs_launch_option_value "${arg%%=*}" "${arg#*=}"
                if [ "${arg%%=*}" = --model ]; then model="${arg#*=}"; else effort="${arg#*=}"; fi
                ;;
            --approve-for-me) approval=auto ;;
            --native-approval) approval=native ;;
            -*) _switch_usage ;;
            *)
                [ -z "$target" ] || _switch_usage
                target="$arg"
                ;;
        esac
        shift
    done

    local session_dir="${CS_SESSION_DIR:-}" name="${CS_SESSION_NAME:-}"
    [ -n "$session_dir" ] && [ -d "$session_dir/.cs" ] \
        || error "cs -switch runs inside a cs session; open one with: cs <name>"
    [ -n "$name" ] || name=$(basename "$session_dir")
    # The launcher consumes only the switch its own run wrote, so a shell
    # without a run (or with a stale one) would arm something nothing takes.
    [ -n "${CS_RUN_ID:-}" ] \
        || error "cs -switch runs inside the conversation cs launched; open the session with: cs $name"
    jq -e --arg id "$CS_RUN_ID" '.run_id == $id' "$session_dir/.cs/local/run-lease.json" >/dev/null 2>&1 \
        || error "No live cs run of $name matches this shell's CS_RUN_ID; run cs -switch from the conversation cs launched"
    # An unattended run works behind rails only Claude Code has.
    ! _unattended_rails_on "$name" \
        || error "cs -switch: an unattended run is going in $name, and it runs only under Claude, so it does not switch engines."
    local file
    file=$(_switch_file "$session_dir") \
        || error "$name's vault is locked (.cs/private $(cs_private_state "$session_dir/.cs")); mount it, then run cs -switch again"

    local current
    current=$(_cs_current_engine) || exit 1
    cs_engine_supports "$current" engine_switch \
        || error "cs -switch is not supported under $current yet; exit, then reopen with: cs $name --engine <engine>"
    # A switch leaves from a handoff the rotate skill wrote in this
    # conversation, so the engine it leaves needs rotation too.
    cs_engine_supports "$current" rotation \
        || error "cs -switch is not supported under $current yet: its adapter has no rotation support to write the handoff. Exit, then reopen with: cs $name --engine <engine>"
    if [ -z "$target" ]; then
        target=$(_switch_other_engine "$current") \
            || error "Choose a target explicitly: cs -switch claude or cs -switch codex (current engine: $current)"
    fi
    cs_engine_known "$target" || error "Unknown engine: $target. Choose $(cs_engine_choices)."
    [ "$target" != "$current" ] \
        || error "This conversation already runs under $current; use the rotate skill to start fresh in the same engine"
    # Asked first: no reinstall or install makes a target without rotation one.
    cs_engine_supports "$target" rotation \
        || error "Cannot switch to $target: its adapter has no rotation support to start from the handoff; use the rotate skill instead"
    cs_engine_supports "$target" engine_switch \
        || error "Cannot switch to $target: its adapter has no engine switch support; exit, then reopen with: cs $name --engine $target"
    _switch_engine_installed "$target" \
        || error "$target is not set up by this cs install; reinstall with CS_INSTALL_ENGINES=claude,codex,antigravity, then switch"
    local missing
    missing=$(cs_engine_call "$target" dependencies) || exit 1
    [ -z "$missing" ] \
        || error "Cannot switch to $target: ${missing//$'\n'/ } not found; install it, then run cs -switch again"
    if _switch_session_encrypted "$session_dir" && ! _switch_engine_reads_vault "$target"; then
        error "Cannot switch to $target: this session is encrypted, and $target does not read handoffs from .cs/private yet; use the rotate skill to continue in $current"
    fi
    local readiness
    readiness=$(_switch_target_ready "$target" "$session_dir") \
        || error "Cannot switch to $target: $readiness"
    # The relaunch opens the session again, and an encrypted one refuses with
    # plaintext leftovers beside its vault (a session.log an older Codex run
    # left in .cs/local). Asked now, before the skill writes a handoff for nothing.
    local refusal
    if _switch_session_encrypted "$session_dir" \
        && ! refusal=$( (_refuse_unmounted_meta "$name" "$session_dir") 2>&1 ); then
        refusal=$(printf '%s' "$refusal" | sed $'s/\033\\[[0-9;]*m//g; s/^Error: //' | head -1)
        error "Cannot switch to $target: cs would not reopen the session. $refusal"
    fi
    if [ -f "$file" ]; then
        error "A switch to $(_switch_field "$file" engine) is already pending; exit this CLI to take it, or run: cs -switch cancel"
    fi

    if [ -n "$check" ]; then
        printf 'cs can switch %s from %s to %s (%s).\n' "$name" "$current" "$target" "$mode"
        return 0
    fi

    local handoff
    handoff=$(_rotation_armed_handoff "$session_dir")
    [ -n "$handoff" ] \
        || error "No rotation handoff is armed; write and arm one first (rotate's steps 1-9), then run cs -switch again"
    local write_switch=cs_write_atomic
    [ "$current" != antigravity ] || write_switch=_antigravity_autoclear_write_switch
    "$write_switch" "$file" printf 'engine=%s\nmode=%s\nhandoff=%s\nrun=%s\nmodel=%s\neffort=%s\napproval=%s\n' \
        "$target" "$mode" "$handoff" "$CS_RUN_ID" "$model" "$effort" "$approval" \
        || error "Could not write $file"
    local how="a fresh $target conversation"
    [ "$mode" = fresh ] || how="$target's last conversation"
    printf 'Switch armed: exit this CLI with %s, and cs reopens %s in %s from %s.\n' \
        "$(_switch_quit_command "$current")" "$name" "$how" "$handoff"
}

# Drops the pending switch and nothing else: the handoff stays armed, so a
# /clear in this engine still continues from it.
_switch_cancel() {
    local session_dir="${CS_SESSION_DIR:-}" file target
    [ -n "$session_dir" ] && [ -d "$session_dir/.cs" ] \
        || error "cs -switch cancel runs inside a cs session"
    file=$(_switch_file "$session_dir") \
        || error "The vault is locked (.cs/private $(cs_private_state "$session_dir/.cs")); mount it, then run cs -switch cancel again"
    if [ ! -f "$file" ]; then
        printf 'No switch is pending.\n'
        return 0
    fi
    target=$(_switch_field "$file" engine)
    rm -f "$file" || error "Could not remove $file"
    if [ "$(_cs_current_engine)" = antigravity ]; then
        printf 'Switch to %s cancelled; the handoff stays armed. Exit, then reopen with: cs %s --engine antigravity --from-handoff\n' "${target:-the other engine}" "${CS_SESSION_NAME:-$(basename "$session_dir")}"
    else
        printf 'Switch to %s cancelled; the handoff stays armed, so /clear here continues from it.\n' "${target:-the other engine}"
    fi
}

# Called by cs_launch_session as a run starts, with the lease held: any pending
# switch is a previous run's, left by a launcher that ended without settling it
# (a closed terminal). Left in place it would turn the mod's countdown into an
# /exit and refuse every later switch.
_switch_run_start() {  # session_dir
    local file
    # A switch relaunch: the handoff it comes to carry, for its settle.
    if [ -n "${_cs_switched_from:-}" ]; then
        _cs_switch_carry=$(_rotation_armed_handoff "$1")
    fi
    file=$(_switch_file "$1") || return 0
    [ -f "$file" ] || return 0
    rm -f "$file" 2>/dev/null || return 0
    printf "${DIM:-}Dropped a pending engine switch an earlier run left behind.${NC:-}\n"
}

# Called by cs_launch_session after the CLI exits, before cleanup releases the
# lease and detaches an encrypted session's vault. Best-effort: it decides and
# says why, and never fails the run. A relaunch is left in _cs_switch_* for
# main, which execs it once cs_launch_session has returned.
_switch_settle() {  # session_name, session_dir, engine, run_status
    local name="$1" dir="$2" engine="$3" status="$4"
    local file target mode handoff run handoffs missing binding refusal model effort approval

    # A switch relaunch whose CLI failed: its handoff goes back to armed unless
    # the conversation evidently ran. Either way this run has spoken for the
    # relaunch, so main's exit guard (for failures before the run) stays quiet.
    if [ -n "${_cs_switched_from:-}" ]; then
        [ "$status" -eq 0 ] || _switch_relaunch_failed "$name" "$dir" "$engine"
        _cs_switch_reported=1
    fi

    file=$(_switch_file "$dir") || return 0
    [ -f "$file" ] || return 0
    run=$(_switch_field "$file" run)
    # Another run's switch is not this run's to take.
    [ -n "$run" ] && [ "$run" = "${CS_RUN_ID:-}" ] || return 0
    target=$(_switch_field "$file" engine)
    mode=$(_switch_field "$file" mode)
    handoff=$(_switch_field "$file" handoff)
    model=$(_switch_field "$file" model)
    effort=$(_switch_field "$file" effort)
    approval=$(_switch_field "$file" approval)
    # Consumed once, whatever happens next.
    rm -f "$file" 2>/dev/null || true

    if ! cs_engine_known "$target" || [ "$target" = "$engine" ]; then
        printf 'Not switching: the pending switch names no other engine (%s).\n' "${target:-none}" >&2
        return 0
    fi
    # The marker is agent-writable, and an unattended run's shell writes the
    # session: a going run stays under Claude, as cmd_switch says.
    if _unattended_rails_on "$name"; then
        printf 'Not switching to %s: an unattended run is going in %s, and it runs only under Claude.\n' "$target" "$name" >&2
        return 0
    fi
    # The marker lives in the agent-writable session. Recheck capabilities
    # here as well as in cmd_switch: rotation alone permits no engine move.
    if ! cs_engine_supports "$engine" engine_switch || ! cs_engine_supports "$target" engine_switch \
        || ! cs_engine_supports "$engine" rotation || ! cs_engine_supports "$target" rotation; then
        printf 'Not switching to %s: engine switch support is required on both engines; the handoff stays armed.\n' "$target" >&2
        return 0
    fi
    if [ "$status" -ne 0 ]; then
        printf 'Not switching to %s: %s exited with status %s; the handoff %s stays armed. Reopen with either:\n' \
            "$target" "$engine" "$status" "$handoff" >&2
        _switch_reopen_hint "$name" "$target" "$engine" >&2
        return 0
    fi
    handoffs=$(cs_handoff_dir "$dir/.cs") || return 0
    case "$handoff" in ''|*/*|*\\*) handoff="" ;; esac
    if [ -z "$handoff" ] || [ ! -f "$handoffs/$handoff" ] || ! _handoff_is_unconsumed "$handoffs/$handoff"; then
        printf "${DIM:-}Not switching to %s: the handoff %s was already taken (a /clear in %s continues from it).${NC:-}\n" \
            "$target" "${handoff:-it named}" "$engine"
        return 0
    fi
    missing=$(cs_engine_call "$target" dependencies 2>/dev/null) || missing="$target"
    if [ -n "$missing" ]; then
        printf 'Not switching to %s: %s not found; the handoff %s stays armed. Reopen with either:\n' \
            "$target" "${missing//$'\n'/ }" "$handoff" >&2
        _switch_reopen_hint "$name" "$target" "$engine" >&2
        return 0
    fi
    # The relaunch opens the session again, and an encrypted one with
    # plaintext leftovers beside its vault (a session.log an older Codex run
    # left in .cs/local) would be refused after its pre-open has taken over the
    # exit trap. Ask now, while the handoff can still be named.
    if ! refusal=$( (_refuse_unmounted_meta "$name" "$dir") 2>&1 ); then
        printf 'Not switching to %s: the session would not reopen.\n%s\nThe handoff %s stays armed. Fix that, then reopen with either:\n' \
            "$target" "$refusal" "$handoff" >&2
        _switch_reopen_hint "$name" "$target" "$engine" >&2
        return 0
    fi
    if ! _switch_engine_installed "$target" \
        || { _switch_session_encrypted "$dir" && ! _switch_engine_reads_vault "$target"; }; then
        printf 'Not switching to %s: it is not installed or cannot read this encrypted session; the handoff stays armed.\n' "$target" >&2
        return 0
    fi
    if ! refusal=$(_switch_target_ready "$target" "$dir"); then
        printf 'Not switching to %s: %s; the handoff stays armed.\n' "$target" "$refusal" >&2
        return 0
    fi
    if [ "$mode" = resume ]; then
        binding=$(cs_binding_read "$dir" "$target" 2>/dev/null) || binding=""
        if ! _is_uuid "$binding"; then
            printf "${DIM:-}No recorded %s conversation to resume; starting a fresh one from the handoff.${NC:-}\n" "$target"
            mode=fresh
        fi
    else
        mode=fresh
    fi
    _cs_switch_next_model="$model"
    _cs_switch_next_effort="$effort"
    _cs_switch_next_approval="$approval"
    _cs_switch_next="$target"
    _cs_switch_next_mode="$mode"
    _cs_switch_prev="$engine"
    _cs_switch_handoff="$handoff"
    # Keep an encrypted session's vault mounted across the re-exec: the pid
    # stays a listed holder, so the relaunch's pre-open joins the mounted vault
    # instead of asking for the password again.
    _cs_switch_vault_meta="${CS_OPENED_VAULT_META:-}"
    CS_OPENED_VAULT_META=""
    return 0
}

# Taken by main as a launch begins, before anything is exported or changed:
# a relaunch starts from this environment, umask and directory, not from the
# finished run's (its CS_RUN_*, session context, the Claude launch's EDITOR
# shim, Codex's umask 077).
_switch_snapshot() {
    local var
    _cs_switch_env=()
    _cs_switch_env_names=$'\n'
    for var in $(compgen -e); do
        _cs_switch_env+=("$var=${!var-}")
        _cs_switch_env_names="$_cs_switch_env_names$var"$'\n'
    done
    _cs_switch_umask=$(umask)
    _cs_switch_pwd="$PWD"
    case "$0" in
        /*) _cs_switch_self="$0" ;;
        */*) _cs_switch_self="$PWD/$0" ;;
        *) _cs_switch_self=$(command -v "$0" 2>/dev/null) || _cs_switch_self="" ;;
    esac
}

# Called by main after cs_launch_session returns. Without a settled switch it
# returns at once; otherwise it replaces this process with `cs` for the
# target, so the relaunch runs the target's own open steps (dependencies,
# migration or the worktree path, the adapter's launch) under a new run.
_switch_relaunch() {  # session_name
    [ -n "${_cs_switch_next:-}" ] || return 0
    # Putting the environment back exports every snapshot entry, and a user
    # variable named like a local here (a "target" or "name" in their shell)
    # would overwrite it. So the exec's argv, umask and directory are all
    # settled first, in _cs_sw_ locals.
    local _cs_sw_name="$1" _cs_sw_target="$_cs_switch_next" _cs_sw_from="${_cs_switch_prev:-}"
    local _cs_sw_umask="${_cs_switch_umask:-022}" _cs_sw_pwd="${_cs_switch_pwd:-/}"
    local _cs_sw_var _cs_sw_entry _cs_sw_rc=0
    local -a _cs_sw_argv
    if [ -n "${_cs_switch_self:-}" ] && [ -f "$_cs_switch_self" ] && [ -n "${BASH:-}" ]; then
        _cs_sw_argv=("$BASH" "$_cs_switch_self" "$_cs_sw_name" --engine "$_cs_sw_target")
        if [ "${_cs_switch_next_mode:-fresh}" = resume ]; then
            _cs_sw_argv+=(--resume --switched-from "$_cs_sw_from")
            printf "${DIM:-}Switching %s to %s: resuming its last conversation with %s.${NC:-}\n" "$_cs_sw_name" "$_cs_sw_target" "${_cs_switch_handoff:-the handoff}"
        else
            _cs_sw_argv+=(--from-handoff --switched-from "$_cs_sw_from")
            printf "${DIM:-}Switching %s to %s: a fresh conversation from %s.${NC:-}\n" "$_cs_sw_name" "$_cs_sw_target" "${_cs_switch_handoff:-the handoff}"
        fi
        [ -z "${_cs_switch_next_model:-}" ] || _cs_sw_argv+=(--model "$_cs_switch_next_model")
        [ -z "${_cs_switch_next_effort:-}" ] || _cs_sw_argv+=(--effort "$_cs_switch_next_effort")
        case "${_cs_switch_next_approval:-}" in
            auto) _cs_sw_argv+=(--approve-for-me) ;;
            native) _cs_sw_argv+=(--native-approval) ;;
        esac
        for _cs_sw_var in $(compgen -e); do
            case "${_cs_switch_env_names:-}" in
                *$'\n'"$_cs_sw_var"$'\n'*) ;;
                *) unset "$_cs_sw_var" 2>/dev/null || true ;;
            esac
        done
        for _cs_sw_entry in ${_cs_switch_env[@]+"${_cs_switch_env[@]}"}; do
            # shellcheck disable=SC2163  # each entry is NAME=value, exported as it is
            export "$_cs_sw_entry" 2>/dev/null || true
        done
        # Even when the shell that started this launch carried them (cs run
        # from inside another session), they name a run that is not this one.
        unset CS_RUN_ID CS_RUN_ENGINE CS_RUN_APPROVAL CS_RUN_OWNER_PID CS_LEAD_PID CS_FRESH_REBIND \
            CS_CLAUDE_SESSION_ID 2>/dev/null || true
        umask "$_cs_sw_umask" 2>/dev/null || true
        cd -- "$_cs_sw_pwd" 2>/dev/null || cd / 2>/dev/null || true
        shopt -s execfail
        exec "${_cs_sw_argv[@]}" || _cs_sw_rc=$?
    fi
    # Only a failed exec gets here: give the vault back and say how to reopen.
    CS_OPENED_VAULT_META="${_cs_switch_vault_meta:-}"
    if declare -F _detach_opened_vault >/dev/null; then _detach_opened_vault || true; fi
    printf 'Could not relaunch cs for %s (status %s); the handoff %s stays armed. Reopen with either:\n' \
        "$_cs_sw_target" "${_cs_sw_rc:-1}" "${_cs_switch_handoff:-}" >&2
    _switch_reopen_hint "$_cs_sw_name" "$_cs_sw_target" "$_cs_sw_from" >&2
    return 1
}

# One notice for a switch relaunch that did not reach its CLI, from whichever
# path saw it first: the run's settle, or the guard below when an open step
# ended cs before the run began.
_switch_failed_notice() {  # session_name, target, previous_engine, handoff
    [ -z "${_cs_switch_reported:-}" ] || return 0
    _cs_switch_reported=1
    printf 'The switch to %s did not start; the handoff %s stays armed. Reopen with either:\n' "$2" "$4" >&2
    _switch_reopen_hint "$1" "$2" "$3" >&2
}

# A switch relaunch whose CLI exited with an error. The handoff it came to
# carry (taken as the run started) is still unconsumed when the CLI never
# reached it: Claude's fresh path leaves it to SessionStart. The resume path
# and Codex's r path spend it before the CLI starts, so it is put back while
# nothing shows the conversation ran: no session start logged since, no turn
# in a Codex thread's history since, and no newer handoff armed by a rotation
# inside it. A conversation that ran keeps what it took, and this says nothing.
_switch_relaunch_failed() {  # session_name, session_dir, engine
    local name="$1" dir="$2" engine="$3" handoff consumer=""
    # Unset when the run ended before its launch, which then spent nothing.
    handoff=${_cs_switch_carry-$(_rotation_armed_handoff "$dir")}
    # Antigravity persists intent before receiving the prompt. Missing hook
    # evidence is ambiguous: never put a consumed handoff back or suggest replay.
    if [ "$engine" = antigravity ]; then
        if _launch_handoff_needs_recovery "$dir" antigravity \
            || _handoff_is_unconsumed "$(cs_handoff_dir "$dir/.cs")/$handoff"; then
            printf 'The switch to Antigravity needs recovery. Reopen with: cs %s --engine antigravity --resume. Inspect native agy history if no consumer was recorded; do not replay with --from-handoff.\n' "$name" >&2
        fi
        return 0
    fi
    [ "${_cs_switch_spent:-}" != "$handoff" ] || consumer="${_cs_switch_spent_by:-}"
    cs_run_with_lease "$dir/.cs" _restore_launch_handoff "$dir" "$handoff" \
        "$consumer" "${_cs_switch_starts:-}" "${_cs_switch_ran:-}" || return 0
    _switch_failed_notice "$name" "$engine" "$_cs_switched_from" "$handoff"
}

# Shared by engine switches and direct Codex rotation launches. Return success
# only when the handoff is ready to retry. The caller holds the run lease.
# ran: set when the consumer's own history shows it ran (Codex's thread).
_restore_launch_handoff() {  # session_dir, handoff, consumer_id, starts_before_launch, [ran]
    local dir="$1" handoff="$2" consumer="$3" starts="$4" ran="${5:-}" handoffs private armed
    [ -n "$handoff" ] || return 1
    handoffs=$(cs_handoff_dir "$dir/.cs") || return 1
    private=$(cs_private_dir "$dir/.cs") || return 1
    armed=$(_rotation_marker_basename "$dir")
    [ -z "$armed" ] || [ "$armed" = "$handoff" ] || return 1
    if ! _handoff_is_unconsumed "$handoffs/$handoff"; then
        [ -z "$ran" ] || return 1
        [ "$(_switch_logged_starts "$dir")" = "$starts" ] || return 1
        _switch_unspend_handoff "$handoffs/$handoff" "$consumer" || return 1
    fi
    if [ "$armed" != "$handoff" ]; then
        cs_write_atomic "$private/pending-handoff" printf '%s\n' "$handoff" || return 1
    fi
    return 0
}

# Where a launch spends the handoff before its CLI starts (the resume path
# below, Codex's r path): what a switch relaunch's settle needs to put it back
# if the CLI never takes it up. A failed Codex launch then sets _cs_switch_ran
# from its thread's history.
_switch_note_spent() {  # session_dir, handoff, consumer_id
    _cs_switch_spent="$2"
    _cs_switch_spent_by="$3"
    _cs_switch_starts=$(_switch_logged_starts "$1")
    _cs_switch_ran=""
}

# How many conversation starts this checkout's session logs hold: both
# engines' start hooks log to the private dir, and .cs/local still counts for a
# log an older Codex run left there. A count that grew while the CLI ran means
# it reached its conversation; one that did not proves nothing alone, since a
# hook can be filtered by a matcher or left untrusted.
_switch_logged_starts() {  # session_dir
    local private total more
    total=$(grep -c 'Session started' "$1/.cs/local/session.log" 2>/dev/null) || total=0
    if private=$(cs_private_dir "$1/.cs") && [ "$private" != "$1/.cs/local" ]; then
        more=$(grep -c 'Session started' "$private/session.log" 2>/dev/null) || more=0
        total=$((total + more))
    fi
    printf '%s\n' "$total"
}

# Undoes a launch's spend: the frontmatter says unconsumed again and drops its
# consumed_by line. Only while that line still names the given consumer.
_switch_unspend_handoff() {  # handoff_file, consumer
    [ -n "$2" ] || return 1
    awk -v by="$2" '
        NR == 1 { if ($0 != "---") exit 1; next }
        $0 == "---" { closed = 1; exit }
        $0 == "status: consumed" { spent = 1 }
        $0 == "consumed_by: " by { named = 1 }
        END { exit !(closed && spent && named) }
    ' "$1" 2>/dev/null || return 1
    cs_write_atomic "$1" awk -v by="$2" '
        NR == 1 { front = 1; print; next }
        front && $0 == "---" { front = 0 }
        front && $0 == "status: consumed" { print "status: unconsumed"; next }
        front && $0 == "consumed_by: " by { next }
        { print }
    ' "$1" 2>/dev/null
}

# The "(from another checkout)" label the resume menu shows before r, for a
# --from-handoff that takes the scan's pick instead of the armed handoff: the
# newest unconsumed file can be another checkout's live rotation. The caller
# prints it with %b.
_switch_handoff_origin() {  # handoff_file, session_dir
    [ "$(basename "$1")" != "$(_rotation_marker_basename "$2")" ] || return 0
    _handoff_is_local "$1" "$2" && return 0
    printf ' %s(from another checkout)%s' "${DIM:-}" "${NC:-}"
}

# Called by main once its flags are read. A switch relaunch runs the target's
# open steps before its run, and any of them can end cs through error() (a
# pre-open hook that refuses, a migration, the lock): the handoff is still
# armed then, so an exit trap names the ways back. cs_launch_session saves and
# restores the trap around the run. An encrypted session's pre-open replaces
# it, which is why _switch_settle asks whether the session would reopen before
# it relaunches.
_switch_guard_relaunch() {  # session_name, target_engine
    [ -n "${_cs_switched_from:-}" ] || return 0
    _cs_switch_guard_name="$1"
    _cs_switch_guard_engine="$2"
    _cs_switch_guard_from="$_cs_switched_from"
    trap '_switch_guard_exit $?' EXIT
}

_switch_guard_exit() {  # exit_status
    local handoff
    [ "$1" -ne 0 ] || return 0
    handoff=$(_rotation_armed_handoff "$SESSIONS_ROOT/$_cs_switch_guard_name" 2>/dev/null) || handoff=""
    [ -n "$handoff" ] || return 0
    _switch_failed_notice "$_cs_switch_guard_name" "$_cs_switch_guard_engine" "$_cs_switch_guard_from" "$handoff"
}

# Refusal for --from-handoff with nothing to start from, shared by both
# adapters' launches.
_switch_no_handoff_message() {  # session_name
    printf 'No rotation handoff is pending in %s. Start a fresh conversation with: cs %s --fresh\n' "$1" "$1"
}

# A --resume relaunch: the resumed conversation gets the armed handoff as its
# first message. SessionStart consumes a handoff only on a fresh conversation,
# so the launch spends it here, just before the CLI starts, naming the resumed
# conversation as its consumer; the marker goes too, so a later /clear in that
# conversation cannot rotate into it again. An encrypted session's handoff name
# is its topic and stays out of argv: the message points at consumed_by instead.
# The prompt lands in the caller's variable named by the third argument.
_switch_resume_handoff() {  # session_dir, consumer_id, variable
    local dir="$1" consumer="$2" handoff handoffs private from prompt refusal="" marker
    handoff=$(_rotation_armed_handoff "$dir")
    if [ -z "$handoff" ]; then
        printf "${DIM:-}No armed handoff to carry into the resumed conversation; resuming without it.${NC:-}\n"
        return 0
    fi
    handoffs=$(cs_handoff_dir "$dir/.cs") || return 0
    private=$(cs_private_dir "$dir/.cs") || return 0
    marker=".cs/${private#"$dir/.cs/"}/pending-handoff"
    _switch_note_spent "$dir" "$handoff" "$consumer"
    # A refused flip keeps the marker for the next start or /clear to retry
    # (_handoff_spend); the resume still carries the handoff, and the
    # terminal and the first message name the refusal.
    refusal=$(_handoff_spend "$handoffs/$handoff" "$private/pending-handoff" "$consumer") || true
    from="${_cs_switched_from:-another engine}"
    if [ "$handoffs" = "$dir/.cs/handoffs" ]; then
        prompt="This conversation resumes after the session ran under $from. Read .cs/handoffs/$handoff first: it carries the work done since you last ran here. Then continue from its next step."
        [ -z "$refusal" ] || prompt="$prompt $(_handoff_refusal_warning ".cs/handoffs/$handoff" "$refusal" "$marker")"
    elif [ -z "$refusal" ]; then
        prompt="This conversation resumes after the session ran under $from. Read the handoff in .cs/private/handoffs/ whose frontmatter says consumed_by: $consumer first: it carries the work done since you last ran here. Then continue from its next step."
    else
        # No consumed_by line was written to point at, and the refusal names
        # the file: the marker stands in, and the reason stays on the terminal.
        prompt="This conversation resumes after the session ran under $from. Read the handoff $marker names, in .cs/private/handoffs/, first: it carries the work done since you last ran here. Then continue from its next step."
        prompt="$prompt $(_handoff_refusal_warning "the handoff $marker names" "cs printed the reason in the terminal" "$marker")"
    fi
    printf "${DIM:-}Continuing from handoff:${NC:-} %s\n" "$handoff"
    [ -z "$refusal" ] || _handoff_refusal_notice ".cs/${handoffs#"$dir/.cs/"}/$handoff" "$refusal" "$marker"
    printf -v "$3" '%s' "$prompt"
}
