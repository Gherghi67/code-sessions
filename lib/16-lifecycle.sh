# ABOUTME: Shared run orchestration and native-child supervision for every adapter.
# ABOUTME: One launcher owns a token-qualified lease through prepare, run, and cleanup.

# Whether a process is running: a zombie, which kill -0 still finds until its
# parent reaps it, is not. Without ps it counts as gone.
_cs_run_pid_running() {  # pid
    local state
    state=$(ps -o stat= -p "$1" 2>/dev/null | tr -d ' ') || return 1
    case "$state" in '' | Z*) return 1 ;; esac
}

# End a helper an adapter runs beside the native CLI (Codex's automatic /clear
# watcher), and leave its private directory for the adapter to read. The
# helper ends its own children on TERM: keys a child types after the CLI is
# gone would land in the shell. A helper waits for the launcher to end, so the
# launcher must end it before any wait of its own can block on it, and a
# helper that cannot take TERM (cs started with TERM ignored, which no trap
# can undo) gets KILL after 2 s, as the child reap below does.
_cs_run_end_helper() {
    [ -n "${_cs_run_helper_pid:-}" ] || return 0
    kill -TERM "$_cs_run_helper_pid" 2>/dev/null || true
    local deadline=$((SECONDS + 2))
    while _cs_run_pid_running "$_cs_run_helper_pid" && [ "$SECONDS" -lt "$deadline" ]; do
        sleep 0.1
    done
    kill -KILL "$_cs_run_helper_pid" 2>/dev/null || true
    wait "$_cs_run_helper_pid" 2>/dev/null || true
    _cs_run_helper_pid=""
}

# Stop the helper, then remove the private directory it worked from.
_cs_run_stop_helper() {
    _cs_run_end_helper
    if [ -n "${_cs_run_helper_dir:-}" ]; then
        rm -rf "$_cs_run_helper_dir" 2>/dev/null || true
        _cs_run_helper_dir=""
    fi
}

# A feature whose retire /finish staged in its base (lib/30-worktree.sh): the
# base's Stop hook runs the stage once the feature's lock is gone, and a base
# idle at its prompt has no Stop coming, so the end of the feature's run tells
# it by mail, which wakes an idle lead (stop-blocks.sh, the mail wake).
# Upstream mails from SessionEnd after removing the lock there; here the lease
# outlives that hook, so the mail goes once the lease is released, from
# whichever engine ran the feature. A switch relaunch takes the lease again at
# once and mails at its own end; a lock still live is a run that took over.
# The send runs in a subshell: its refusals exit.
_cs_run_mail_staged_base() {
    local base task stage_dir
    [ -z "${_cs_switch_next:-}" ] || return 0
    [ -z "$(live_lock_pid "$_cs_run_meta")" ] || return 0
    base=$(_read_local_state "$_cs_run_meta/local/state" cs_base)
    [ -n "$base" ] || return 0
    case "${_cs_run_name:-}" in
        "$base@"?*) task="${_cs_run_name#"$base@"}" ;;
        *) return 0 ;;
    esac
    stage_dir=$(cs_retire_cache_dir retire-staged "$SESSIONS_ROOT/$base") || return 0
    _retire_stage_pending "$stage_dir" "$task" || return 0
    ( CS_SESSION_NAME="$_cs_run_name" CLAUDE_SESSION_NAME="$_cs_run_name" _mail_send "$base" -k notify \
        "Feature $task closed; the retire /finish staged for it runs when your current turn ends." ) \
        </dev/null >/dev/null 2>&1
}

# The exporter can leave a partial file inside the preview directory. Remove
# only the directory this run made and its separately staged vault payload.
_cs_run_cleanup_carry() {
    if [ -n "${_cs_run_carry_preview_dir:-}" ] && [ -n "${_cs_run_carry_preview_id:-}" ] \
        && [ ! -L "$_cs_run_carry_preview_dir" ] \
        && [ "$(cs_dir_identity "$_cs_run_carry_preview_dir")" = "$_cs_run_carry_preview_id" ]; then
        rm -rf -- "$_cs_run_carry_preview_dir" 2>/dev/null || true
    fi
    _cs_run_carry_preview_dir=""
}

