#!/usr/bin/env bash
# ABOUTME: Exercises Codex thread binding, refresh, launch, and shared lock cleanup.
# ABOUTME: Uses isolated fake executables so no real Codex thread is created.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"
source "$SCRIPT_DIR/../lib/01-manifests.sh"
source "$SCRIPT_DIR/../lib/02-shared.sh"
source "$SCRIPT_DIR/../lib/05-term.sh"
source "$SCRIPT_DIR/../lib/15-lock.sh"
source "$SCRIPT_DIR/../lib/16-lifecycle.sh"
source "$SCRIPT_DIR/../lib/24-engine-adapters.sh"
source "$SCRIPT_DIR/../lib/25-deps.sh"
source "$SCRIPT_DIR/../lib/30-worktree.sh"
source "$SCRIPT_DIR/../lib/36-context.sh"
source "$SCRIPT_DIR/../lib/40-state.sh"
source "$SCRIPT_DIR/../lib/41-bindings.sh"
source "$SCRIPT_DIR/../lib/52-spawn.sh"
source "$SCRIPT_DIR/../lib/55-queue.sh"
source "$SCRIPT_DIR/../lib/75-launch.sh"
source "$SCRIPT_DIR/../lib/76-codex.sh"
source "$SCRIPT_DIR/../lib/76-codex-vault.sh"
source "$SCRIPT_DIR/../lib/77-codex-hooks.sh"
source "$SCRIPT_DIR/../lib/77-codex-queue.sh"
source "$SCRIPT_DIR/../lib/78-switch.sh"

_set_local_state() {  # state key value
    printf '%s: %s\n' "$2" "$3" >> "$1"
}
cs_interactive() { return 1; }
# The launch prompt's palette; empty keeps escape codes out of asserted output.
DIM='' NC='' BOLD='' WHITE='' GREEN='' GOLD='' COMMENT='' ORANGE=''
warn() { printf 'Warning: %s\n' "$1" >&2; }
notice() { :; }
cs_actor_slug() { printf '%s\n' "${CS_ACTOR:-test-actor}"; }

setup() {
    TEST_TMPDIR="$(mktemp -d)"
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME"
    export CS_TEST_SESSION_DIR="$TEST_TMPDIR/session with spaces"
    mkdir -p "$CS_TEST_SESSION_DIR/.cs/local"
    export CS_CODEX_LOG="$TEST_TMPDIR/codex-args"
    export CS_CODEX_ENV="$TEST_TMPDIR/codex-env"
    export CS_HELPER_ARGS="$TEST_TMPDIR/helper-args"
    export CS_HELPER_COUNT="$TEST_TMPDIR/helper-count"
    export CS_THREAD_ID=12345678-1234-1234-1234-123456789abc
    export CS_HELPER_EXIT=0 CS_CODEX_EXIT=0
    export CS_CODEX_HELP='--approve-for-me' CS_CODEX_HELP_EXIT=0
    export CS_CODEX_VERSION=0.167.0-alpha.3.2
    unset CS_LAUNCH_APPROVAL CS_LAUNCH_MODEL CS_LAUNCH_EFFORT
    export CS_CODEX_START=0 CS_CODEX_NEW_HANDOFF=""
    export CS_CODEX_TURN=0 CS_CODEX_TURNS="$TEST_TMPDIR/codex-turns"
    export CS_HELPER_TURN_CALLS="$TEST_TMPDIR/helper-turn-calls" CS_HELPER_TURN_FAIL_FROM=0 CS_HELPER_TURN_FAIL_ONCE=0
    export CS_HELPER_PROJECT_CONFIG='{}' CS_HELPER_PROJECT_EXIT=0
    export CS_HELPER_VAULT_CHECK='{"sandbox_mode":null,"default_permissions":null,"sandbox_workspace_write":{},"profile_defined":false,"untrusted":[]}'
    export CS_HELPER_VAULT_EXIT=0 CS_HELPER_VAULT_CALLS="$TEST_TMPDIR/helper-vault-calls"
    export CS_HELPER_HAS_THREAD_EXIT=0 CS_HELPER_HAS_THREAD_HOME=""
    # The helper's file-only verbs run for real: no Codex is involved.
    export CS_REAL_THREAD_BIN="$SCRIPT_DIR/../bin/cs-codex-thread"
    export CODEX_BIN="$TEST_TMPDIR/codex with spaces"
    export CS_CODEX_THREAD_BIN="$TEST_TMPDIR/cs-codex-thread"
    export CS_BIN="$SCRIPT_DIR/../bin/cs"
    cat > "$CODEX_BIN" <<'CODEX'
#!/usr/bin/env bash
if [ "${1:-}" = --help ]; then
    printf '      %s\n' "$CS_CODEX_HELP"
    exit "$CS_CODEX_HELP_EXIT"
fi
if [ "${1:-}" = --version ]; then
    printf 'codex-cli %s\n' "$CS_CODEX_VERSION"
    exit 0
fi
printf '%s\n' "$@" > "$CS_CODEX_LOG"
env | grep -E '^(CODEX_HOME=|CS_CODEX_SHARED_HOME=|CS_SESSION_|CS_RUN_APPROVAL=|CS_CODEX_ROTATION_FIXED=|CS_ACTOR=|CLAUDE_SESSION_|CLAUDE_CODE_SESSION_ID=|CS_CLAUDE_SESSION_ID=|CS_LEAD_PID=|CLAUDE_PID=)' > "$CS_CODEX_ENV" || true
if [ "$CS_CODEX_START" = 1 ]; then
    printf '{"session_id":"%s","source":"resume"}' "$CS_THREAD_ID" | "$CS_BIN" -codex-hook session-start
fi
if [ "$CS_CODEX_TURN" = 1 ]; then
    # A turn begins as Codex runs one: into the thread's history, then the
    # SessionStart handlers of each group whose matcher takes the source.
    printf 'turn-%s-%s\n' "$$" "$RANDOM" >> "$CS_CODEX_TURNS"
    jq -r '.hooks.SessionStart[]?
        | select((.matcher // "") as $m | $m == "" or $m == "*" or ("resume" | test("^(?:" + $m + ")$")))
        | .hooks[].command' "$CODEX_HOME/hooks.json" 2>/dev/null \
        | while IFS= read -r command; do
            printf '{"session_id":"%s","source":"resume"}' "$CS_THREAD_ID" | bash -c "$command" >/dev/null 2>&1
        done
fi
if [ -n "$CS_CODEX_NEW_HANDOFF" ]; then
    printf -- '---\nstatus: unconsumed\n---\n' > "$CS_SESSION_DIR/.cs/handoffs/$CS_CODEX_NEW_HANDOFF"
    printf '%s\n' "$CS_CODEX_NEW_HANDOFF" > "$CS_SESSION_DIR/.cs/local/pending-handoff"
fi
exit "$CS_CODEX_EXIT"
CODEX
    cat > "$CS_CODEX_THREAD_BIN" <<'HELPER'
#!/usr/bin/env bash
case " $* " in
    *' --latest-turn '*)
        printf '%s\n' "$*" >> "$CS_HELPER_TURN_CALLS"
        if [ "$CS_HELPER_TURN_FAIL_ONCE" = 1 ] && [ "$(wc -l < "$CS_HELPER_TURN_CALLS")" -eq 1 ]; then
            exit 1
        fi
        # From the CS_HELPER_TURN_FAIL_FROM-th read on, the history cannot be read.
        [ "$CS_HELPER_TURN_FAIL_FROM" -eq 0 ] \
            || [ "$(wc -l < "$CS_HELPER_TURN_CALLS")" -lt "$CS_HELPER_TURN_FAIL_FROM" ] || exit 1
        tail -n 1 "$CS_CODEX_TURNS" 2>/dev/null
        exit 0
        ;;
    *' --project-config '*)
        [ "$CS_HELPER_PROJECT_EXIT" -eq 0 ] || exit "$CS_HELPER_PROJECT_EXIT"
        printf '%s\n' "$CS_HELPER_PROJECT_CONFIG"
        exit 0
        ;;
    *' --vault-check '*)
        printf 'CODEX_HOME=%s %s\n' "${CODEX_HOME:-}" "$*" >> "$CS_HELPER_VAULT_CALLS"
        [ "$CS_HELPER_VAULT_EXIT" -eq 0 ] || exit "$CS_HELPER_VAULT_EXIT"
        printf '%s\n' "$CS_HELPER_VAULT_CHECK"
        exit 0
        ;;
    *' --has-thread '*)
        # A probe that fails, everywhere or only under CS_HELPER_HAS_THREAD_HOME.
        if [ "${CS_HELPER_HAS_THREAD_EXIT:-0}" -ne 0 ] \
            && { [ -z "${CS_HELPER_HAS_THREAD_HOME:-}" ] || [ "${CODEX_HOME:-}" = "$CS_HELPER_HAS_THREAD_HOME" ]; }; then
            echo 'simulated has-thread failure' >&2
            exit "$CS_HELPER_HAS_THREAD_EXIT"
        fi
        exec python3 -I "$CS_REAL_THREAD_BIN" "$@"
        ;;
    *' --seed-config '*)
        exec python3 -I "$CS_REAL_THREAD_BIN" "$@"
        ;;
esac
printf '%s\n' "$@" > "$CS_HELPER_ARGS"
printf 'called\n' >> "$CS_HELPER_COUNT"
[ "$CS_HELPER_EXIT" -eq 0 ] || { echo 'simulated app-server failure' >&2; exit "$CS_HELPER_EXIT"; }
printf '%s\n' "$CS_THREAD_ID"
HELPER
    chmod +x "$CODEX_BIN" "$CS_CODEX_THREAD_BIN"
    unset CLAUDE_CODE_SESSION_ID CS_CLAUDE_SESSION_ID CS_LEAD_PID CLAUDE_PID CODEX_HOME CS_CODEX_SHARED_HOME
}

teardown() {
    rm -rf "$TEST_TMPDIR"
    unset CODEX_BIN CS_CODEX_THREAD_BIN CS_TEST_SESSION_DIR CS_CODEX_LOG
    unset CS_CODEX_ENV CS_HELPER_ARGS CS_HELPER_COUNT CS_THREAD_ID
    unset CS_HELPER_EXIT CS_CODEX_EXIT CS_CODEX_HELP CS_CODEX_HELP_EXIT
    unset CS_LAUNCH_APPROVAL CS_LAUNCH_MODEL CS_LAUNCH_EFFORT
    unset CS_CODEX_START CS_CODEX_NEW_HANDOFF
    unset CS_CODEX_TURN CS_CODEX_TURNS CS_HELPER_TURN_CALLS CS_HELPER_TURN_FAIL_FROM CODEX_HOME
    unset CS_HELPER_TURN_FAIL_ONCE
    unset CS_HELPER_PROJECT_CONFIG CS_HELPER_PROJECT_EXIT
    unset CS_HELPER_VAULT_CHECK CS_HELPER_VAULT_EXIT CS_HELPER_VAULT_CALLS CS_REAL_THREAD_BIN CS_CODEX_SHARED_HOME
    unset CS_HELPER_HAS_THREAD_EXIT CS_HELPER_HAS_THREAD_HOME
    unset CS_TEST_PROBE SESSIONS_ROOT CS_SPAWN_TOKEN
}

# Unsupported builds must be rejected before native preparation changes the
# session, even when a saved conversation or an armed handoff already exists.
test_unsupported_codex_first_open_does_not_prepare_a_thread() {
    export CS_CODEX_HELP='--sandbox'
    local output status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" true false 2>&1) || status=$?
    assert_eq 1 "$status" "unsupported Codex must refuse" || return 1
    assert_output_contains "$output" 'Upgrade Codex' "says how to repair the installation" || return 1
    assert_output_contains "$output" 'CODEX_BIN' "names the executable override" || return 1
    assert_output_contains "$output" '--approve-for-me' "names the required capability" || return 1
    assert_not_exists "$CS_HELPER_COUNT" "no native preparation" || return 1
    assert_not_exists "$CS_CODEX_LOG" "no interactive launch" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id" "no binding" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/codex-instructions.md" "no context" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/pending-binding-codex.json" "no staged binding" || return 1
}

test_unsupported_codex_preserves_bound_launches_and_handoffs() {
    export CS_CODEX_HELP='--sandbox'
    _rotation_fixture unconsumed
    local local_dir="$CS_TEST_SESSION_DIR/.cs/local" intent output status
    printf 'existing context\n' > "$local_dir/codex-instructions.md"
    printf '{"marker":"untouched"}\n' > "$local_dir/pending-binding-codex.json"
    printf 'engine: claude\n' > "$local_dir/state"
    cp "$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF" "$TEST_TMPDIR/handoff-before"
    for intent in resume fresh handoff; do
        status=0
        output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" "$intent" 2>&1) || status=$?
        assert_eq 1 "$status" "$intent must refuse unsupported Codex" || return 1
        assert_output_contains "$output" 'Upgrade Codex' "$intent compatibility diagnostic" || return 1
        assert_not_exists "$CS_HELPER_COUNT" "$intent must not call the helper" || return 1
        assert_not_exists "$CS_CODEX_LOG" "$intent must not launch interactively" || return 1
        assert_eq "$ROTATION_OLD_THREAD" "$(cat "$local_dir/codex-thread-id")" "$intent keeps its binding" || return 1
        assert_eq 'existing context' "$(cat "$local_dir/codex-instructions.md")" "$intent keeps its context" || return 1
        assert_eq '{"marker":"untouched"}' "$(cat "$local_dir/pending-binding-codex.json")" "$intent keeps its pending binding" || return 1
        assert_eq 'engine: claude' "$(cat "$local_dir/state")" "$intent keeps its engine preference" || return 1
        assert_eq "$ROTATION_HANDOFF" "$(cat "$local_dir/pending-handoff")" "$intent keeps its armed handoff" || return 1
        cmp -s "$TEST_TMPDIR/handoff-before" "$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF" \
            || { echo "  FAIL: $intent changed the handoff"; return 1; }
    done
}

test_failed_codex_help_cannot_advertise_compatibility() {
    export CS_CODEX_HELP_EXIT=23
    local output status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" true false 2>&1) || status=$?
    assert_eq 1 "$status" "a failed help probe must refuse even when it prints the option" || return 1
    assert_output_contains "$output" 'Upgrade Codex' "actionable refusal" || return 1
    assert_not_exists "$CS_HELPER_COUNT" "no native preparation" || return 1
    assert_not_exists "$CS_CODEX_LOG" "no interactive launch" || return 1
}

test_codex_help_prose_is_not_an_approval_option() {
    export CS_CODEX_HELP='Upgrade for --approve-for-me support'
    local output status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" true false 2>&1) || status=$?
    assert_eq 1 "$status" "mentioning a flag in prose does not declare support" || return 1
    assert_not_exists "$CS_HELPER_COUNT" "no native preparation" || return 1
    assert_not_exists "$CS_CODEX_LOG" "no interactive launch" || return 1
}

test_native_approval_launches_without_automatic_approval_support() {
    export CS_CODEX_HELP='--sandbox' CS_LAUNCH_APPROVAL=native
    export CS_LAUNCH_MODEL='native-model' CS_LAUNCH_EFFORT='high'
    local output status=0 binding="$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" true false 2>&1) || status=$?
    assert_eq 0 "$status" "native approval launch failed: $output" || return 1
    assert_eq "$CS_THREAD_ID" "$(cat "$binding")" "native approval creates its thread" || return 1
    assert_exists "$CS_HELPER_COUNT" "native approval prepares the thread" || return 1
    assert_eq '--model' "$(sed -n '6p' "$CS_CODEX_LOG")" "model option retained" || return 1
    assert_eq 'native-model' "$(sed -n '7p' "$CS_CODEX_LOG")" "model value retained" || return 1
    assert_eq '-c' "$(sed -n '8p' "$CS_CODEX_LOG")" "effort config option retained" || return 1
    assert_eq 'model_reasoning_effort="high"' "$(sed -n '9p' "$CS_CODEX_LOG")" "effort value retained" || return 1
    if grep -Fx -- '--approve-for-me' "$CS_CODEX_LOG" >/dev/null; then
        echo '  FAIL: native approval passed the automatic approval option'
        return 1
    fi
    grep -Fqx CS_RUN_APPROVAL=native "$CS_CODEX_ENV" \
        || { echo "  FAIL: the run's hooks are not told its approval is native"; return 1; }
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/session.lock" "native launch releases its lock" || return 1
}

test_rotation_profile_seeds_launch_choices_without_pinning_them() {
    export CS_CODEX_HELP=$'--approve-for-me\n-p, --profile <CONFIG_PROFILE_V2>'
    export CS_LAUNCH_MODEL='gpt-6-astra' CS_LAUNCH_EFFORT=xhigh
    local output status=0 profile
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" true false 2>&1) || status=$?
    assert_eq 0 "$status" "$output" || return 1
    grep -Fx -- '--profile' "$CS_CODEX_LOG" >/dev/null \
        || { echo '  FAIL: no scoped profile to reload after /clear'; return 1; }
    profile=$(tail -n 1 "$CS_CODEX_LOG")
    assert_file_contains "$HOME/.codex/$profile.config.toml" '^model = "gpt-6-astra"$' || return 1
    assert_file_contains "$HOME/.codex/$profile.config.toml" '^model_reasoning_effort = "xhigh"$' || return 1
    if grep -Eq -- '^--model$|^model_reasoning_effort=' "$CS_CODEX_LOG"; then
        echo '  FAIL: fixed CLI overrides would shadow later /model choices on /clear'
        return 1
    fi
    # A later launch starts from its own choices, rather than a stale rotation.
    unset CS_LAUNCH_MODEL CS_LAUNCH_EFFORT
    launch_codex demo "$CS_TEST_SESSION_DIR" true false >/dev/null 2>&1 || return 1
    assert_eq "" "$(cat "$HOME/.codex/$profile.config.toml")" 'new launch clears the old rotation defaults' || return 1
    assert_eq '{}' "$(sed -n 's/^CS_CODEX_ROTATION_FIXED=//p' "$CS_CODEX_ENV")" 'nothing fixed for the run' || return 1
}

_launched_with() {  # option, value
    grep -A1 -Fx -- "$1" "$CS_CODEX_LOG" | tail -n 1 | grep -Fx -- "$2" >/dev/null
}

# A trusted project's .codex/config.toml outranks a --profile, so an explicit
# choice the project also sets stays on the command line, and the run names
# what /clear will reload for the Stop hook. The rest still seeds the profile.
test_an_explicit_choice_a_trusted_project_sets_stays_on_the_command_line() {
    export CS_CODEX_HELP=$'--approve-for-me\n-p, --profile <CONFIG_PROFILE_V2>'
    export CS_HELPER_PROJECT_CONFIG='{"model":{"value":"gpt-project","file":"/p/.codex/config.toml"}}'
    export CS_LAUNCH_MODEL='gpt-6-astra' CS_LAUNCH_EFFORT=xhigh
    local output status=0 profile
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" true false 2>&1) || status=$?
    assert_eq 0 "$status" "$output" || return 1
    _launched_with --model gpt-6-astra \
        || { echo '  FAIL: the explicit model must outrank the project config'; return 1; }
    if grep -Eq -- '^model_reasoning_effort=' "$CS_CODEX_LOG"; then
        echo '  FAIL: an effort the project leaves alone belongs in the profile'
        return 1
    fi
    profile=$(tail -n 1 "$CS_CODEX_LOG")
    assert_eq 'model_reasoning_effort = "xhigh"' "$(cat "$HOME/.codex/$profile.config.toml")" || return 1
    assert_eq '{"model":{"value":"gpt-6-astra","source":"the command line"}}' \
        "$(sed -n 's/^CS_CODEX_ROTATION_FIXED=//p' "$CS_CODEX_ENV")" || return 1
    # Without an explicit model the project's applies, and /clear reloads it.
    unset CS_LAUNCH_MODEL
    launch_codex demo "$CS_TEST_SESSION_DIR" true false >/dev/null 2>&1 || return 1
    if grep -Fxq -- '--model' "$CS_CODEX_LOG"; then
        echo '  FAIL: no model was asked for'
        return 1
    fi
    assert_eq '{"model":{"value":"gpt-project","source":"/p/.codex/config.toml"}}' \
        "$(sed -n 's/^CS_CODEX_ROTATION_FIXED=//p' "$CS_CODEX_ENV")" || return 1
}

# When Codex cannot say which settings the project fixes, explicit choices
# stay on the command line, where nothing outranks them.
test_unknown_project_settings_keep_explicit_choices_on_the_command_line() {
    export CS_CODEX_HELP=$'--approve-for-me\n-p, --profile <CONFIG_PROFILE_V2>'
    export CS_HELPER_PROJECT_EXIT=1 CS_LAUNCH_MODEL='gpt-6-astra' CS_LAUNCH_EFFORT=xhigh
    local output status=0 profile
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" true false 2>&1) || status=$?
    assert_eq 0 "$status" "$output" || return 1
    _launched_with --model gpt-6-astra || { echo '  FAIL: explicit model dropped'; return 1; }
    _launched_with -c 'model_reasoning_effort="xhigh"' || { echo '  FAIL: explicit effort dropped'; return 1; }
    profile=$(tail -n 1 "$CS_CODEX_LOG")
    assert_eq "" "$(cat "$HOME/.codex/$profile.config.toml")" || return 1
    assert_eq '{"model":{"value":"gpt-6-astra","source":"the command line"},"model_reasoning_effort":{"value":"xhigh","source":"the command line"}}' \
        "$(sed -n 's/^CS_CODEX_ROTATION_FIXED=//p' "$CS_CODEX_ENV")" || return 1
}

test_new_thread_binding_and_context() {
    local output status=0 binding="$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" true false 2>&1) || status=$?
    assert_eq 0 "$status" "first launch failed: $output" || return 1
    assert_eq "$CS_THREAD_ID" "$(cat "$binding")" "new thread binding" || return 1
    assert_eq "--no-daemon" "$(sed -n '1p' "$CS_CODEX_LOG")" "CLI owns thread writer lifetime" || return 1
    assert_eq "resume" "$(sed -n '2p' "$CS_CODEX_LOG")" "CLI resumes exact thread" || return 1
    assert_eq "$CS_THREAD_ID" "$(sed -n '3p' "$CS_CODEX_LOG")" "CLI thread ID" || return 1
    assert_eq "-C" "$(sed -n '4p' "$CS_CODEX_LOG")" "CLI cwd switch" || return 1
    assert_eq "$CS_TEST_SESSION_DIR" "$(sed -n '5p' "$CS_CODEX_LOG")" "CLI cwd with spaces" || return 1
    assert_eq "--approve-for-me" "$(sed -n '6p' "$CS_CODEX_LOG")" "new thread uses automatic approval review" || return 1
    grep -Fqx CS_RUN_APPROVAL=auto "$CS_CODEX_ENV" \
        || { echo "  FAIL: the run's hooks are not told its approval is automatic"; return 1; }
    assert_eq 6 "$(wc -l < "$CS_HELPER_ARGS" | tr -d ' ')" "helper takes three named arguments" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/local/codex-instructions.md" 'This context does not request work' || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/local/codex-instructions.md" 'narrative.test-actor.md' || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/local/codex-instructions.md" '^1. .cs/summary.md — read in full' || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/local/codex-instructions.md" "The current user's request is the active task" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/local/codex-instructions.md" 'Agent-sessions executable:' || return 1
    assert_output_contains "$output" 'Automatic recovery is enabled' "feature scope notice" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/local/state" 'engine: codex' || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/session.lock" "lock released after CLI exit" || return 1
    assert_output_contains "$(cat "$CS_CODEX_ENV")" 'CS_SESSION_NAME=demo' "neutral identity exported" || return 1
    assert_output_contains "$(cat "$CS_CODEX_ENV")" 'CLAUDE_SESSION_NAME=demo' "legacy resolver alias exported" || return 1
}

test_resume_refreshes_exact_thread() {
    local binding="$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id" output status=0
    printf '%s\n' "$CS_THREAD_ID" > "$binding"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 0 "$status" "resume failed: $output" || return 1
    assert_eq "--thread-id" "$(sed -n '7p' "$CS_HELPER_ARGS")" "refresh parameter" || return 1
    assert_eq "$CS_THREAD_ID" "$(sed -n '8p' "$CS_HELPER_ARGS")" "refresh exact ID" || return 1
    assert_eq "$CS_THREAD_ID" "$(cat "$binding")" "binding retained" || return 1
    assert_eq "--approve-for-me" "$(sed -n '6p' "$CS_CODEX_LOG")" "resumed thread uses automatic approval review" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/session.lock" || return 1
}

test_failed_refresh_never_starts_fresh() {
    local binding="$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id" output status=0
    printf '%s\n' "$CS_THREAD_ID" > "$binding"
    export CS_HELPER_EXIT=12
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 12 "$status" "failed refresh preserves helper failure status" || return 1
    assert_output_contains "$output" 'Could not refresh Codex thread' "actionable error" || return 1
    assert_eq "$CS_THREAD_ID" "$(cat "$binding")" "binding unchanged" || return 1
    assert_not_exists "$CS_CODEX_LOG" "CLI must not launch on refresh failure" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/session.lock" || return 1
}

test_malformed_binding_rejected_without_helper() {
    local binding="$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id" output status=0
    printf 'not-a-thread\n' > "$binding"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 1 "$status" "malformed binding must reject" || return 1
    assert_output_contains "$output" 'Invalid Codex thread binding' "diagnostic" || return 1
    assert_not_exists "$CS_HELPER_COUNT" "no helper call" || return 1
    assert_not_exists "$CS_CODEX_LOG" "no CLI call" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/session.lock" || return 1
}

# Codex refuses a CODEX_HOME that does not exist, and its app-server then dies
# before the helper can say why. The launch names the directory instead.
test_missing_codex_home_is_named_before_the_helper() {
    local output status=0
    export CODEX_HOME="$TEST_TMPDIR/no such codex home"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    unset CODEX_HOME
    assert_eq 1 "$status" "a missing CODEX_HOME must stop the launch" || return 1
    assert_output_contains "$output" "CODEX_HOME points to $TEST_TMPDIR/no such codex home" "names the directory" || return 1
    assert_output_contains "$output" "codex login" "says what to do next" || return 1
    assert_not_exists "$CS_HELPER_COUNT" "no helper call" || return 1
    assert_not_exists "$CS_CODEX_LOG" "no CLI call" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/session.lock" || return 1
}

# An encrypted session: .cs/private links into a vault, and the shell's Codex
# home holds a login, a hook and that hook's trust, keyed by its own path.
_vault_fixture() {
    mkdir -p "$CS_TEST_SESSION_DIR/.cs/vault-mnt/private"
    ln -s vault-mnt/private "$CS_TEST_SESSION_DIR/.cs/private"
    export CODEX_HOME="$TEST_TMPDIR/shared codex"
    mkdir -p "$CODEX_HOME"
    printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"echo hi"}]}]}}\n' > "$CODEX_HOME/hooks.json"
    printf 'model = "m"\n\n[hooks.state."%s/hooks.json:session_start:0:0"]\ntrusted_hash = "sha256:abc"\n' \
        "$CODEX_HOME" > "$CODEX_HOME/config.toml"
    printf '{"tokens":"shared"}\n' > "$CODEX_HOME/auth.json"
    VAULT_HOME="$(cd -P "$CS_TEST_SESSION_DIR/.cs/private" && pwd -P)/codex-home"
}

# The fake codex's argv, one -c value per line after its -c.
_codex_config_args() {
    awk 'prev == "-c" { print } { prev = $0 }' "$CS_CODEX_LOG"
}

# Codex runs an encrypted session on a home inside its vault: exported for
# Codex and its helpers, sharing the login and extensions by link, with the
# shell's config copied in and its hook trust re-keyed to the copy's path.
# Approvals (rules/) are a copy and plugin data a vault directory, so neither
# an approval nor a plugin's data made in the session reaches the shared home.
test_encrypted_session_runs_codex_on_its_vault_home() {
    _vault_fixture
    local output status=0 name
    mkdir -p "$CODEX_HOME/rules" "$CODEX_HOME/.tmp/bundled-marketplaces"
    printf 'prefix_rule(pattern=["git", "status"], decision="allow")\n' > "$CODEX_HOME/rules/default.rules"
    : > "$CODEX_HOME/.tmp/plugins.sync.lock"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 0 "$status" "launch failed: $output" || return 1
    assert_file_contains "$CS_CODEX_ENV" "^CODEX_HOME=$VAULT_HOME\$" "Codex runs on the vault home" || return 1
    assert_file_contains "$CS_CODEX_ENV" "^CS_CODEX_SHARED_HOME=$CODEX_HOME\$" "the shell's home is kept beside it" || return 1
    assert_file_contains "$CS_HELPER_VAULT_CALLS" "^CODEX_HOME=$VAULT_HOME " "the check reads the vault home" || return 1
    for name in auth.json auth.json.lock auth.lock AGENTS.md AGENTS.override.md .env hooks.json skills agents themes hooks; do
        assert_eq "$CODEX_HOME/$name" "$(readlink "$VAULT_HOME/$name")" "$name links into the shared home" || return 1
    done
    assert_eq "" "$(readlink "$VAULT_HOME/rules")" "rules is not a link" || return 1
    assert_dir "$VAULT_HOME/rules" "rules is a vault directory" || return 1
    assert_eq 'prefix_rule(pattern=["git", "status"], decision="allow")' "$(cat "$VAULT_HOME/rules/default.rules")" \
        "the shared rules are copied" || return 1
    printf 'prefix_rule(pattern=["rm"], decision="allow")\n' >> "$VAULT_HOME/rules/default.rules"
    assert_eq 'prefix_rule(pattern=["git", "status"], decision="allow")' "$(cat "$CODEX_HOME/rules/default.rules")" \
        "an approval made in the vault stays there" || return 1
    assert_eq "" "$(readlink "$VAULT_HOME/plugins")" "plugins is not a link" || return 1
    assert_dir "$VAULT_HOME/plugins" "plugins is a vault directory" || return 1
    for name in cache .marketplace-plugin-source-staging .remote-plugin-install-staging .plugin-appserver; do
        assert_eq "$CODEX_HOME/plugins/$name" "$(readlink "$VAULT_HOME/plugins/$name")" "plugins/$name links into the shared home" || return 1
        assert_dir "$CODEX_HOME/plugins/$name" "plugins/$name is made in the shared home" || return 1
    done
    assert_eq "" "$(readlink "$VAULT_HOME/plugins/data")" "plugin data is never linked" || return 1
    # Codex keeps a marketplace added from git in .tmp/marketplaces; the rest
    # of .tmp (bundled marketplaces, sync locks) is per home.
    assert_eq "" "$(readlink "$VAULT_HOME/.tmp")" ".tmp is not a link" || return 1
    assert_dir "$VAULT_HOME/.tmp" ".tmp is a vault directory" || return 1
    assert_eq 700 "$(_file_mode "$VAULT_HOME/.tmp")" ".tmp is private" || return 1
    assert_eq "$CODEX_HOME/.tmp/marketplaces" "$(readlink "$VAULT_HOME/.tmp/marketplaces")" \
        ".tmp/marketplaces links into the shared home" || return 1
    assert_dir "$CODEX_HOME/.tmp/marketplaces" ".tmp/marketplaces is made in the shared home" || return 1
    assert_eq marketplaces "$(ls -A "$VAULT_HOME/.tmp")" "no other .tmp entry is linked" || return 1
    assert_eq '{"tokens":"shared"}' "$(cat "$VAULT_HOME/auth.json")" "the login is the shell's" || return 1
    assert_file_contains "$VAULT_HOME/config.toml" "^model = \"m\"\$" "the config is copied" || return 1
    assert_file_contains "$VAULT_HOME/config.toml" "^\\[hooks.state.\"$VAULT_HOME/hooks.json:session_start:0:0\"\\]\$" \
        "hook trust is re-keyed to the vault home" || return 1
    assert_file_not_contains "$VAULT_HOME/config.toml" "$CODEX_HOME/hooks.json" "no trust keyed by the shared home" || return 1
    assert_eq 700 "$(_file_mode "$VAULT_HOME")" "the home is private" || return 1
    assert_file_exists "$CS_TEST_SESSION_DIR/.cs/private/codex-instructions.md" "the context is in the vault" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/codex-instructions.md" "no plaintext context" || return 1
    assert_eq "permissions.cs-vault-home={extends=\":workspace\", filesystem={\"$VAULT_HOME\"=\"read\"}}
default_permissions=\"cs-vault-home\"" "$(_codex_config_args)" "the agent cannot write the vault home" || return 1
    assert_eq "$CS_THREAD_ID" "$(cat "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id")" "bound" || return 1
}