_cs_run_cleanup() {
    [ "${_cs_run_active:-0}" = 1 ] || return 0
    _cs_run_stop_helper
    # An unattended run's open that stopped before claude started parks the
    # run, or sets its seed aside and mails the spawner, and prints the
    # refusal it deferred (lib/52-unattended.sh). It runs before the seed is
    # put back, since setting the seed aside takes the claim.
    if declare -F _unattended_refused_start >/dev/null; then _unattended_refused_start || true; fi
    if declare -F _spawn_put_back_claim >/dev/null; then _spawn_put_back_claim || true; fi
    # A signal can arrive while a child runs. Reap it before releasing the lease.
    if [ -n "${_cs_run_child_pid:-}" ]; then
        kill -TERM "$_cs_run_child_pid" 2>/dev/null || true
        local deadline=$((SECONDS + 5))
        while kill -0 "$_cs_run_child_pid" 2>/dev/null && [ "$SECONDS" -lt "$deadline" ]; do
            sleep 0.1
        done
        kill -KILL "$_cs_run_child_pid" 2>/dev/null || true
        wait "$_cs_run_child_pid" 2>/dev/null || true
        _cs_run_child_pid=""
    fi
    _cs_run_cleanup_carry
    [ -z "${_cs_run_gate:-}" ] || rm -f "$_cs_run_gate" 2>/dev/null || true
    release_session_lock "$_cs_run_meta" || true
    _cs_run_mail_staged_base || true
    # An encrypted session's vault, mounted by this open's pre-open hook, is
    # detached when the last process holding it ends: here too, so a signal
    # or an error mid-launch does not leave it mounted.
    if declare -F _detach_opened_vault >/dev/null; then _detach_opened_vault || true; fi
    if declare -F reset_tab_title >/dev/null; then reset_tab_title || true; fi
    _cs_run_active=0
}

_cs_run_signal() {  # exit_status
    trap '' INT TERM
    _cs_run_interrupted=1
    _cs_run_cleanup
    exit "$1"
}

# Keep the native runtime directly below the launcher for Claude's lead-parent
# checks. Explicit stdin preserves terminal access for an asynchronous command
# in a noninteractive Bash shell. All launch paths, fresh and resume, use this.
_cs_run_record_child() {  # meta_dir, pid
    local meta="$1" pid="$2" tmp signature=""
    signature=$(LC_ALL=C "${CS_PS_BIN:-ps}" -o lstart= -p "$pid" 2>/dev/null | sed 's/^[[:space:]]*//') || signature=""
    tmp=$(mktemp "$meta/local/.run-child.XXXXXX") || return 1
    if ! jq --argjson pid "$pid" --arg started "$signature" \
        '.native_pid = $pid | .native_started = $started | del(.native_exit)' "$meta/local/run-lease.json" > "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    mv "$tmp" "$meta/local/run-lease.json" || { rm -f "$tmp"; return 1; }
}

_cs_run_record_native_exit() {  # meta_dir, exit_status
    local lease="$1/local/run-lease.json"
    [ -f "$lease" ] && [ ! -L "$lease" ] || return 1
    cs_write_atomic "$lease" jq --argjson status "$2" '.native_exit = $status' "$lease"
}

_cs_run_publish_child() {  # helper_dir, pid
    local tmp
    tmp=$(mktemp "$1/.native.XXXXXX" 2>/dev/null) || return 1
    if ! { printf '%s\n' "$2" > "$tmp" && mv "$tmp" "$1/native.pid"; } 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null
        return 1
    fi
}

cs_run_child() {  # executable, arguments...
    local status=0
    _cs_run_gate=$(mktemp "$_cs_run_meta/local/.run-start.XXXXXX") || return 1
    # The child cannot enter the runtime until its PID is durably registered.
    # If the launcher dies before registration, the waiting child exits itself.
    # After registration, a surviving child keeps the lease live on recovery.
    "${BASH:-/bin/bash}" -c '
        gate=$1; shift
        trap "rm -f \"\$gate\"" EXIT
        while [ "$(cat "$gate" 2>/dev/null)" != run ]; do
            kill -0 "$CS_RUN_OWNER_PID" 2>/dev/null || exit 1
            sleep 0.02
        done
        rm -f "$gate"
        kill -0 "$CS_RUN_OWNER_PID" 2>/dev/null || exit 1
        jq -e --arg id "$CS_RUN_ID" ".run_id == \$id" "$CS_SESSION_META_DIR/local/run-lease.json" >/dev/null 2>&1 || exit 1
        exec "$@"
    ' cs-child "$_cs_run_gate" "$@" <&0 &
    _cs_run_child_pid=$!
    if ! cs_run_with_lease "$_cs_run_meta" _cs_run_record_child "$_cs_run_meta" "$_cs_run_child_pid"; then
        kill -TERM "$_cs_run_child_pid" 2>/dev/null || true
        wait "$_cs_run_child_pid" 2>/dev/null || true
        _cs_run_child_pid=""
        rm -f "$_cs_run_gate"
        _cs_run_gate=""
        return 1
    fi
    # The helper's directory, when an adapter runs one, learns the CLI's pid
    # here: the helper must stop once the CLI is gone, and run-lease.json,
    # which records it too, lies in the session, where the agent can write.
    if [ -n "${_cs_run_helper_dir:-}" ]; then
        _cs_run_publish_child "$_cs_run_helper_dir" "$_cs_run_child_pid" || true
    fi
    # The start goes to the child now: from here the end of the open is not
    # an unattended run's refused start (lib/52-unattended.sh).
    if declare -F _unattended_start_handed_over >/dev/null; then _unattended_start_handed_over; fi
    printf 'run\n' > "$_cs_run_gate"
    wait "$_cs_run_child_pid" || status=$?
    _cs_run_native_status="$status"
    _cs_run_child_pid=""
    if [ "${CS_RUN_ENGINE:-}" = antigravity ]; then
        # Cleanup can itself be interrupted. Preserve the observed status
        # while this launcher still owns the lease.
        cs_run_with_lease "$_cs_run_meta" _cs_run_record_native_exit "$_cs_run_meta" "$status" \
            || warn 'Could not record the Antigravity exit status for crash recovery.'
    fi
    rm -f "$_cs_run_gate"
    _cs_run_gate=""
    return "$status"
}