# The copy is made again at every open, so an edit to the shell's config or
# rules reaches the session, and an approval made in the session lasts until
# then; a stale link is pointed back, an empty lock replaced.
test_the_vault_home_is_refreshed_at_every_open() {
    _vault_fixture
    local output status=0
    mkdir -p "$CODEX_HOME/rules"
    printf 'first\n' > "$CODEX_HOME/rules/default.rules"
    ( launch_codex demo "$CS_TEST_SESSION_DIR" false false >/dev/null 2>&1 ) || return 1
    printf 'model = "edited"\n' > "$CODEX_HOME/config.toml"
    printf 'edited\n' > "$CODEX_HOME/rules/default.rules"
    printf 'approved in the vault\n' >> "$VAULT_HOME/rules/default.rules"
    ln -sfn "$TEST_TMPDIR/elsewhere" "$VAULT_HOME/skills"
    rm -f "$VAULT_HOME/auth.lock"
    : > "$VAULT_HOME/auth.lock"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 0 "$status" "second launch failed: $output" || return 1
    assert_file_contains "$VAULT_HOME/config.toml" '^model = "edited"$' "the edit reached the copy" || return 1
    assert_eq edited "$(cat "$VAULT_HOME/rules/default.rules")" "the rules are copied again" || return 1
    assert_eq "$CODEX_HOME/skills" "$(readlink "$VAULT_HOME/skills")" "the stale link is pointed back" || return 1
    assert_eq "$CODEX_HOME/auth.lock" "$(readlink "$VAULT_HOME/auth.lock")" "the empty lock is replaced by the link" || return 1
}

# An earlier open linked rules/ and plugins/ to the shared home: the next open
# makes them vault directories and leaves the shared ones as they were. A real
# directory where cs links a plugin install stops the open, named.
test_an_earlier_opens_rules_and_plugins_links_become_vault_directories() {
    _vault_fixture
    local output status=0
    mkdir -p "$VAULT_HOME" "$CODEX_HOME/rules" "$CODEX_HOME/plugins/data/demo-market"
    printf 'shared\n' > "$CODEX_HOME/rules/default.rules"
    ln -s "$CODEX_HOME/rules" "$VAULT_HOME/rules"
    ln -s "$CODEX_HOME/plugins" "$VAULT_HOME/plugins"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 0 "$status" "launch failed: $output" || return 1
    assert_eq "" "$(readlink "$VAULT_HOME/rules")" "rules is no longer a link" || return 1
    assert_eq shared "$(cat "$VAULT_HOME/rules/default.rules")" "rules is a copy of the shared rules" || return 1
    assert_eq "" "$(readlink "$VAULT_HOME/plugins")" "plugins is no longer a link" || return 1
    assert_dir "$VAULT_HOME/plugins" "plugins is a vault directory" || return 1
    assert_eq "$CODEX_HOME/plugins/cache" "$(readlink "$VAULT_HOME/plugins/cache")" "the installs are the shell's" || return 1
    assert_not_exists "$VAULT_HOME/plugins/data" "the shared plugin data does not come along" || return 1
    assert_eq shared "$(cat "$CODEX_HOME/rules/default.rules")" "the shared rules are left alone" || return 1
    assert_dir "$CODEX_HOME/plugins/data/demo-market" "the shared plugin data is left alone" || return 1
    rm "$VAULT_HOME/plugins/cache"
    mkdir "$VAULT_HOME/plugins/cache"
    rm -f "$CS_CODEX_LOG"
    status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 1 "$status" "a directory where cs links an install must stop the open" || return 1
    assert_output_contains "$output" "plugins/cache is not cs's link to $CODEX_HOME/plugins/cache" || return 1
    assert_dir "$VAULT_HOME/plugins/cache" "the directory is kept" || return 1
    assert_not_exists "$CS_CODEX_LOG" "no CLI call" || return 1
}

# A link planted where the vault home's .tmp belongs (to the shared .tmp) is
# replaced by a vault directory, whose only link is marketplaces; the rest of
# the shared .tmp stays out of the vault home and as it was.
test_a_planted_tmp_link_becomes_a_vault_directory() {
    _vault_fixture
    local output status=0
    mkdir -p "$VAULT_HOME" "$CODEX_HOME/.tmp/bundled-marketplaces"
    ln -s "$CODEX_HOME/.tmp" "$VAULT_HOME/.tmp"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 0 "$status" "launch failed: $output" || return 1
    assert_eq "" "$(readlink "$VAULT_HOME/.tmp")" ".tmp is no longer a link" || return 1
    assert_dir "$VAULT_HOME/.tmp" ".tmp is a vault directory" || return 1
    assert_eq "$CODEX_HOME/.tmp/marketplaces" "$(readlink "$VAULT_HOME/.tmp/marketplaces")" \
        "the marketplaces are the shell's" || return 1
    assert_not_exists "$VAULT_HOME/.tmp/bundled-marketplaces" "the rest of the shared .tmp does not come along" || return 1
    assert_dir "$CODEX_HOME/.tmp/bundled-marketplaces" "the shared .tmp is left alone" || return 1
}

# A real auth.json where cs's link was: Codex after a logout and login inside
# the session, or anything else that can write there, may have put it. It may
# be the only copy of a login, or a planted one, so cs neither deletes nor uses
# it, and does not say who wrote it.
test_a_login_saved_inside_the_vault_stops_the_open() {
    _vault_fixture
    local output status=0
    mkdir -p "$VAULT_HOME"
    printf '{"tokens":"vault"}\n' > "$VAULT_HOME/auth.json"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 1 "$status" "a real auth.json must stop the open" || return 1
    assert_output_contains "$output" "auth.json is a file, not cs's link" || return 1
    assert_output_contains "$output" "cs cannot tell who wrote it" "names no author" || return 1
    assert_output_not_contains "$output" "Codex saved a login" "does not claim Codex wrote it" || return 1
    assert_output_contains "$output" "Inspect it" "asks for a look before it is used" || return 1
    # The commands to paste name the file by the session's own spelling, which
    # keeps the space in the session folder's name: the description beside
    # them shows the resolved vault home as a plain name.
    assert_output_contains "$output" "mv \"$CS_TEST_SESSION_DIR/.cs/private/codex-home/auth.json\" \"$CODEX_HOME/auth.json\"" "names the fix" || return 1
    assert_output_contains "$output" "rm \"$CS_TEST_SESSION_DIR/.cs/private/codex-home/auth.json\"" "names the other way out" || return 1
    assert_eq '{"tokens":"vault"}' "$(cat "$VAULT_HOME/auth.json")" "the login is kept" || return 1
    assert_not_exists "$CS_HELPER_COUNT" "no thread prepared" || return 1
    assert_not_exists "$CS_CODEX_LOG" "no CLI call" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/session.lock" || return 1
}

# A locked vault (a dangling .cs/private) has nowhere to keep Codex's home.
test_a_locked_vault_stops_the_codex_open() {
    _vault_fixture
    rm -rf "$CS_TEST_SESSION_DIR/.cs/vault-mnt/private"
    local output status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 1 "$status" "a locked vault must stop the open" || return 1
    assert_output_contains "$output" "its vault is not mounted" || return 1
    assert_not_exists "$CS_HELPER_COUNT" "no helper call" || return 1
    assert_not_exists "$CS_CODEX_LOG" "no CLI call" || return 1
}

# A codex-home planted as a link (the agent can write .cs/private) is refused
# before cs makes, chmods or links anything: cs never follows it.
test_a_linked_vault_home_stops_the_open() {
    _vault_fixture
    local victim="$TEST_TMPDIR/victim" output status=0
    mkdir "$victim"
    chmod 755 "$victim"
    ln -s "$victim" "$CS_TEST_SESSION_DIR/.cs/vault-mnt/private/codex-home"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 1 "$status" "a linked vault home must stop the open" || return 1
    assert_output_contains "$output" "codex-home is a link or not a directory; cs does not follow a link there. Move it aside; the next open makes the vault Codex home." || return 1
    assert_eq 755 "$(_file_mode "$victim")" "the link's target keeps its mode" || return 1
    assert_eq "" "$(ls -A "$victim")" "nothing is linked into the link's target" || return 1
    assert_not_exists "$CS_HELPER_COUNT" "no thread prepared" || return 1
    assert_not_exists "$CS_CODEX_LOG" "no CLI call" || return 1
}

# The agent can repoint .cs/private at a directory whose name carries a
# terminal escape (ESC ] ... BEL retitles the terminal or writes the
# clipboard). Each refusal names the vault home as a plain name, each
# character a plain name lacks replaced by _, and still names the entry.
test_vault_home_refusals_name_the_home_as_a_plain_name() {
    _vault_fixture
    local evil="$TEST_TMPDIR/v"$'\033]0;evil\007' shown output status case
    mkdir "$evil"
    rm "$CS_TEST_SESSION_DIR/.cs/private"
    ln -s "$evil" "$CS_TEST_SESSION_DIR/.cs/private"
    VAULT_HOME="$(cd -P "$evil" && pwd -P)/codex-home"
    shown="$(cd -P "$TEST_TMPDIR" && pwd -P)/v__0_evil_/codex-home"
    for case in skills cache auth linked; do
        rm -rf "$VAULT_HOME"
        case "$case" in
            skills) mkdir -p "$VAULT_HOME/skills" ;;
            cache) mkdir -p "$VAULT_HOME/plugins/cache" ;;
            auth) mkdir -p "$VAULT_HOME" && printf '{}\n' > "$VAULT_HOME/auth.json" ;;
            linked) ln -s "$TEST_TMPDIR" "$VAULT_HOME" ;;
        esac
        status=0
        output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
        assert_eq 1 "$status" "$case must refuse: $output" || return 1
        case "$case" in
            skills) assert_output_contains "$output" "$shown/skills is not cs's link to $CODEX_HOME/skills" || return 1 ;;
            cache) assert_output_contains "$output" "$shown/plugins/cache is not cs's link to $CODEX_HOME/plugins/cache" || return 1 ;;
            auth)
                assert_output_contains "$output" "$shown/auth.json is a file, not cs's link" || return 1
                # The command names the file by the session's own spelling,
                # which holds nothing the session can plant.
                assert_output_contains "$output" "rm \"$CS_TEST_SESSION_DIR/.cs/private/codex-home/auth.json\"" "the way out is named" || return 1 ;;
            linked) assert_output_contains "$output" "$shown is a link or not a directory" || return 1 ;;
        esac
        assert_no_escape_bytes "$output" "$case: no escape byte reaches the terminal" || return 1
        assert_not_exists "$CS_HELPER_COUNT" "$case: no thread prepared" || return 1
        assert_not_exists "$CS_CODEX_LOG" "$case: no CLI call" || return 1
    done
}

# The profile replaces [sandbox_workspace_write], so the settings Codex
# resolved from it are carried into cs's profile.
test_the_vault_profile_keeps_the_users_workspace_settings() {
    _vault_fixture
    export CS_HELPER_VAULT_CHECK='{"sandbox_mode":"workspace-write","default_permissions":null,"sandbox_workspace_write":{"writable_roots":["/w/one","/w/t\"wo"],"network_access":true,"exclude_slash_tmp":true,"exclude_tmpdir_env_var":true},"profile_defined":false,"untrusted":[]}'
    local output status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 0 "$status" "launch failed: $output" || return 1
    assert_eq "permissions.cs-vault-home={extends=\":workspace\", filesystem={\"$VAULT_HOME\"=\"read\", \"/w/one\"=\"write\", \"/w/t\\\"wo\"=\"write\", \":slash_tmp\"=\"read\", \":tmpdir\"=\"read\"}, network={enabled=true}}
default_permissions=\"cs-vault-home\"" "$(_codex_config_args)" "every setting is carried" || return 1
}

# Native approval leaves the sandbox to the user's config: read-only and full
# access need no rule, the workspace sandbox gets cs's, and a profile of the
# user's own is refused before anything is prepared.
test_native_approval_follows_the_users_sandbox() {
    _vault_fixture
    export CS_LAUNCH_APPROVAL=native
    local output status mode
    for mode in read-only danger-full-access; do
        export CS_HELPER_VAULT_CHECK="{\"sandbox_mode\":\"$mode\",\"default_permissions\":null,\"sandbox_workspace_write\":{},\"profile_defined\":false,\"untrusted\":[]}"
        status=0
        output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
        assert_eq 0 "$status" "$mode launch failed: $output" || return 1
        assert_eq "" "$(_codex_config_args)" "$mode adds no profile" || return 1
    done
    export CS_HELPER_VAULT_CHECK='{"sandbox_mode":"workspace-write","default_permissions":null,"sandbox_workspace_write":{},"profile_defined":false,"untrusted":[]}'
    status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 0 "$status" "workspace launch failed: $output" || return 1
    assert_output_contains "$(_codex_config_args)" '^default_permissions="cs-vault-home"$' "the workspace sandbox gets the rule" || return 1
    rm -f "$CS_CODEX_LOG" "$CS_HELPER_COUNT" "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    export CS_HELPER_VAULT_CHECK='{"sandbox_mode":null,"default_permissions":"mine","sandbox_workspace_write":{},"profile_defined":false,"untrusted":[]}'
    status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 1 "$status" "a profile of the user's own must refuse" || return 1
    assert_output_contains "$output" "selects the permissions profile mine" || return 1
    assert_output_contains "$output" "--approve-for-me" "names the way that works" || return 1
    assert_not_exists "$CS_HELPER_COUNT" "no thread prepared" || return 1
    assert_not_exists "$CS_CODEX_LOG" "no CLI call" || return 1
}

# The queue confirms each task by the hook provenance Codex writes from
# CS_CODEX_QUEUE_MIN_VERSION on, so its Stop parks unless the launch recorded
# such a build in the run's private directory. The fake Codex notes the
# record while the run directory stands, and the session the run serves, which
# cs -queue clear and start check before they forget the run's count.
test_a_codex_that_hosts_the_queue_is_recorded() (
    local output status version record="$TEST_TMPDIR/version-record" session
    # The fixture's cache lies under TMPDIR, which the real check rightly refuses.
    _codex_run_dir_in_sandbox_root() { _codex_dir_under "$1" "$2"; }
    export CS_REAL_CODEX="$CODEX_BIN" CS_VERSION_RECORD="$record"
    export CODEX_BIN="$TEST_TMPDIR/codex recording"
    cat > "$CODEX_BIN" <<'FAKE'
#!/usr/bin/env bash
case "${1:-}" in
    --help|--version) ;;
    *)
        run_dir="${CS_CACHE_DIR:-$HOME/.cache/cs}/codex-runs/$CS_RUN_ID"
        [ ! -d "$run_dir" ] || touch "$CS_VERSION_RECORD.run-dir"
        [ ! -f "$run_dir/queue-version-ok" ] || touch "$CS_VERSION_RECORD"
        [ ! -f "$run_dir/session" ] || cp "$run_dir/session" "$CS_VERSION_RECORD.session"
        ;;
esac
exec "$CS_REAL_CODEX" "$@"
FAKE
    chmod +x "$CODEX_BIN"
    session=$(cd -P "$CS_TEST_SESSION_DIR" && pwd -P)
    for version in 0.167.0-alpha.3.2 0.162.0-alpha.17.2; do
        rm -f "$record" "$record.run-dir" "$record.session"
        export CS_CODEX_VERSION="$version"
        status=0
        output=$(launch_codex demo "$CS_TEST_SESSION_DIR" true false 2>&1) || status=$?
        assert_eq 0 "$status" "launch under $version failed: $output" || return 1
        assert_file_exists "$record.run-dir" "the run under $version had a private directory" || return 1
        assert_eq "$session" "$(cat "$record.session" 2>/dev/null)" "the run under $version records its session" || return 1
        case "$version" in
            0.167.*) assert_file_exists "$record" "$version is recorded" || return 1 ;;
            *) assert_not_exists "$record" "$version is not recorded" || return 1 ;;
        esac
    done
)

# A vault launch records the encryption in the run's private directory, where
# the agent cannot remove it as it can .cs/private, and the queue's Stop
# refuses by it. A plain launch records none. The fake Codex notes the record
# while the run directory stands.
test_a_vault_launch_records_its_encryption() (
    local output status record="$TEST_TMPDIR/encrypted-record"
    # The fixture's cache lies under TMPDIR, which the real check rightly refuses.
    _codex_run_dir_in_sandbox_root() { _codex_dir_under "$1" "$2"; }
    export CS_REAL_CODEX="$CODEX_BIN" CS_ENCRYPTED_RECORD="$record"
    export CODEX_BIN="$TEST_TMPDIR/codex recording"
    cat > "$CODEX_BIN" <<'FAKE'
#!/usr/bin/env bash
case "${1:-}" in
    --help|--version) ;;
    *)
        run_dir="${CS_CACHE_DIR:-$HOME/.cache/cs}/codex-runs/$CS_RUN_ID"
        [ ! -d "$run_dir" ] || touch "$CS_ENCRYPTED_RECORD.run-dir"
        [ ! -f "$run_dir/encrypted" ] || [ -L "$run_dir/encrypted" ] || touch "$CS_ENCRYPTED_RECORD"
        ;;
esac
exec "$CS_REAL_CODEX" "$@"
FAKE
    chmod +x "$CODEX_BIN"
    status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" true false 2>&1) || status=$?
    assert_eq 0 "$status" "plain launch failed: $output" || return 1
    assert_file_exists "$record.run-dir" "the plain run had a private directory" || return 1
    assert_not_exists "$record" "a plain launch records no encryption" || return 1
    rm -f "$record.run-dir" "$CS_CODEX_LOG" "$CS_HELPER_COUNT" "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    _vault_fixture
    status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" true false 2>&1) || status=$?
    assert_eq 0 "$status" "vault launch failed: $output" || return 1
    assert_file_exists "$record.run-dir" "the vault run had a private directory" || return 1
    assert_file_exists "$record" "a vault launch records the encryption"
)

# What cs cannot confine stops the open before anything is bound: a profile a
# file already defines under cs's name (cs's would merge into it), a project
# config Codex loads only once the folder is trusted (after cs has chosen its
# profile), a hook the shell's home trusts that would not run here, a writable
# root inside the vault home (it would win over cs's read rule), or a check
# that cannot run.
test_the_vault_check_refuses_what_cs_cannot_confine() {
    _vault_fixture
    local output status case folder
    folder=$(cd -P "$CS_TEST_SESSION_DIR" && pwd -P)
    for case in profile project untrusted unlisted home_root failed; do
        case "$case" in
            profile) export CS_HELPER_VAULT_CHECK='{"sandbox_mode":null,"default_permissions":null,"sandbox_workspace_write":{},"profile_defined":true,"untrusted":[]}' ;;
            # Its hooks would be refused too; the project config is named first.
            project) export CS_HELPER_VAULT_CHECK="{\"sandbox_mode\":null,\"default_permissions\":null,\"sandbox_workspace_write\":{},\"profile_defined\":false,\"untrusted\":[\"aws-readonly-guard\"],\"untrusted_project_configs\":[\"$folder/.codex/config.toml\",\"$TEST_TMPDIR/e\\u001b]0;evil\\u0007/.codex/config.toml\"]}" ;;
            untrusted) export CS_HELPER_VAULT_CHECK='{"sandbox_mode":null,"default_permissions":null,"sandbox_workspace_write":{},"profile_defined":false,"untrusted":["aws-readonly-guard","echo hi"]}' ;;
            unlisted) export CS_HELPER_VAULT_CHECK="{\"sandbox_mode\":null,\"default_permissions\":null,\"sandbox_workspace_write\":{},\"profile_defined\":false,\"untrusted\":[],\"unlisted\":[\"$CODEX_HOME/hooks.json\"]}" ;;
            home_root) export CS_HELPER_VAULT_CHECK="{\"sandbox_mode\":null,\"default_permissions\":null,\"sandbox_workspace_write\":{\"writable_roots\":[\"$VAULT_HOME/config.toml\",\"/w\",\"$VAULT_HOME\"]},\"profile_defined\":false,\"untrusted\":[],\"home_roots\":[\"$VAULT_HOME/config.toml\",\"$VAULT_HOME\",\"$VAULT_HOME/e\\u001b]0;evil\\u0007\"]}" ;;
            failed) export CS_HELPER_VAULT_EXIT=1 ;;
        esac
        status=0
        output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
        assert_eq 1 "$status" "$case must refuse" || return 1
        case "$case" in
            profile) assert_output_contains "$output" "already defines the permissions profile cs-vault-home" || return 1 ;;
            project)
                # Each path as a plain name: a space or an escape shows as _.
                assert_output_contains "$output" "${folder// /_}/.codex/config.toml; ${TEST_TMPDIR// /_}/e__0_evil_/.codex/config.toml is a Codex project config that Codex reads only once you trust this folder" || return 1
                assert_output_contains "$output" "Trust the folder in $CODEX_HOME/config.toml (\\[projects\\.\"$folder\"\\] with trust_level = \"trusted\"), so cs's checks see that config too, or remove it\\." \
                    "names both ways out" || return 1
                assert_output_not_contains "$output" "would not run in the vault Codex home" "named before the hooks" || return 1
                assert_no_escape_bytes "$output" "no escape byte reaches the terminal" || return 1 ;;
            untrusted) assert_output_contains "$output" "would not run in the vault Codex home.*: aws-readonly-guard; echo hi\\." || return 1 ;;
            unlisted)
                # Re-trusting in /hooks cannot make Codex list them.
                assert_output_contains "$output" "Codex listed none of the hooks $CODEX_HOME/hooks.json defines for the vault Codex home" || return 1
                assert_output_contains "$output" "update cs, or open this session under Claude" || return 1
                assert_output_not_contains "$output" "/hooks in a Codex outside" "no advice that cannot help" || return 1 ;;
            home_root)
                # Each root is shown as a plain name: the space in the session
                # folder's name, and a planted root's escape bytes, show as _.
                assert_output_contains "$output" "These writable roots are inside the vault Codex home, which cs keeps read-only to the agent, so cs does not start Codex: ${VAULT_HOME// /_}/config.toml; ${VAULT_HOME// /_}; ${VAULT_HOME// /_}/e__0_evil_\\. Remove them from the Codex config that sets them\\." || return 1
                assert_eq 0 "$(printf '%s' "$output" | LC_ALL=C grep -c "$(printf '\033')")" "no escape byte reaches the terminal" || return 1 ;;
            failed) assert_output_contains "$output" "does not start Codex there unchecked" || return 1 ;;
        esac
        assert_not_exists "$CS_HELPER_COUNT" "$case: no thread prepared" || return 1
        assert_not_exists "$CS_CODEX_LOG" "$case: no CLI call" || return 1
        assert_not_exists "$CS_TEST_SESSION_DIR/.cs/session.lock" "$case: lock released" || return 1
    done
}

# A vault home inherited from a launch into another encrypted session is
# dropped for a plain one, back to the shell's home, or to Codex's default.
test_an_inherited_vault_home_is_dropped() {
    local output status=0
    export CS_CODEX_SHARED_HOME="$TEST_TMPDIR/shell codex"
    export CODEX_HOME="$TEST_TMPDIR/other/.cs/vault-mnt/private/codex-home"
    mkdir -p "$CS_CODEX_SHARED_HOME" "$CODEX_HOME"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 0 "$status" "launch failed: $output" || return 1
    assert_file_contains "$CS_CODEX_ENV" "^CODEX_HOME=$TEST_TMPDIR/shell codex\$" "back to the shell's home" || return 1
    assert_file_not_contains "$CS_CODEX_ENV" "^CS_CODEX_SHARED_HOME=" "no vault home here" || return 1
    assert_eq "" "$(_codex_config_args)" "no vault profile for a plain session" || return 1
    unset CS_CODEX_SHARED_HOME
    export CODEX_HOME="$TEST_TMPDIR/other/.cs/private/codex-home"
    status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 0 "$status" "launch failed: $output" || return 1
    assert_file_not_contains "$CS_CODEX_ENV" "^CODEX_HOME=" "Codex's default home" || return 1
}

# A binding made before the session's Codex home moved into its vault names a
# thread the shared home keeps. The open starts the vault's first thread in
# its place, and says where the old one stays; an explicit resume refuses.
test_a_binding_from_before_the_vault_starts_a_vault_thread() {
    _vault_fixture
    local old=aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa output status=0
    printf '%s\n' "$old" > "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    # The old conversation's history, in the shared home.
    mkdir -p "$CODEX_HOME/sessions/2026/11/16"
    : > "$CODEX_HOME/sessions/2026/11/16/rollout-2026-11-16T09-00-00-$old.jsonl"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" resume 2>&1) || status=$?
    assert_eq 1 "$status" "an explicit resume must refuse" || return 1
    assert_output_contains "$output" "Cannot resume: the recorded Codex conversation $old is kept in $CODEX_HOME, outside the vault" || return 1
    assert_not_exists "$CS_HELPER_COUNT" "no thread prepared" || return 1
    status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 0 "$status" "launch failed: $output" || return 1
    assert_output_contains "$output" "The earlier Codex conversation $old stays in $CODEX_HOME, outside the vault" || return 1
    assert_output_not_contains "$(cat "$CS_HELPER_ARGS")" '--thread-id' "a new thread is made" || return 1
    assert_eq "$CS_THREAD_ID" "$(cat "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id")" "the binding moves to it" || return 1
    # Once the vault keeps the bound thread's history, the open resumes it.
    mkdir -p "$VAULT_HOME/sessions/2026/11/16"
    : > "$VAULT_HOME/sessions/2026/11/16/rollout-2026-11-16T10-00-00-$CS_THREAD_ID.jsonl"
    status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" resume 2>&1) || status=$?
    assert_eq 0 "$status" "resume failed: $output" || return 1
    assert_output_contains "$(cat "$CS_HELPER_ARGS")" "$CS_THREAD_ID" "the vault thread is resumed" || return 1
    assert_output_not_contains "$output" "outside the vault" || return 1
}

# A bound conversation neither the vault nor the shared home keeps is not one
# from before the vault: the open refreshes it as in a plain session, and a
# refresh that fails keeps the binding.
test_a_binding_found_in_neither_home_fails_its_refresh() {
    _vault_fixture
    local old=aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa output status=0
    printf '%s\n' "$old" > "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    export CS_HELPER_EXIT=1
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 1 "$status" "a failed refresh must stop the open" || return 1
    assert_output_not_contains "$output" "stays in" "nothing is said to stay outside the vault" || return 1
    assert_output_contains "$(cat "$CS_HELPER_ARGS")" "^--thread-id\$" "the bound thread is refreshed" || return 1
    assert_output_contains "$(cat "$CS_HELPER_ARGS")" "^$old\$" "the bound thread is refreshed" || return 1
    assert_output_contains "$output" "Could not refresh Codex thread $old\\. The binding remains" || return 1
    assert_eq "$old" "$(cat "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id")" "the binding is unchanged" || return 1
    assert_not_exists "$CS_CODEX_LOG" "no CLI call" || return 1
}

# A probe for the bound conversation that fails says nothing about where it
# is kept: the open stops with the helper's reason and the binding as it was,
# whether the vault's probe failed or the shared home's.
test_a_failed_thread_probe_stops_the_open() {
    _vault_fixture
    local old=aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa output status
    printf '%s\n' "$old" > "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    export CS_HELPER_HAS_THREAD_EXIT=1
    for CS_HELPER_HAS_THREAD_HOME in "" "$CODEX_HOME"; do
        export CS_HELPER_HAS_THREAD_HOME
        status=0
        output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
        assert_eq 1 "$status" "a failed probe must stop the open (${CS_HELPER_HAS_THREAD_HOME:-vault})" || return 1
        if [ -z "$CS_HELPER_HAS_THREAD_HOME" ]; then
            assert_output_contains "$output" "Could not look for Codex conversation $old in the vault's Codex home; the binding is unchanged\\." || return 1
        else
            assert_output_contains "$output" "Could not look for Codex conversation $old in the shared Codex home $CODEX_HOME; the binding is unchanged\\." || return 1
        fi
        assert_output_contains "$output" "simulated has-thread failure" "the helper's reason reaches the terminal" || return 1
        assert_output_not_contains "$output" "stays in" "nothing is said to stay outside the vault" || return 1
        assert_not_exists "$CS_HELPER_COUNT" "no thread prepared" || return 1
        assert_not_exists "$CS_CODEX_LOG" "no CLI call" || return 1
        assert_eq "$old" "$(cat "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id")" "the binding is unchanged" || return 1
        assert_not_exists "$CS_TEST_SESSION_DIR/.cs/session.lock" "lock released" || return 1
    done
}

# r in an encrypted session: the handoff and its marker live in the vault, and
# the new thread is told where to read them. The handoff's name is the
# session's topic: it stays out of Codex's argv and the plaintext timeline.
test_r_in_an_encrypted_session_reads_the_vault_handoff() {
    _vault_fixture
    local private="$CS_TEST_SESSION_DIR/.cs/private" output status=0 kick
    # The thread the rotation leaves, kept in the vault.
    printf '%s\n' "$ROTATION_OLD_THREAD" > "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    mkdir -p "$VAULT_HOME/sessions/2026/11/16"
    : > "$VAULT_HOME/sessions/2026/11/16/rollout-2026-11-16T10-00-00-$ROTATION_OLD_THREAD.jsonl"
    mkdir -p "$private/handoffs"
    printf -- '---\nparent: %s\ncreated: 2026-10-05T10:00:00Z\npurpose: next step\nstatus: unconsumed\n---\n\n## 1. Next Step\n' \
        "$ROTATION_OLD_THREAD" > "$private/handoffs/$ROTATION_HANDOFF"
    printf '%s\n' "$ROTATION_HANDOFF" > "$private/pending-handoff"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" handoff 2>&1) || status=$?
    assert_eq 0 "$status" "handoff launch failed: $output" || return 1
    kick=$(tail -n 1 "$CS_CODEX_LOG")
    assert_output_not_contains "$kick" "$ROTATION_HANDOFF" "the topic stays out of argv" || return 1
    assert_output_contains "$kick" "^Continue from the pending rotation handoff: read the handoff in \\.cs/private/handoffs/ " \
        "the kick names the vault path" || return 1
    assert_output_contains "$kick" "consumed_by: $CS_THREAD_ID first\\.\$" "and the consumed_by line to find it by" || return 1
    jq -e --arg from "$ROTATION_OLD_THREAD" --arg to "$CS_THREAD_ID" \
        'select(.event == "rotated") | .engine == "codex" and .from == $from and .to == $to
         and .reason == "handoff" and (has("handoff") | not)' \
        "$CS_TEST_SESSION_DIR/.cs/timeline.jsonl" >/dev/null \
        || { echo "  FAIL: no rotated event for the handoff without its name"; return 1; }
    assert_eq "" "$(grep -rF "$ROTATION_HANDOFF" "$CS_TEST_SESSION_DIR/.cs/timeline.jsonl" "$CS_TEST_SESSION_DIR/.cs/local")" \
        "the handoff's name stays out of the plaintext files" || return 1
    assert_file_contains "$private/codex-instructions.md" "Read .cs/private/handoffs/$ROTATION_HANDOFF FIRST" || return 1
    [ -f "$private/codex-instructions.md" ] && [ ! -L "$private/codex-instructions.md" ] \
        || { echo "  FAIL: the context with its rotation preamble is not a regular file"; return 1; }
    assert_file_contains "$private/codex-instructions.md" 'Agent-sessions executable:' "the file holds the context as well as the preamble" || return 1
    assert_file_contains "$private/handoffs/$ROTATION_HANDOFF" "^status: consumed$" "spent" || return 1
    assert_not_exists "$private/pending-handoff" "the vault's marker is disarmed" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/handoffs" "nothing written outside the vault" || return 1
}

# The same with a flip the vault's handoff store refuses: no consumed_by line
# was written to point at, so the kick names the marker, never the file.
test_r_in_an_encrypted_session_with_a_refused_flip_names_no_handoff() {
    _vault_fixture
    local private="$CS_TEST_SESSION_DIR/.cs/private" output status=0 kick
    mkdir -p "$private/handoffs"
    printf -- '---\nparent: %s\ncreated: 2026-10-05T10:00:00Z\npurpose: next step\nstatus: unconsumed\n---\n\n## 1. Next Step\n' \
        "$ROTATION_OLD_THREAD" > "$private/handoffs/$ROTATION_HANDOFF"
    printf '%s\n' "$ROTATION_HANDOFF" > "$private/pending-handoff"
    chmod 555 "$private/handoffs"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" handoff 2>&1) || status=$?
    chmod 755 "$private/handoffs"
    assert_eq 0 "$status" "handoff launch failed: $output" || return 1
    assert_file_contains "$private/handoffs/$ROTATION_HANDOFF" "^status: unconsumed$" "the flip is refused" || return 1
    assert_file_exists "$private/pending-handoff" "the marker stays armed" || return 1
    kick=$(tail -n 1 "$CS_CODEX_LOG")
    assert_output_not_contains "$kick" "$ROTATION_HANDOFF" "the topic stays out of argv" || return 1
    assert_output_contains "$kick" "^Continue from the pending rotation handoff: read the handoff \\.cs/private/pending-handoff names, in \\.cs/private/handoffs/, first\\. " \
        "the kick names the marker" || return 1
    assert_output_contains "$kick" "will load this same handoff again" "and says the next start retries" || return 1
}

# The agent can write .cs/private, where an encrypted session's context lives.
# A link planted at the temp name cs once wrote the context through is never
# followed: the context is written to a fresh temp file and moved into place.
test_the_context_write_ignores_a_planted_temp_link() {
    _vault_fixture
    local private="$CS_TEST_SESSION_DIR/.cs/private" output status=0
    printf 'precious' > "$TEST_TMPDIR/victim"
    # launch_codex runs in a subshell of this shell, where bash's $$ is still
    # this shell's pid: the name the old "$output_file.tmp.$$" would take.
    ln -s "$TEST_TMPDIR/victim" "$private/codex-instructions.md.tmp.$$"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 0 "$status" "launch failed: $output" || return 1
    assert_eq precious "$(cat "$TEST_TMPDIR/victim")" "the file outside the session is untouched" || return 1
    [ -f "$private/codex-instructions.md" ] && [ ! -L "$private/codex-instructions.md" ] \
        || { echo "  FAIL: the context is not a regular file"; return 1; }
    assert_file_contains "$private/codex-instructions.md" 'Agent-sessions executable:' "the context is written" || return 1
}