_cs_run_unarchive() {  # meta_dir, name
    if [ -f "$1/archived" ]; then
        rm -f "$1/archived" || return 1
        printf '%s\n' removed
    fi
}

# Internal compatibility alias for adapters adopting the orchestration API.
cs_run_native() { cs_run_child "$@"; }

cs_launch_session() {  # engine, name, directory, is_new, force, merge, intent, remote, explicit_engine
    local engine="$1" name="$2" directory="$3" is_new="$4" force="${5:-}"
    local merge="${6:-}" intent="${7:-auto}" remote_mode="${8:-}" status=0
    local explicit_engine="${9:-}"
    local _spawn_token="${CS_SPAWN_TOKEN:-}"
    unset CS_SPAWN_TOKEN
    [ -z "$remote_mode" ] || [ "$engine" = claude ] || { printf 'Error: --remote requires --engine claude\n' >&2; return 1; }
    local _cs_run_meta="$directory/.cs" _cs_run_active=0 _cs_run_child_pid="" _cs_run_gate="" _cs_run_helper_pid=""
    local _cs_run_helper_dir="" _cs_run_name="$name"
    local _cs_run_interrupted="" _cs_run_native_status=""
    local _cs_run_skip_engine_record=""
    local _cs_run_carry_preview_dir="" _cs_run_carry_preview_id=""
    local saved_exit saved_int saved_term
    local CS_RUN_ID CS_RUN_ENGINE="$engine" CS_RUN_OWNER_PID="$$" CS_LEAD_PID="$$"
    CS_RUN_ID=$(_alloc_uuid) || return 1
    export CS_RUN_ID CS_RUN_ENGINE CS_RUN_OWNER_PID CS_LEAD_PID
    unset CS_COLLISION_FORCE
    [ -d "$directory" ] || { printf 'Error: Session directory does not exist: %s\n' "$directory" >&2; return 1; }
    # handoff: --from-handoff, the resume prompt's r answer taken unasked.
    case "$intent" in auto|resume|fresh|handoff) ;; *) printf 'Error: Unknown launch intent: %s\n' "$intent" >&2; return 2 ;; esac
    local resume=""
    [ "$intent" != resume ] || resume=true
    acquire_session_lock "$_cs_run_meta" "$force" "$name" "${remote_mode:+remote}" "$resume" "$explicit_engine" || return $?
    _cs_run_active=1
    saved_exit=$(trap -p EXIT); saved_int=$(trap -p INT); saved_term=$(trap -p TERM)
    trap '_cs_run_cleanup' EXIT
    trap '_cs_run_signal 130' INT
    trap '_cs_run_signal 143' TERM
    cs_export_session_context "$name" "$directory" || status=$?
    unset CS_FRESH_REBIND CS_CLAUDE_SESSION_ID
    if [ "$status" -eq 0 ]; then
        local unarchived=""
        unarchived=$(cs_run_with_lease "$_cs_run_meta" _cs_run_unarchive "$_cs_run_meta" "$name") || status=$?
        if [ "$status" -eq 0 ] && [ "$unarchived" = removed ]; then
            if declare -F notice >/dev/null; then
                notice .cs/archived "removed, so the session is active again"
            else
                printf 'Unarchived: %s\n' "$name"
            fi
        fi
    fi
    # cs -switch (lib/78-switch.sh): a pending switch found as a run starts is
    # an earlier run's leftover; the one this run arms is settled at its end,
    # while the lease is held and an encrypted session's vault is mounted.
    if [ "$status" -eq 0 ] && declare -F _switch_run_start >/dev/null; then
        _switch_run_start "$directory" || true
    fi
    if [ "$status" -eq 0 ]; then
        cs_engine_call "$engine" launch "$name" "$directory" "$is_new" "$force" "$merge" "$intent" "$remote_mode" || status=$?
    fi
    if [ "$status" -eq 0 ] && [ -z "$_cs_run_skip_engine_record" ]; then
        cs_run_with_lease "$_cs_run_meta" _cs_set_local_state_unlocked "$_cs_run_meta/local/state" engine "$engine" || status=$?
    fi
    if declare -F _switch_settle >/dev/null; then
        _switch_settle "$name" "$directory" "$engine" "$status" || true
    fi
    _cs_run_cleanup
    trap - EXIT INT TERM
    [ -z "$saved_exit" ] || eval "$saved_exit"
    [ -z "$saved_int" ] || eval "$saved_int"
    [ -z "$saved_term" ] || eval "$saved_term"
    return "$status"
}