# A link at the context's own name stops the open: cs writes nothing through
# it and names it, so the user can remove it.
test_a_linked_context_file_stops_the_open() {
    _vault_fixture
    local private="$CS_TEST_SESSION_DIR/.cs/private" output status=0
    printf 'precious' > "$TEST_TMPDIR/victim"
    ln -s "$TEST_TMPDIR/victim" "$private/codex-instructions.md"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 1 "$status" "a linked context file must stop the open" || return 1
    assert_output_contains "$output" "$private/codex-instructions.md is a link or not a regular file" "names the path" || return 1
    assert_eq precious "$(cat "$TEST_TMPDIR/victim")" "the link's target is untouched" || return 1
    assert_not_exists "$CS_CODEX_LOG" "no Codex start" || return 1
}

# The same with the link pointing at a directory outside the session: nothing
# is moved into it.
test_a_context_link_to_a_directory_stops_the_open() {
    _vault_fixture
    local private="$CS_TEST_SESSION_DIR/.cs/private" output status=0
    mkdir "$TEST_TMPDIR/outside"
    ln -s "$TEST_TMPDIR/outside" "$private/codex-instructions.md"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 1 "$status" "a context link to a directory must stop the open" || return 1
    assert_output_contains "$output" "$private/codex-instructions.md is a link or not a regular file" "names the path" || return 1
    assert_eq '' "$(ls -A "$TEST_TMPDIR/outside")" "nothing lands in the directory" || return 1
    assert_not_exists "$CS_CODEX_LOG" "no Codex start" || return 1
}

# A link swapped in for the temp file after the check cannot be staged, so the
# writer is tested where it can be: a link or a non-file at the destination is
# refused, named, and nothing reaches where it points.
test_the_write_into_place_refuses_a_link_to_a_file() {
    local dir="$TEST_TMPDIR/write" output status=0
    mkdir -p "$dir"
    printf 'precious' > "$dir/outside"
    ln -s "$dir/outside" "$dir/destination"
    output=$(printf 'context' | _codex_write_into_place "$dir/destination" 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: the write through a link to a file succeeded"; return 1; }
    assert_output_contains "$output" "$dir/destination is a link or not a regular file; cs does not write through it." \
        "names the path" || return 1
    assert_eq precious "$(cat "$dir/outside")" "the link's target is untouched" || return 1
    [ -L "$dir/destination" ] || { echo "  FAIL: the link was replaced"; return 1; }
    assert_eq "$(printf 'destination\noutside')" "$(ls -A "$dir")" "no temp file is left beside it" || return 1
}

test_the_write_into_place_refuses_a_link_to_a_directory() {
    local dir="$TEST_TMPDIR/write" output status=0
    mkdir -p "$dir/outside"
    ln -s "$dir/outside" "$dir/destination"
    output=$(printf 'context' | _codex_write_into_place "$dir/destination" 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: the write through a link to a directory succeeded"; return 1; }
    assert_output_contains "$output" "$dir/destination is a link or not a regular file; cs does not write through it." \
        "names the path" || return 1
    assert_eq '' "$(ls -A "$dir/outside")" "nothing lands in the link's directory" || return 1
    assert_eq "$(printf 'destination\noutside')" "$(ls -A "$dir")" "no temp file is left beside it" || return 1
}

# A missing destination is written with the content on stdin, trailing newlines
# kept, readable by the owner alone, and no temp file is left beside it.
test_the_write_into_place_writes_a_new_file() {
    local dir="$TEST_TMPDIR/write" status=0
    mkdir -p "$dir"
    printf 'context\n\n' | _codex_write_into_place "$dir/destination" || status=$?
    assert_eq 0 "$status" "the write failed" || return 1
    [ -f "$dir/destination" ] && [ ! -L "$dir/destination" ] \
        || { echo "  FAIL: the destination is not a regular file"; return 1; }
    assert_eq "$(printf 'context\n\nx')" "$(cat "$dir/destination"; printf x)" "the destination holds stdin" || return 1
    assert_eq 600 "$(_file_mode "$dir/destination")" "the file is private" || return 1
    assert_eq destination "$(ls -A "$dir")" "no temp file is left beside it" || return 1
}

# The rotation profile lives in CODEX_HOME, the vault home for an encrypted
# session; a link or a non-file planted at its name stops the open, named, and
# nothing is moved to where it points.
test_a_linked_rotation_profile_stops_the_open() {
    _vault_fixture
    export CS_CODEX_HELP=$'--approve-for-me\n-p, --profile <CONFIG_PROFILE_V2>'
    local profile output status=0
    mkdir -p "$VAULT_HOME" "$TEST_TMPDIR/outside"
    profile=$(CODEX_HOME="$VAULT_HOME" _codex_rotation_profile_path "$CS_TEST_SESSION_DIR") || return 1
    ln -s "$TEST_TMPDIR/outside" "$profile"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 1 "$status" "a linked rotation profile must stop the open" || return 1
    # Shown as a plain name: the vault home is reached through .cs/private, a
    # link, and the space in the session folder's name shows as _.
    assert_output_contains "$output" "${profile// /_} is a link or not a regular file" "names the path" || return 1
    assert_output_contains "$output" "Remove it; cs writes the file again at the next open." "says what to do" || return 1
    assert_eq '' "$(ls -A "$TEST_TMPDIR/outside")" "nothing lands in the link's directory" || return 1
    assert_not_exists "$CS_CODEX_LOG" "no Codex start" || return 1
}

test_mismatched_refresh_rejected() {
    local binding="$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id" output status=0
    printf 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa\n' > "$binding"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 1 "$status" "mismatched helper result must reject" || return 1
    assert_output_contains "$output" 'for bound thread' "diagnostic" || return 1
    assert_not_exists "$CS_CODEX_LOG" "no CLI call" || return 1
    assert_eq aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa "$(cat "$binding")" "binding unchanged" || return 1
}

test_cli_status_and_lock_cleanup() {
    local status=0
    export CS_CODEX_EXIT=27
    launch_codex demo "$CS_TEST_SESSION_DIR" true false > /dev/null 2>&1 || status=$?
    assert_eq 27 "$status" "preserve Codex exit status" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/session.lock" "cleanup after CLI failure" || return 1
}

test_claude_runtime_binding_isolation() {
    local output status=0
    export CLAUDE_CODE_SESSION_ID=claude-uuid CS_CLAUDE_SESSION_ID=claude-uuid
    export CS_LEAD_PID=999 CLAUDE_PID=999
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" true false 2>&1) || status=$?
    assert_eq 0 "$status" "launch failed: $output" || return 1
    assert_output_not_contains "$(cat "$CS_CODEX_ENV")" 'CLAUDE_CODE_SESSION_ID=' "no Claude runtime ID" || return 1
    assert_output_not_contains "$(cat "$CS_CODEX_ENV")" 'CS_CLAUDE_SESSION_ID=' "no CS Claude binding" || return 1
    assert_output_not_contains "$(cat "$CS_CODEX_ENV")" 'CS_LEAD_PID=999' "inherited lead marker replaced by run controller" || return 1
    assert_output_not_contains "$(cat "$CS_CODEX_ENV")" 'CLAUDE_PID=' "no Claude PID" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/claude_session_id" || return 1
}

# -finish starts the thread on the finish skill, named the way Codex takes a
# skill from the user: one argument, after the exact resume and its cwd.
test_finish_starts_the_thread_on_the_finish_skill() {
    local output status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false feature 2>&1) || status=$?
    assert_eq 0 "$status" "launch failed: $output" || return 1
    assert_eq "resume" "$(sed -n '2p' "$CS_CODEX_LOG")" "CLI resumes exact thread" || return 1
    assert_eq "$CS_TEST_SESSION_DIR" "$(sed -n '5p' "$CS_CODEX_LOG")" "CLI cwd" || return 1
    assert_eq '$finish feature' "$(sed -n '7p' "$CS_CODEX_LOG")" "the first prompt names the skill" || return 1
    assert_eq 7 "$(wc -l < "$CS_CODEX_LOG" | tr -d ' ')" "nothing after the prompt" || return 1
}

test_live_lock_blocks_launch() {
    local output status=0 lock="$CS_TEST_SESSION_DIR/.cs/session.lock"
    sleep 20 &
    local holder=$!
    printf '%s\n' "$holder" > "$lock"
    RED='' NC='' DIM=''
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    kill "$holder" 2>/dev/null || true
    wait "$holder" 2>/dev/null || true
    assert_eq 1 "$status" "live lock must reject" || return 1
    assert_output_contains "$output" 'is live' "shared lock diagnostic" || return 1
    assert_eq "$holder" "$(cat "$lock")" "rejected launch keeps owner lock" || return 1
    assert_not_exists "$CS_HELPER_COUNT" "helper not called when locked" || return 1
}

test_helper_resolved_beside_cs() {
    local output status=0
    mkdir -p "$TEST_TMPDIR/installed bin"
    cp "$CS_CODEX_THREAD_BIN" "$TEST_TMPDIR/installed bin/cs-codex-thread"
    export CS_BIN="$TEST_TMPDIR/installed bin/cs"
    unset CS_CODEX_THREAD_BIN
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" true false 2>&1) || status=$?
    assert_eq 0 "$status" "sibling helper lookup failed: $output" || return 1
    assert_eq 1 "$(wc -l < "$CS_HELPER_COUNT" | tr -d ' ')" "helper called once" || return 1
}

test_unarchive_and_actor_override() {
    local output status=0
    printf 'archived\n' > "$CS_TEST_SESSION_DIR/.cs/archived"
    export CS_ACTOR=custom-actor
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 0 "$status" "archived launch failed: $output" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/archived" "opening unarchives session" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/local/codex-instructions.md" 'narrative.custom-actor.md' || return 1
    assert_file_contains "$CS_CODEX_ENV" 'CS_ACTOR=custom-actor' "explicit actor preserved" || return 1
    unset CS_ACTOR
}

test_termination_releases_lock_and_stops_codex() {
    local launcher_script="$TEST_TMPDIR/launch.sh" child_file="$TEST_TMPDIR/codex-child"
    local lock="$CS_TEST_SESSION_DIR/.cs/session.lock" launcher child='' status=0 n
    export CS_TEST_LIB_DIR="$SCRIPT_DIR" CS_CODEX_CHILD_PID="$child_file"
    cat > "$CODEX_BIN" <<'SLEEP_CODEX'
#!/usr/bin/env bash
if [ "${1:-}" = --help ]; then
    printf '      --approve-for-me\n'
    exit 0
fi
printf '%s\n' "$$" > "$CS_CODEX_CHILD_PID"
exec sleep 30
SLEEP_CODEX
    chmod +x "$CODEX_BIN"
    cat > "$launcher_script" <<'LAUNCHER'
#!/usr/bin/env bash
set -euo pipefail
source "$CS_TEST_LIB_DIR/../lib/02-shared.sh"
source "$CS_TEST_LIB_DIR/../lib/15-lock.sh"
source "$CS_TEST_LIB_DIR/../lib/16-lifecycle.sh"
source "$CS_TEST_LIB_DIR/../lib/24-engine-adapters.sh"
source "$CS_TEST_LIB_DIR/../lib/36-context.sh"
source "$CS_TEST_LIB_DIR/../lib/40-state.sh"
source "$CS_TEST_LIB_DIR/../lib/41-bindings.sh"
source "$CS_TEST_LIB_DIR/../lib/75-launch.sh"
source "$CS_TEST_LIB_DIR/../lib/76-codex.sh"
source "$CS_TEST_LIB_DIR/../lib/76-codex-vault.sh"
source "$CS_TEST_LIB_DIR/../lib/77-codex-hooks.sh"
source "$CS_TEST_LIB_DIR/../lib/78-switch.sh"
_set_local_state() { printf '%s: %s\n' "$2" "$3" >> "$1"; }
cs_actor_slug() { printf 'test-actor\n'; }
cs_interactive() { return 1; }
warn() { printf 'Warning: %s\n' "$1" >&2; }
launch_codex demo "$CS_TEST_SESSION_DIR" true false
LAUNCHER
    /bin/bash "$launcher_script" > "$TEST_TMPDIR/launcher-output" 2>&1 &
    launcher=$!
    for ((n = 0; n < 100; n++)); do
        [ -f "$lock" ] && [ -f "$child_file" ] && break
        sleep 0.1
    done
    if [ ! -f "$lock" ] || [ ! -f "$child_file" ]; then
        kill "$launcher" 2>/dev/null || true
        wait "$launcher" 2>/dev/null || true
        echo "  FAIL: Codex child did not start: $(cat "$TEST_TMPDIR/launcher-output")"
        return 1
    fi
    child=$(cat "$child_file")
    assert_eq "$launcher" "$(cat "$lock")" "lock belongs to launch shell" || return 1
    kill -TERM "$launcher"
    wait "$launcher" 2>/dev/null || status=$?
    if [ "$status" -ne 143 ]; then
        kill "$child" 2>/dev/null || true
        assert_eq 143 "$status" "TERM exit status" || return 1
    fi
    assert_not_exists "$lock" "TERM releases lock" || return 1
    if kill -0 "$child" 2>/dev/null; then
        kill "$child" 2>/dev/null || true
        echo '  FAIL: Codex child survived launcher termination'
        return 1
    fi
}

# A launch whose automatic /clear watcher is a stand-in. The stand-in records
# its pid and run directory and, when stopped, whether the run had already
# settled (the first thing the run does after the engine call). The fake Codex
# records whether a deadline an earlier build left in the session was still
# there, writes this run's own deadline into the run directory, copies the CLI
# pid the launch wrote there beside its own, and exits a second later.
# Everything lands in $CS_TEST_PROBE; the launcher is $TEST_TMPDIR/launch.sh.
_autoclear_launch_fixture() {
    local launcher_script="$TEST_TMPDIR/launch.sh"
    export CS_TEST_LIB_DIR="$SCRIPT_DIR" CS_TEST_PROBE="$TEST_TMPDIR/probe"
    mkdir -p "$CS_TEST_PROBE"
    printf 'deadline=1\nrun=earlier\n' > "$CS_TEST_SESSION_DIR/.cs/local/codex-autoclear"
    cat > "$CODEX_BIN" <<'FAKE_CODEX'
#!/usr/bin/env bash
if [ "${1:-}" = --help ]; then
    printf '      --approve-for-me\n'
    exit 0
fi
if [ "${1:-}" = --version ]; then
    printf 'codex-cli %s\n' "$CS_CODEX_VERSION"
    exit 0
fi
source "$CS_TEST_LIB_DIR/../lib/02-shared.sh"
source "$CS_TEST_LIB_DIR/../lib/40-state.sh"
source "$CS_TEST_LIB_DIR/../lib/77-codex-hooks.sh"
touch "$CS_TEST_PROBE/codex-ran"
[ ! -e "$CS_TEST_SESSION_DIR/.cs/local/codex-autoclear" ] || touch "$CS_TEST_PROBE/saw-legacy-deadline"
run_dir=$(_codex_run_dir) || exit 0
printf '%s\n' "$run_dir" > "$CS_TEST_PROBE/run-dir"
if [ -d "$run_dir" ]; then
    printf 'deadline=1\nrun=%s\n' "$CS_RUN_ID" > "$(_codex_autoclear_file "$run_dir")"
    touch "$CS_TEST_PROBE/wrote-deadline"
    cp "$run_dir/native.pid" "$CS_TEST_PROBE/native-pid" 2>/dev/null
    echo $$ > "$CS_TEST_PROBE/codex-pid"
fi
sleep 1
FAKE_CODEX
    chmod +x "$CODEX_BIN"
    cat > "$launcher_script" <<'LAUNCHER'
#!/usr/bin/env bash
set -euo pipefail
for lib in 02-shared 15-lock 16-lifecycle 24-engine-adapters 36-context 40-state 41-bindings 75-launch 76-codex 76-codex-vault 77-codex-hooks 78-switch; do
    source "$CS_TEST_LIB_DIR/../lib/$lib.sh"
done
_set_local_state() { printf '%s: %s\n' "$2" "$3" >> "$1"; }
cs_actor_slug() { printf 'test-actor\n'; }
cs_interactive() { return 1; }
warn() { printf 'Warning: %s\n' "$1" >&2; }
# The fixture's cache lies under TMPDIR, which the real check rightly refuses.
export CS_CACHE_DIR="$CS_TEST_PROBE/cache"
_codex_run_dir_in_sandbox_root() { return 1; }
_codex_flush_input() { touch "$CS_TEST_PROBE/flushed"; }
# The terminal the pty gives the launch takes simulated input unless a test
# says it refuses.
_codex_autoclear_probe() {
    [ -n "${CS_TEST_PROBE_REFUSES:-}" ] || return 0
    printf '%s\n' "$CS_TEST_PROBE_REFUSES"
    return 1
}
eval "_real_switch_settle() $(declare -f _switch_settle | tail -n +2)"
_switch_settle() { touch "$CS_TEST_PROBE/settled"; _real_switch_settle "$@"; }
_codex_autoclear_watch() {  # session_dir, run_dir
    trap 'if [ -e "$CS_TEST_PROBE/settled" ]; then echo after; else echo before; fi > "$CS_TEST_PROBE/stopped"; exit 0' TERM
    printf '%s\n' "$2" > "$CS_TEST_PROBE/watch-dir"
    [ -z "${CS_TEST_KEYS_SENT:-}" ] || : > "$2/keys-sent"
    # bash 3.2 has no BASHPID: a child's parent is this subshell.
    sh -c 'echo $PPID' > "$CS_TEST_PROBE/watch-pid"
    while :; do sleep 0.1; done
}
launch_codex demo "$CS_TEST_SESSION_DIR" true false
if [ -s "$CS_TEST_PROBE/watch-pid" ] && kill -0 "$(cat "$CS_TEST_PROBE/watch-pid")" 2>/dev/null; then
    touch "$CS_TEST_PROBE/watcher-outlived-launch"
fi
LAUNCHER
}

# Under a terminal the watcher runs for exactly as long as Codex: started
# before it, stopped as soon as it exits and before anything else the run does
# (a switch's relaunch would otherwise get its keys), and the run directory
# with this run's deadline goes with it.
test_autoclear_watcher_lives_exactly_as_long_as_codex() {
    local launcher_script="$TEST_TMPDIR/launch.sh" watcher run_dir
    _autoclear_launch_fixture
    _pty_run /bin/bash "$launcher_script" > "$TEST_TMPDIR/launcher-output" 2>&1
    assert_file_exists "$CS_TEST_PROBE/codex-ran" "Codex ran: $(cat "$TEST_TMPDIR/launcher-output")" || return 1
    [ -s "$CS_TEST_PROBE/watch-pid" ] || { echo "  FAIL: no watcher under a terminal: $(cat "$TEST_TMPDIR/launcher-output")"; return 1; }
    watcher=$(cat "$CS_TEST_PROBE/watch-pid")
    if kill -0 "$watcher" 2>/dev/null; then
        kill "$watcher" 2>/dev/null; echo "  FAIL: the watcher outlived Codex"; return 1
    fi
    assert_not_exists "$CS_TEST_PROBE/watcher-outlived-launch" "the watcher is stopped before launch_codex returns" || return 1
    assert_eq before "$(cat "$CS_TEST_PROBE/stopped" 2>/dev/null)" \
        "the watcher is stopped as soon as Codex exits, before the run settles" || return 1
    assert_not_exists "$CS_TEST_PROBE/saw-legacy-deadline" \
        "a deadline an earlier build left in the session is gone before Codex starts" || return 1
    assert_file_exists "$CS_TEST_PROBE/wrote-deadline" "Codex found this run's directory to write its deadline in" || return 1
    run_dir=$(cat "$CS_TEST_PROBE/run-dir")
    assert_eq "$run_dir" "$(cat "$CS_TEST_PROBE/watch-dir")" "the watcher reads this run's directory" || return 1
    assert_eq "$(cat "$CS_TEST_PROBE/codex-pid")" "$(cat "$CS_TEST_PROBE/native-pid" 2>/dev/null)" \
        "the run directory names the CLI the typist must check" || return 1
    assert_not_exists "$run_dir" "this run's directory and deadline are gone once launch_codex returns" || return 1
}

# Keys the watcher typed can still be queued when Codex exits, and would run in
# the shell: the launch flushes the terminal's input then, and only then, so
# ordinary type-ahead survives every other exit.
test_the_launch_flushes_input_only_after_typing() {
    local launcher_script="$TEST_TMPDIR/launch.sh"
    _autoclear_launch_fixture
    _pty_run /bin/bash "$launcher_script" > "$TEST_TMPDIR/launcher-output" 2>&1
    assert_file_exists "$CS_TEST_PROBE/codex-ran" "Codex ran: $(cat "$TEST_TMPDIR/launcher-output")" || return 1
    assert_not_exists "$CS_TEST_PROBE/flushed" "input flushed with no keys of cs's sent" || return 1
    rm -rf "$CS_TEST_PROBE"
    _autoclear_launch_fixture
    CS_TEST_KEYS_SENT=1 _pty_run /bin/bash "$launcher_script" > "$TEST_TMPDIR/launcher-output" 2>&1
    assert_file_exists "$CS_TEST_PROBE/codex-ran" "Codex ran: $(cat "$TEST_TMPDIR/launcher-output")" || return 1
    assert_file_exists "$CS_TEST_PROBE/flushed" "keys cs sent were left in the terminal's input" || return 1
}

# A terminal that will not take simulated input gets no watcher, and the
# launch says why before Codex starts, rather than the turn promising a count.
test_a_refused_probe_starts_no_watcher_and_says_why() {
    local launcher_script="$TEST_TMPDIR/launch.sh"
    _autoclear_launch_fixture
    CS_TEST_PROBE_REFUSES="legacy_tiocsti is 0" _pty_run /bin/bash "$launcher_script" > "$TEST_TMPDIR/launcher-output" 2>&1
    assert_file_exists "$CS_TEST_PROBE/codex-ran" "Codex ran: $(cat "$TEST_TMPDIR/launcher-output")" || return 1
    assert_not_exists "$CS_TEST_PROBE/watch-pid" "a watcher started where it cannot type" || return 1
    assert_output_contains "$(cat "$TEST_TMPDIR/launcher-output")" \
        "cs: no automatic /clear after a rotation: legacy_tiocsti is 0" || return 1
}

# The refusal is kept in session.log too, where the rest of the automatic
# /clear's story is.
test_a_failed_probe_is_logged() {
    local launcher_script="$TEST_TMPDIR/launch.sh"
    _autoclear_launch_fixture
    CS_TEST_PROBE_REFUSES="legacy_tiocsti is 0" _pty_run /bin/bash "$launcher_script" > "$TEST_TMPDIR/launcher-output" 2>&1
    assert_file_exists "$CS_TEST_PROBE/codex-ran" "Codex ran: $(cat "$TEST_TMPDIR/launcher-output")" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/local/session.log" \
        "Automatic /clear is off for this run: legacy_tiocsti is 0" || return 1
}

# Without a terminal there is nothing to type into, so no watcher starts.
test_no_autoclear_watcher_without_a_terminal() {
    local launcher_script="$TEST_TMPDIR/launch.sh"
    _autoclear_launch_fixture
    /bin/bash "$launcher_script" > "$TEST_TMPDIR/launcher-output" 2>&1 < /dev/null
    assert_file_exists "$CS_TEST_PROBE/codex-ran" "Codex ran: $(cat "$TEST_TMPDIR/launcher-output")" || return 1
    assert_not_exists "$CS_TEST_PROBE/watch-pid" "no terminal, no watcher" || return 1
}

test_explicit_fresh_replaces_only_codex_binding() {
    local old_id=aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa output status=0
    printf '%s\n' "$old_id" > "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    printf 'claude_session_id: claude-old\n' > "$CS_TEST_SESSION_DIR/.cs/local/state"
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" fresh 2>&1) || status=$?
    assert_eq 0 "$status" "fresh failed: $output" || return 1
    assert_eq "$CS_THREAD_ID" "$(cat "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id")" || return 1
    assert_output_not_contains "$(cat "$CS_HELPER_ARGS")" '--thread-id' "fresh creates a native conversation" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/local/state" 'claude_session_id: claude-old' || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/pending-binding-codex.json" "acknowledged transition cleared" || return 1
    local event
    event=$(jq -c 'select(.event == "rotated")' "$CS_TEST_SESSION_DIR/.cs/timeline.jsonl")
    assert_output_contains "$event" '"engine":"codex"' "qualified lineage" || return 1
    assert_output_contains "$event" "\"from\":\"$old_id\"" "prior binding recorded" || return 1
}

test_fresh_acknowledgment_keeps_rotated_and_started_after_a_torn_tail() {
    local old_id=aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa output status=0 events
    local timeline="$CS_TEST_SESSION_DIR/.cs/timeline.jsonl"
    printf '%s\n' "$old_id" > "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    printf '{"event":"torn"' > "$timeline"

    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" fresh 2>&1) || status=$?

    assert_eq 0 "$status" "fresh acknowledgment failed: $output" || return 1
    events=$(jq -cRs '[split("\n")[] | fromjson? | select(.engine == "codex")]' "$timeline")
    assert_eq 'rotated,started' "$(jq -r 'map(.event) | join(",")' <<< "$events")" \
        "both acknowledged events remain readable after the torn record" || return 1
    assert_eq "$old_id" "$(jq -r '.[0].from' <<< "$events")" "rotation keeps the prior binding" || return 1
    assert_eq "$CS_THREAD_ID" "$(jq -r '.[0].to' <<< "$events")" "rotation records the acknowledged candidate" || return 1
    assert_eq "$CS_THREAD_ID" "$(jq -r '.[1].session_id' <<< "$events")" "the new conversation has a readable start" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/pending-binding-codex.json" \
        "durable lineage clears the transition's recovery record" || return 1
}

test_first_acknowledgment_keeps_started_after_a_torn_tail() {
    local output status=0 events timeline="$CS_TEST_SESSION_DIR/.cs/timeline.jsonl"
    printf '{"event":"torn"' > "$timeline"

    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" true false 2>&1) || status=$?

    assert_eq 0 "$status" "first acknowledgment failed: $output" || return 1
    events=$(jq -cRs '[split("\n")[] | fromjson? | select(.engine == "codex")]' "$timeline")
    assert_eq started "$(jq -r 'map(.event) | join(",")' <<< "$events")" \
        "a first start remains readable without a rotation to terminate the torn record" || return 1
    assert_eq "$CS_THREAD_ID" "$(jq -r '.[0].session_id' <<< "$events")" "the acknowledged thread is recorded" || return 1
    assert_eq fresh "$(jq -r '.[0].source' <<< "$events")" "the event identifies a fresh conversation" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/pending-binding-codex.json" \
        "the durable start clears the transition's recovery record" || return 1
}

test_resume_acknowledgment_keeps_started_after_a_torn_tail() {
    local output status=0 events timeline="$CS_TEST_SESSION_DIR/.cs/timeline.jsonl"
    printf '%s\n' "$CS_THREAD_ID" > "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    printf '{"event":"torn"' > "$timeline"

    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?

    assert_eq 0 "$status" "resume acknowledgment failed: $output" || return 1
    events=$(jq -cRs '[split("\n")[] | fromjson? | select(.engine == "codex")]' "$timeline")
    assert_eq started "$(jq -r 'map(.event) | join(",")' <<< "$events")" \
        "a resumed start remains readable after the torn record" || return 1
    assert_eq "$CS_THREAD_ID" "$(jq -r '.[0].session_id' <<< "$events")" "the resumed thread is recorded" || return 1
    assert_eq resume "$(jq -r '.[0].source' <<< "$events")" "the event identifies a resumed conversation" || return 1
}

_assert_timeline_failure_keeps_pending_binding() {  # previous native id, or empty for first open
    local previous="$1" output status=0 outside="$TEST_TMPDIR/outside-timeline.jsonl"
    local pending="$CS_TEST_SESSION_DIR/.cs/local/pending-binding-codex.json"
    if [ -n "$previous" ]; then
        printf '%s\n' "$previous" > "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    fi
    printf '{"event":"outside"' > "$outside"
    ln -s "$outside" "$CS_TEST_SESSION_DIR/.cs/timeline.jsonl"

    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" fresh 2>&1) || status=$?

    assert_eq 1 "$status" "refused lineage append must fail acknowledgment: $output" || return 1
    assert_output_contains "$output" 'prior transition remains recoverable' "the failure explains recovery" || return 1
    assert_file_exists "$pending" "the transition remains available for recovery" || return 1
    assert_eq "$previous" "$(jq -r '.previous_id' "$pending")" "recovery preserves the previous binding" || return 1
    assert_eq "$CS_THREAD_ID" "$(jq -r '.candidate_id' "$pending")" "recovery records the acknowledged candidate" || return 1
    assert_eq '{"event":"outside"' "$(cat "$outside")" "neither repair nor append writes through the link" || return 1
    assert_not_exists "$CS_CODEX_LOG" "the interactive CLI waits for durable acknowledgment" || return 1
}

test_refused_rotated_append_keeps_the_pending_binding() {
    _assert_timeline_failure_keeps_pending_binding aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa
}

test_refused_started_append_keeps_the_pending_binding() {
    _assert_timeline_failure_keeps_pending_binding ""
}

test_failed_fresh_preserves_codex_binding() {
    local old_id=aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa output status=0
    printf '%s\n' "$old_id" > "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    export CS_HELPER_EXIT=12
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" fresh 2>&1) || status=$?
    assert_eq 12 "$status" "failed create preserves helper failure status" || return 1
    assert_eq "$old_id" "$(cat "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id")" "prior conversation recoverable" || return 1
    assert_not_exists "$CS_CODEX_LOG" "invalid preparation prevents native launch" || return 1
}

test_resume_without_binding_does_not_create() {
    local output status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" resume 2>&1) || status=$?
    assert_eq 1 "$status" "missing resume must reject" || return 1
    assert_output_contains "$output" 'no recorded Codex conversation' || return 1
    assert_not_exists "$CS_HELPER_COUNT" "no native create on resume" || return 1
}

# A bound Codex thread and a handoff the rotate skill wrote and armed.
ROTATION_OLD_THREAD=99999999-9999-4999-8999-999999999999
ROTATION_HANDOFF=2026-10-05-next-step.md
_rotation_fixture() {  # handoff status
    printf '%s\n' "$ROTATION_OLD_THREAD" > "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    mkdir -p "$CS_TEST_SESSION_DIR/.cs/handoffs"
    printf -- '---\nparent: %s\ncreated: 2026-10-05T10:00:00Z\npurpose: next step\nstatus: %s\n---\n\n## 1. Next Step\n' \
        "$ROTATION_OLD_THREAD" "$1" > "$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF"
    printf '%s\n' "$ROTATION_HANDOFF" > "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff"
}

# Launch interactively, answering the prompt with one key.
_launch_answering() {  # key, [intent]
    cs_interactive() { return 0; }
    launch_codex demo "$CS_TEST_SESSION_DIR" false false "" "${2:-auto}" <<< "$1"
}

# r at launch is Codex's other way into a rotation (the first is /clear): a
# fresh thread whose launch context carries the handoff, started with a kick
# so it acts without waiting for a message.
test_r_starts_a_thread_from_the_rotation_handoff() {
    _rotation_fixture unconsumed
    local output status=0 h="$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF"
    output=$(_launch_answering r 2>&1) || status=$?
    assert_eq 0 "$status" "r launch failed: $output" || return 1
    assert_output_contains "$output" "Rotation handoff pending:" || return 1
    assert_output_contains "$output" "from handoff" "the prompt offers r" || return 1
    assert_eq "$CS_THREAD_ID" "$(cat "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id")" "bound to the new thread" || return 1
    assert_output_not_contains "$(cat "$CS_HELPER_ARGS")" '--thread-id' "r creates a thread" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/local/codex-instructions.md" "Read .cs/handoffs/$ROTATION_HANDOFF FIRST" \
        "the new thread's context names the handoff" || return 1
    assert_eq "Continue from the pending rotation handoff: read .cs/handoffs/$ROTATION_HANDOFF first." \
        "$(sed -n '7p' "$CS_CODEX_LOG")" "codex resume gets the kick as its starting prompt" || return 1
    assert_file_contains "$h" "^status: consumed$" || return 1
    assert_file_contains "$h" "^consumed_by: $CS_THREAD_ID$" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff" || return 1
    jq -e --arg from "$ROTATION_OLD_THREAD" --arg to "$CS_THREAD_ID" --arg h "$ROTATION_HANDOFF" \
        'select(.event == "rotated") | .engine == "codex" and .from == $from and .to == $to
         and .reason == "handoff" and .handoff == $h' \
        "$CS_TEST_SESSION_DIR/.cs/timeline.jsonl" >/dev/null || { echo "  FAIL: rotated lineage missing"; return 1; }
}

# r with a flip the store refuses: the thread still starts from the handoff,
# but the marker stays armed so the next start or /clear retries it, and the
# terminal and the kick both name the store's refusal.
test_r_with_a_refused_flip_keeps_the_marker_and_says_so() {
    _rotation_fixture unconsumed
    local output status=0 h="$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF" kick
    chmod 555 "$CS_TEST_SESSION_DIR/.cs/handoffs"
    output=$(_launch_answering r 2>&1) || status=$?
    chmod 755 "$CS_TEST_SESSION_DIR/.cs/handoffs"
    assert_eq 0 "$status" "r launch failed: $output" || return 1
    assert_file_contains "$h" "^status: unconsumed$" "the handoff stays unconsumed" || return 1
    assert_file_exists "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff" "the marker stays armed" || return 1
    assert_output_contains "$output" "could not mark .cs/handoffs/$ROTATION_HANDOFF consumed: mktemp: .*Permission denied" \
        "the terminal names the refusal" || return 1
    kick=$(sed -n '7,$p' "$CS_CODEX_LOG")
    assert_output_contains "$kick" "^Continue from the pending rotation handoff: read .cs/handoffs/$ROTATION_HANDOFF first\\. " \
        "the kick still starts from the handoff" || return 1
    assert_output_contains "$kick" "could not mark .cs/handoffs/$ROTATION_HANDOFF consumed: mktemp: " \
        "the kick tells the new thread" || return 1
    assert_output_contains "$kick" "will load this same handoff again" || return 1
}

# A switch's --resume spends the armed handoff for the resumed conversation.
# A flip the store refuses keeps the marker, and the first message says why.
test_switch_resume_with_a_refused_flip_keeps_the_marker() {
    _rotation_fixture unconsumed
    local out h="$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF"
    chmod 555 "$CS_TEST_SESSION_DIR/.cs/handoffs"
    out=$(got=""; _cs_switched_from=claude _switch_resume_handoff "$CS_TEST_SESSION_DIR" "$CS_THREAD_ID" got 2>&1
        printf '\nPROMPT=%s' "$got")
    chmod 755 "$CS_TEST_SESSION_DIR/.cs/handoffs"
    assert_file_contains "$h" "^status: unconsumed$" "the handoff stays unconsumed" || return 1
    assert_file_exists "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff" "the marker stays armed" || return 1
    assert_output_contains "${out%%PROMPT=*}" "could not mark .cs/handoffs/$ROTATION_HANDOFF consumed: mktemp: .*Permission denied" \
        "the terminal names the refusal" || return 1
    assert_output_contains "${out#*PROMPT=}" "Read .cs/handoffs/$ROTATION_HANDOFF first" "the resume still carries the handoff" || return 1
    assert_output_contains "${out#*PROMPT=}" "will load this same handoff again" "the first message says the next start retries" || return 1
}

# An encrypted session keeps the handoff's name, its topic, out of argv: with
# no consumed_by line written, the message points at the marker instead.
test_switch_resume_in_an_encrypted_session_with_a_refused_flip_names_no_handoff() {
    local private="$CS_TEST_SESSION_DIR/.cs/private" out prompt_text
    mkdir -p "$private/handoffs"
    printf -- '---\nparent: %s\ncreated: 2026-10-05T10:00:00Z\npurpose: next step\nstatus: unconsumed\n---\n\n## 1. Next Step\n' \
        "$ROTATION_OLD_THREAD" > "$private/handoffs/$ROTATION_HANDOFF"
    printf '%s\n' "$ROTATION_HANDOFF" > "$private/pending-handoff"
    chmod 555 "$private/handoffs"
    out=$(got=""; _cs_switched_from=claude _switch_resume_handoff "$CS_TEST_SESSION_DIR" "$CS_THREAD_ID" got 2>&1
        printf '\nPROMPT=%s' "$got")
    chmod 755 "$private/handoffs"
    prompt_text=${out#*PROMPT=}
    assert_file_contains "$private/handoffs/$ROTATION_HANDOFF" "^status: unconsumed$" || return 1
    assert_file_exists "$private/pending-handoff" "the marker stays armed" || return 1
    assert_output_not_contains "$prompt_text" "next-step" "the topic stays out of argv" || return 1
    assert_output_not_contains "$prompt_text" "consumed_by: $CS_THREAD_ID" "no consumed_by line exists to point at" || return 1
    assert_output_contains "$prompt_text" "the handoff .cs/private/pending-handoff names" || return 1
    assert_output_contains "$prompt_text" "will load this same handoff again" || return 1
}

# n starts fresh without the handoff, and must disarm the marker, or an
# unrelated /clear later would load a handoff the user just passed on.
test_n_starts_fresh_and_leaves_the_handoff_pending() {
    _rotation_fixture unconsumed
    local output status=0
    output=$(_launch_answering n 2>&1) || status=$?
    assert_eq 0 "$status" "n launch failed: $output" || return 1
    assert_eq "$CS_THREAD_ID" "$(cat "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id")" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff" "n disarms" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF" "^status: unconsumed$" || return 1
    assert_file_not_contains "$CS_TEST_SESSION_DIR/.cs/local/codex-instructions.md" "Conversation Rotation" || return 1
    assert_eq 6 "$(wc -l < "$CS_CODEX_LOG" | tr -d ' ')" "no kick" || return 1
}

test_d_discards_the_handoff_then_resumes() {
    _rotation_fixture unconsumed
    export CS_THREAD_ID="$ROTATION_OLD_THREAD"
    local output status=0
    output=$(_launch_answering d 2>&1) || status=$?
    assert_eq 0 "$status" "d launch failed: $output" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF" "^status: discarded$" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff" || return 1
    assert_eq "$ROTATION_OLD_THREAD" "$(sed -n '3p' "$CS_CODEX_LOG")" "resumes the bound thread" || return 1
    assert_eq 6 "$(wc -l < "$CS_CODEX_LOG" | tr -d ' ')" "no kick" || return 1
}

# Claude's fresh launch consumes an armed marker at SessionStart; an explicit
# Codex --fresh does the same through the launch.
test_explicit_fresh_continues_an_armed_rotation() {
    _rotation_fixture unconsumed
    local output status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" fresh 2>&1) || status=$?
    assert_eq 0 "$status" "fresh launch failed: $output" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF" "^consumed_by: $CS_THREAD_ID$" || return 1
    assert_output_contains "$(sed -n '7p' "$CS_CODEX_LOG")" "$ROTATION_HANDOFF" "kicked from the handoff" || return 1
}

test_failed_direct_rotation_launches_restore_the_handoff_for_retry() {
    local intent output status h="$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF"
    # An older conversation's log entry must not count as this one starting.
    printf 'Earlier - Session started (source: resume, ID: old)\n' > "$CS_TEST_SESSION_DIR/.cs/local/session.log"
    for intent in handoff fresh auto; do
        _rotation_fixture unconsumed
        export CS_THREAD_ID=12345678-1234-1234-1234-123456789abc CS_CODEX_EXIT=27
        status=0
        output=$(_launch_answering r "$intent" 2>&1) || status=$?
        assert_eq 27 "$status" "$intent preserves CLI failure: $output" || return 1
        assert_file_contains "$h" '^status: unconsumed$' "$intent restores the handoff" || return 1
        assert_file_not_contains "$h" '^consumed_by:' || return 1
        assert_eq "$ROTATION_HANDOFF" "$(cat "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff")" || return 1
        assert_not_exists "$CS_TEST_SESSION_DIR/.cs/session.lock" || return 1

        export CS_THREAD_ID=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa CS_CODEX_EXIT=0
        status=0
        output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" handoff 2>&1) || status=$?
        assert_eq 0 "$status" "$intent can retry --from-handoff: $output" || return 1
        assert_file_contains "$h" "^consumed_by: $CS_THREAD_ID$" || return 1
        assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff" || return 1
    done
}

test_direct_rotation_that_started_then_failed_keeps_the_handoff_consumed() {
    _rotation_fixture unconsumed
    export CS_CODEX_START=1 CS_CODEX_EXIT=27
    local output status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" handoff 2>&1) || status=$?
    assert_eq 27 "$status" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/local/session.log" "Session started.*$CS_THREAD_ID" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF" "^consumed_by: $CS_THREAD_ID$" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff" || return 1
    assert_output_not_contains "$output" 'restored for retry' || return 1
}

# A reinstall keeps the user's matcher on the group cs's hook sits in. With
# `clear` there, the hook never sees a launch's `resume` start, so the log
# says nothing; the thread's own history shows the turn that ran.
test_direct_rotation_that_ran_behind_a_clear_only_hook_keeps_the_handoff_consumed() {
    _rotation_fixture unconsumed
    export CODEX_HOME="$TEST_TMPDIR/codex-home"
    mkdir -p "$CODEX_HOME"
    jq -n '{hooks: {SessionStart: [{matcher: "clear", hooks: [
        {type: "command", command: "/user/on-clear"},
        {type: "command", command: "/old/cs -codex-hook session-start"}]}]}}' > "$CODEX_HOME/hooks.json"
    _codex_hooks_register "$CODEX_HOME" "$(_codex_hook_command "$CS_BIN")" || return 1
    assert_eq clear "$(jq -r '.hooks.SessionStart[0].matcher' "$CODEX_HOME/hooks.json")" "(fixture) the matcher stays" || return 1
    export CS_CODEX_TURN=1 CS_CODEX_EXIT=27
    local output status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" handoff 2>&1) || status=$?
    assert_eq 27 "$status" || return 1
    assert_file_not_contains "$CS_TEST_SESSION_DIR/.cs/local/session.log" "$CS_THREAD_ID" \
        "(fixture) the matcher keeps the start out of the log" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF" "^consumed_by: $CS_THREAD_ID$" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff" || return 1
    assert_output_not_contains "$output" 'restored for retry' || return 1
}

# The same group without the matcher runs cs's hook on the launch's start, so
# the fake's dispatch is what keeps it out above.
test_direct_rotation_that_ran_behind_an_unfiltered_hook_logs_its_start() {
    _rotation_fixture unconsumed
    export CODEX_HOME="$TEST_TMPDIR/codex-home"
    mkdir -p "$CODEX_HOME"
    _codex_hooks_register "$CODEX_HOME" "$(_codex_hook_command "$CS_BIN")" || return 1
    export CS_CODEX_TURN=1 CS_CODEX_EXIT=27
    local output status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" handoff 2>&1) || status=$?
    assert_eq 27 "$status" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/local/session.log" "Session started (source: resume, ID: $CS_THREAD_ID)" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF" "^consumed_by: $CS_THREAD_ID$" || return 1
}

# A thread whose history cannot be read, before the CLI or after it, proves
# nothing either way, so the handoff stays with the thread that took it.
test_failed_rotation_with_unreadable_thread_history_keeps_the_handoff_consumed() {
    local from output status
    for from in 1 2; do
        _rotation_fixture unconsumed
        rm -f "$CS_HELPER_TURN_CALLS"
        export CS_HELPER_TURN_FAIL_FROM="$from" CS_CODEX_EXIT=27
        status=0
        output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" handoff 2>&1) || status=$?
        assert_eq 27 "$status" || return 1
        # With no mark from before, the history after is not asked.
        assert_eq "$from" "$(wc -l < "$CS_HELPER_TURN_CALLS" | tr -d ' ')" "reads up to the one that fails" || return 1
        assert_file_contains "$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF" "^consumed_by: $CS_THREAD_ID$" \
            "read $from fails: the handoff stays consumed" || return 1
        assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff" || return 1
        assert_output_not_contains "$output" 'restored for retry' || return 1
    done
}

test_failed_direct_rotation_preserves_a_newer_pending_handoff() {
    _rotation_fixture unconsumed
    export CS_CODEX_NEW_HANDOFF=2026-10-13-newer.md CS_CODEX_EXIT=27
    local output status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" handoff 2>&1) || status=$?
    assert_eq 27 "$status" || return 1
    assert_eq "$CS_CODEX_NEW_HANDOFF" "$(cat "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff")" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF" "^consumed_by: $CS_THREAD_ID$" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/handoffs/$CS_CODEX_NEW_HANDOFF" '^status: unconsumed$' || return 1
}

# The scoped profile is written before a thread is bound or a handoff spent,
# so a Codex home that refuses it leaves both for the retry.
_refused_profile_spends_nothing() {
    local intent output status
    local binding="$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    local h="$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF"
    for intent in handoff fresh; do
        _rotation_fixture unconsumed
        status=0
        output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" "$intent" 2>&1) || status=$?
        assert_eq 1 "$status" "$intent: $output" || return 1
        assert_output_contains "$output" 'Could not prepare the scoped Codex model profile' || return 1
        assert_file_contains "$h" '^status: unconsumed$' "$intent keeps the handoff" || return 1
        assert_file_not_contains "$h" '^consumed_by:' || return 1
        assert_eq "$ROTATION_HANDOFF" "$(cat "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff" 2>/dev/null)" "$intent keeps the marker" || return 1
        assert_eq "$ROTATION_OLD_THREAD" "$(cat "$binding")" "$intent keeps the binding" || return 1
        assert_not_exists "$CS_HELPER_COUNT" "$intent prepares no thread" || return 1
        assert_not_exists "$CS_CODEX_LOG" "$intent starts no CLI" || return 1
        assert_not_exists "$CS_TEST_SESSION_DIR/.cs/session.lock" || return 1
    done
    # A fresh start with nothing armed binds nothing either.
    rm -f "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff" "$h"
    status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" fresh 2>&1) || status=$?
    assert_eq 1 "$status" "fresh: $output" || return 1
    assert_eq "$ROTATION_OLD_THREAD" "$(cat "$binding")" "fresh keeps the binding" || return 1
    assert_not_exists "$CS_HELPER_COUNT" "fresh prepares no thread" || return 1
    assert_not_exists "$CS_CODEX_LOG" "fresh starts no CLI" || return 1
}

test_a_refused_rotation_profile_spends_nothing() {
    export CS_CODEX_HELP=$'--approve-for-me\n-p, --profile <CONFIG_PROFILE_V2>'
    local status=0
    mkdir -p "$HOME/.codex" && chmod 500 "$HOME/.codex"
    _refused_profile_spends_nothing || status=$?
    chmod 700 "$HOME/.codex"
    return "$status"
}

# Unattended or explicit resume never takes the rotation, so the marker goes.
test_resume_disarms_an_armed_rotation() {
    _rotation_fixture unconsumed
    export CS_THREAD_ID="$ROTATION_OLD_THREAD"
    local output status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 0 "$status" "resume failed: $output" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff" || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF" "^status: unconsumed$" || return 1
    assert_eq 6 "$(wc -l < "$CS_CODEX_LOG" | tr -d ' ')" "no kick" || return 1
}


test_startup_refreshes_the_memory_index_on_fresh_and_resume() {
    mkdir -p "$CS_TEST_SESSION_DIR/.cs/memory"
    printf 'memory at fresh start\n' > "$CS_TEST_SESSION_DIR/.cs/memory/MEMORY.md"
    launch_codex demo "$CS_TEST_SESSION_DIR" true false >/dev/null || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/local/codex-instructions.md" 'memory at fresh start' || return 1
    printf 'memory after edit\n' > "$CS_TEST_SESSION_DIR/.cs/memory/MEMORY.md"
    launch_codex demo "$CS_TEST_SESSION_DIR" false false >/dev/null || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/local/codex-instructions.md" 'memory after edit' || return 1
}

_codex_brief_seed() {
    SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    mkdir -p "$SESSIONS_ROOT/.spawn"
    export CS_SPAWN_TOKEN=0123456789abcdef0123456789abcdef
    printf '%s\n\n%s\n%s\n' "$CS_SPAWN_TOKEN" "$SPAWN_BRIEF_MARK" 'Implement the test feature' \
        > "$SESSIONS_ROOT/.spawn/demo.seed"
}

# A seed that starts an unattended run needs Claude: a Codex open refuses it
# before it writes or queues anything, and puts the seed back for a Claude
# open.
test_codex_open_refuses_an_unattended_seed_and_keeps_it() {
    local output status=0
    _codex_brief_seed
    printf '%s\nboss\n%s\n%s\n%s\n' "$CS_SPAWN_TOKEN" "$SPAWN_UNATTENDED_MARK" "$SPAWN_BRIEF_MARK" \
        'Implement the test feature' > "$SESSIONS_ROOT/.spawn/demo.seed"
    # A subshell, not a command substitution: bash 3.2 runs the EXIT trap
    # of a command substitution after the launch's locals are gone, so the
    # run's cleanup there would not see the run and put nothing back, where
    # cs itself (a script's top level) does.
    ( launch_codex demo "$CS_TEST_SESSION_DIR" true false ) > "$TEST_TMPDIR/open.out" 2>&1 || status=$?
    output=$(cat "$TEST_TMPDIR/open.out")
    assert_eq 1 "$status" "the open is refused: $output" || return 1
    assert_output_contains "$output" "starts an unattended run, which runs only under Claude, and this open runs codex" || return 1
    assert_output_contains "$output" "cs demo --engine claude" "it names the open that takes the run" || return 1
    assert_file_exists "$SESSIONS_ROOT/.spawn/demo.seed" "the seed stays staged" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/brief.md" "no brief is written" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/queue.state" "nothing is armed" || return 1
    assert_not_exists "$CS_CODEX_LOG" "codex never starts"
}

# An unattended seed staged for another window is not offered to a Codex
# open, whose yes would only be refused: it is left staged for a Claude open
# before any preview or question, and the Codex open goes on without it.
test_codex_open_leaves_a_foreign_unattended_seed_staged_without_asking() {
    local output status=0
    _codex_brief_seed
    printf '%s\nboss\n%s\n%s\n%s\n' "fedcba9876543210fedcba9876543210" "$SPAWN_UNATTENDED_MARK" "$SPAWN_BRIEF_MARK" \
        'Implement the test feature' > "$SESSIONS_ROOT/.spawn/demo.seed"
    ( launch_codex demo "$CS_TEST_SESSION_DIR" true false ) > "$TEST_TMPDIR/open.out" 2>&1 || status=$?
    output=$(cat "$TEST_TMPDIR/open.out")
    assert_eq 0 "$status" "the open goes on: $output" || return 1
    assert_output_contains "$output" "Spawn seed left staged: $SESSIONS_ROOT/.spawn/demo.seed starts an unattended run, which runs only under Claude; open it with cs demo --engine claude to take it" || return 1
    assert_output_not_contains "$output" "A spawn seed is staged" "no preview" || return 1
    assert_output_not_contains "$output" "bypassPermissions" "nothing says claude starts" || return 1
    assert_output_not_contains "$output" "Take the seed" "nothing is asked" || return 1
    assert_file_exists "$SESSIONS_ROOT/.spawn/demo.seed" "the seed stays staged" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/brief.md" "no brief is written" || return 1
}

test_codex_task_seed_arms_the_queue_and_submits_the_kickoff() {
    _codex_brief_seed
    printf '%s\nboss\nfirst task\nsecond task\n' "$CS_SPAWN_TOKEN" > "$SESSIONS_ROOT/.spawn/demo.seed"
    export CS_CODEX_TURN=1
    launch_codex demo "$CS_TEST_SESSION_DIR" true false >/dev/null || return 1
    assert_output_contains "$(cat "$CS_CODEX_LOG")" 'Your walk-away queue is armed with 2 task(s)' || return 1
    assert_eq armed "$(cat "$CS_TEST_SESSION_DIR/.cs/local/queue.state")" || return 1
    assert_eq $'first task\nsecond task' "$(cat "$CS_TEST_SESSION_DIR/.cs/local/queue/"*)" || return 1
    assert_eq boss "$(cat "$CS_TEST_SESSION_DIR/.cs/local/spawned-by")" || return 1
    assert_not_exists "$SESSIONS_ROOT/.spawn/demo.seed"
}

test_codex_spawn_acknowledges_a_started_brief_and_never_replays_it() {
    _codex_brief_seed
    export CS_CODEX_TURN=1
    launch_codex demo "$CS_TEST_SESSION_DIR" true false >/dev/null || return 1
    assert_file_contains "$CS_TEST_SESSION_DIR/.cs/brief.md" 'Implement the test feature' || return 1
    assert_output_contains "$(cat "$CS_CODEX_LOG")" 'Your brief is .cs/brief.md: read it first.' || return 1
    assert_not_exists "$SESSIONS_ROOT/.spawn/demo.seed" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/spawn-kick.json" 'native turn acknowledges kickoff' || return 1
    export CS_CODEX_TURN=0
    launch_codex demo "$CS_TEST_SESSION_DIR" false false >/dev/null || return 1
    assert_eq 6 "$(wc -l < "$CS_CODEX_LOG" | tr -d ' ')" 'reopen has no kickoff' || return 1
}

test_failed_codex_spawn_retains_the_kickoff_until_a_turn_starts() {
    _codex_brief_seed
    export CS_CODEX_EXIT=9
    local status=0
    launch_codex demo "$CS_TEST_SESSION_DIR" true false >/dev/null 2>&1 || status=$?
    assert_eq 9 "$status" || return 1
    assert_file_exists "$CS_TEST_SESSION_DIR/.cs/local/spawn-kick.json" || return 1
    export CS_CODEX_EXIT=0 CS_CODEX_TURN=1
    launch_codex demo "$CS_TEST_SESSION_DIR" false false >/dev/null || return 1
    assert_output_contains "$(cat "$CS_CODEX_LOG")" 'Your brief is .cs/brief.md: read it first.' || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/spawn-kick.json" || return 1
}

test_a_brief_that_started_before_failure_is_not_replayed() {
    _codex_brief_seed
    export CS_CODEX_EXIT=9 CS_CODEX_TURN=1
    local status=0
    launch_codex demo "$CS_TEST_SESSION_DIR" true false >/dev/null 2>&1 || status=$?
    assert_eq 9 "$status" || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/spawn-kick.json" || return 1
    export CS_CODEX_EXIT=0 CS_CODEX_TURN=0
    launch_codex demo "$CS_TEST_SESSION_DIR" false false >/dev/null || return 1
    assert_eq 6 "$(wc -l < "$CS_CODEX_LOG" | tr -d ' ')" || return 1
}

test_ambiguous_spawn_history_stops_replay_and_keeps_the_receipt() {
    _codex_brief_seed
    export CS_CODEX_EXIT=9 CS_HELPER_TURN_FAIL_FROM=2
    launch_codex demo "$CS_TEST_SESSION_DIR" true false >/dev/null 2>&1 || true
    assert_file_exists "$CS_TEST_SESSION_DIR/.cs/local/spawn-kick.json" || return 1
    rm -f "$CS_CODEX_LOG"
    local status=0 out
    out=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false 2>&1) || status=$?
    assert_eq 1 "$status" || return 1
    assert_output_contains "$out" 'Cannot confirm whether the spawn brief started' || return 1
    assert_not_exists "$CS_CODEX_LOG" 'ambiguous kickoff never reaches CLI' || return 1
}

test_spawn_receipt_recovers_after_an_interrupted_launcher() {
    printf '%s\n' "$CS_THREAD_ID" > "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    jq -cn --arg thread "$CS_THREAD_ID" '{prompt:"read brief and begin", attempted:true, thread:$thread, turn_before:"turn "}' \
        > "$CS_TEST_SESSION_DIR/.cs/local/spawn-kick.json"
    printf 'turn-from-interrupted-launch\n' > "$CS_CODEX_TURNS"
    launch_codex demo "$CS_TEST_SESSION_DIR" false false >/dev/null || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/spawn-kick.json" || return 1
    assert_eq 6 "$(wc -l < "$CS_CODEX_LOG" | tr -d ' ')" || return 1
}

run_test test_startup_refreshes_the_memory_index_on_fresh_and_resume
run_test test_codex_spawn_acknowledges_a_started_brief_and_never_replays_it
run_test test_codex_task_seed_arms_the_queue_and_submits_the_kickoff
run_test test_codex_open_refuses_an_unattended_seed_and_keeps_it
run_test test_codex_open_leaves_a_foreign_unattended_seed_staged_without_asking
run_test test_failed_codex_spawn_retains_the_kickoff_until_a_turn_starts
run_test test_a_brief_that_started_before_failure_is_not_replayed
run_test test_ambiguous_spawn_history_stops_replay_and_keeps_the_receipt
run_test test_spawn_receipt_recovers_after_an_interrupted_launcher

test_an_owned_codex_spawn_bypasses_the_interactive_resume_menu() (
    _codex_brief_seed
    printf '%s\n' "$CS_THREAD_ID" > "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id"
    cs_interactive() { return 0; }
    local out status=0
    out=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false </dev/null 2>&1) || status=$?
    assert_eq 0 "$status" "spawn must not wait on the resume menu: $out" || return 1
    assert_output_contains "$(cat "$CS_CODEX_LOG")" 'Your brief is .cs/brief.md' || return 1
)

run_test test_an_owned_codex_spawn_bypasses_the_interactive_resume_menu

test_spawn_retries_one_transient_native_history_read() {
    _codex_brief_seed
    export CS_CODEX_TURN=1 CS_HELPER_TURN_FAIL_ONCE=1
    launch_codex demo "$CS_TEST_SESSION_DIR" true false >/dev/null || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/spawn-kick.json" || return 1
    assert_eq 3 "$(wc -l < "$CS_HELPER_TURN_CALLS" | tr -d ' ')" 'one retry, then acknowledgement' || return 1
}

run_test test_spawn_retries_one_transient_native_history_read

# A finish that takes the open after a kickoff ran no turn leaves the brief
# pending: the finish's turn is not the brief's, so the next open sends it.
test_a_finish_between_a_failed_kickoff_and_its_retry_leaves_the_brief_pending() {
    _codex_brief_seed
    export CS_CODEX_EXIT=9
    launch_codex demo "$CS_TEST_SESSION_DIR" true false >/dev/null 2>&1 || true
    assert_file_exists "$CS_TEST_SESSION_DIR/.cs/local/spawn-kick.json" || return 1
    export CS_CODEX_EXIT=0 CS_CODEX_TURN=1
    launch_codex demo "$CS_TEST_SESSION_DIR" false false other-feature >/dev/null 2>&1 || return 1
    assert_eq '$finish other-feature' "$(sed -n '7p' "$CS_CODEX_LOG")" 'the finish takes the open' || return 1
    launch_codex demo "$CS_TEST_SESSION_DIR" false false >/dev/null 2>&1 || return 1
    assert_output_contains "$(cat "$CS_CODEX_LOG")" 'Your brief is .cs/brief.md: read it first.' \
        'the next open sends the brief' || return 1
    assert_not_exists "$CS_TEST_SESSION_DIR/.cs/local/spawn-kick.json" || return 1
}

run_test test_a_finish_between_a_failed_kickoff_and_its_retry_leaves_the_brief_pending

# A receipt whose history cannot be read stops the open before it binds a
# thread or spends the rotation handoff, so --from-handoff can be retried.
test_unreadable_spawn_history_leaves_the_rotation_handoff_for_retry() {
    _rotation_fixture unconsumed
    local h="$CS_TEST_SESSION_DIR/.cs/handoffs/$ROTATION_HANDOFF" output status=0
    jq -cn --arg thread "$ROTATION_OLD_THREAD" \
        '{prompt: "read brief and begin", attempted: true, thread: $thread, turn_before: "turn "}' \
        > "$CS_TEST_SESSION_DIR/.cs/local/spawn-kick.json"
    export CS_HELPER_TURN_FAIL_FROM=1
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" handoff 2>&1) || status=$?
    assert_eq 1 "$status" "$output" || return 1
    assert_output_contains "$output" 'Cannot confirm whether the spawn brief started' || return 1
    assert_not_exists "$CS_CODEX_LOG" 'Codex never starts' || return 1
    assert_file_contains "$h" '^status: unconsumed$' 'the handoff is not spent' || return 1
    assert_eq "$ROTATION_HANDOFF" "$(cat "$CS_TEST_SESSION_DIR/.cs/local/pending-handoff" 2>/dev/null)" \
        'the handoff stays armed' || return 1
    assert_eq "$ROTATION_OLD_THREAD" "$(cat "$CS_TEST_SESSION_DIR/.cs/local/codex-thread-id")" \
        'no new thread is bound' || return 1
    export CS_HELPER_TURN_FAIL_FROM=0
    status=0
    output=$(launch_codex demo "$CS_TEST_SESSION_DIR" false false "" handoff 2>&1) || status=$?
    assert_eq 0 "$status" "--from-handoff retries once history reads: $output" || return 1
    assert_eq "Continue from the pending rotation handoff: read .cs/handoffs/$ROTATION_HANDOFF first." \
        "$(sed -n '7p' "$CS_CODEX_LOG")" 'the retry continues from the handoff' || return 1
    assert_file_contains "$h" "^consumed_by: $CS_THREAD_ID$" || return 1
    assert_eq false "$(jq -r .attempted "$CS_TEST_SESSION_DIR/.cs/local/spawn-kick.json")" \
        'the brief waits for a later open' || return 1
}

run_test test_unreadable_spawn_history_leaves_the_rotation_handoff_for_retry

echo 'Codex launch tests'
run_test test_unsupported_codex_first_open_does_not_prepare_a_thread
run_test test_unsupported_codex_preserves_bound_launches_and_handoffs
run_test test_failed_codex_help_cannot_advertise_compatibility
run_test test_codex_help_prose_is_not_an_approval_option
run_test test_rotation_profile_seeds_launch_choices_without_pinning_them
run_test test_an_explicit_choice_a_trusted_project_sets_stays_on_the_command_line
run_test test_unknown_project_settings_keep_explicit_choices_on_the_command_line
run_test test_native_approval_launches_without_automatic_approval_support
run_test test_fresh_acknowledgment_keeps_rotated_and_started_after_a_torn_tail
run_test test_first_acknowledgment_keeps_started_after_a_torn_tail
run_test test_resume_acknowledgment_keeps_started_after_a_torn_tail
run_test test_refused_rotated_append_keeps_the_pending_binding
run_test test_refused_started_append_keeps_the_pending_binding
run_test test_explicit_fresh_replaces_only_codex_binding
run_test test_failed_fresh_preserves_codex_binding
run_test test_resume_without_binding_does_not_create
run_test test_r_starts_a_thread_from_the_rotation_handoff
run_test test_r_with_a_refused_flip_keeps_the_marker_and_says_so
run_test test_switch_resume_with_a_refused_flip_keeps_the_marker
run_test test_switch_resume_in_an_encrypted_session_with_a_refused_flip_names_no_handoff
run_test test_n_starts_fresh_and_leaves_the_handoff_pending
run_test test_d_discards_the_handoff_then_resumes
run_test test_explicit_fresh_continues_an_armed_rotation
run_test test_failed_direct_rotation_launches_restore_the_handoff_for_retry
run_test test_direct_rotation_that_started_then_failed_keeps_the_handoff_consumed
run_test test_direct_rotation_that_ran_behind_a_clear_only_hook_keeps_the_handoff_consumed
run_test test_direct_rotation_that_ran_behind_an_unfiltered_hook_logs_its_start
run_test test_failed_rotation_with_unreadable_thread_history_keeps_the_handoff_consumed
run_test test_failed_direct_rotation_preserves_a_newer_pending_handoff
run_test test_a_refused_rotation_profile_spends_nothing
run_test test_resume_disarms_an_armed_rotation
run_test test_new_thread_binding_and_context
run_test test_resume_refreshes_exact_thread
run_test test_failed_refresh_never_starts_fresh
run_test test_malformed_binding_rejected_without_helper
run_test test_missing_codex_home_is_named_before_the_helper
run_test test_encrypted_session_runs_codex_on_its_vault_home
run_test test_the_vault_home_is_refreshed_at_every_open
run_test test_an_earlier_opens_rules_and_plugins_links_become_vault_directories
run_test test_a_planted_tmp_link_becomes_a_vault_directory
run_test test_a_login_saved_inside_the_vault_stops_the_open
run_test test_a_locked_vault_stops_the_codex_open
run_test test_a_linked_vault_home_stops_the_open
run_test test_vault_home_refusals_name_the_home_as_a_plain_name
run_test test_the_vault_profile_keeps_the_users_workspace_settings
run_test test_native_approval_follows_the_users_sandbox
run_test test_a_codex_that_hosts_the_queue_is_recorded
run_test test_a_vault_launch_records_its_encryption
run_test test_the_vault_check_refuses_what_cs_cannot_confine
run_test test_an_inherited_vault_home_is_dropped
run_test test_a_binding_from_before_the_vault_starts_a_vault_thread
run_test test_a_binding_found_in_neither_home_fails_its_refresh
run_test test_a_failed_thread_probe_stops_the_open
run_test test_r_in_an_encrypted_session_reads_the_vault_handoff
run_test test_r_in_an_encrypted_session_with_a_refused_flip_names_no_handoff
run_test test_the_context_write_ignores_a_planted_temp_link
run_test test_a_linked_context_file_stops_the_open
run_test test_a_context_link_to_a_directory_stops_the_open
run_test test_the_write_into_place_refuses_a_link_to_a_file
run_test test_the_write_into_place_refuses_a_link_to_a_directory
run_test test_the_write_into_place_writes_a_new_file
run_test test_a_linked_rotation_profile_stops_the_open
run_test test_mismatched_refresh_rejected
run_test test_cli_status_and_lock_cleanup
run_test test_claude_runtime_binding_isolation
run_test test_finish_starts_the_thread_on_the_finish_skill
run_test test_live_lock_blocks_launch
run_test test_helper_resolved_beside_cs
run_test test_unarchive_and_actor_override
run_test test_termination_releases_lock_and_stops_codex
run_test test_autoclear_watcher_lives_exactly_as_long_as_codex
run_test test_no_autoclear_watcher_without_a_terminal
run_test test_the_launch_flushes_input_only_after_typing
run_test test_a_refused_probe_starts_no_watcher_and_says_why
run_test test_a_failed_probe_is_logged
report_results
