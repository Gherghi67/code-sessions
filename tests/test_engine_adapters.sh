#!/usr/bin/env bash
# ABOUTME: Tests the engine registry, direct adapter dispatch, and neutral session context.
# ABOUTME: A fake adapter verifies the shared contract without native runtimes.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"
source "$SCRIPT_DIR/../lib/24-engine-adapters.sh"
source "$SCRIPT_DIR/../lib/75-launch.sh"
source "$SCRIPT_DIR/../lib/76-codex.sh"
source "$SCRIPT_DIR/../lib/76-codex-vault.sh"
source "$SCRIPT_DIR/../lib/02-shared.sh"

source "$SCRIPT_DIR/../lib/34-narrative-storage.sh"
source "$SCRIPT_DIR/../lib/40-state.sh"
source "$SCRIPT_DIR/../lib/45-migrate.sh"

_cs_fixture_adapter_prepare_workspace() {
    printf '%s\n' "$@" > "$CS_ADAPTER_ARGS"
    return "${CS_ADAPTER_STATUS:-0}"
}

_cs_fixture_adapter_dependencies() {
    printf '%s\n' fixture-native-runtime
}

_cs_fixture_adapter_capabilities() {
    printf '%s\n' launch startup_context
}

_cs_fixture_adapter_launch() {
    printf '%s\n' "$@" > "$CS_ADAPTER_ARGS"
    return "${CS_ADAPTER_STATUS:-0}"
}

setup() {
    TEST_TMPDIR="$(mktemp -d)"
    export CS_ADAPTER_ARGS="$TEST_TMPDIR/adapter-args"
    export CS_ADAPTER_STATUS=37
    CS_ENGINE_IDS+=(fixture missing)
}

teardown() {
    rm -rf "$TEST_TMPDIR"
    unset CS_ADAPTER_ARGS CS_ADAPTER_STATUS
    CS_ENGINE_IDS=(claude codex antigravity)
}

# A session directory with both engines bound, as a launch leaves it.
_engine_verb_session() {
    local dir="$TEST_TMPDIR/session"
    mkdir -p "$dir/.cs/local"
    printf 'engine: claude\nclaude_session_id: 11111111-2222-4333-8444-555555555555\n' > "$dir/.cs/local/state"
    printf 'thread-abc\n' > "$dir/.cs/local/codex-thread-id"
    printf '%s\n' "$dir"
}

# A skill's shell inherits the run's engine; the verb names it, the native
# conversation that engine is bound to, and the engine's capabilities.
test_engine_verb_reports_the_running_engine() {
    local dir output
    dir=$(_engine_verb_session)
    output=$(CS_SESSION_DIR="$dir" CS_RUN_ENGINE=codex "$CS_BIN" -engine 2>&1) \
        || { echo "  FAIL: cs -engine failed: $output"; return 1; }
    assert_output_contains "$output" "engine: codex" "the run's engine wins over the saved one" || return 1
    assert_output_contains "$output" "conversation: thread-abc" "Codex reads its own binding" || return 1
    assert_output_contains "$output" "capabilities: launch exact_resume startup_context" \
        "capabilities come from the adapter" || return 1
    output=$(CS_SESSION_DIR="$dir" CS_RUN_ENGINE=claude "$CS_BIN" -engine 2>&1) || return 1
    assert_output_contains "$output" "conversation: 11111111-2222-4333-8444-555555555555" \
        "Claude reads claude_session_id" || return 1
    assert_output_contains "$output" "rotation" "Claude lists rotation" || return 1
}

test_engine_verb_falls_back_to_the_saved_engine() {
    local dir output
    dir=$(_engine_verb_session)
    printf 'engine: codex\n' > "$dir/.cs/local/state"
    output=$(env -u CS_RUN_ENGINE CS_SESSION_DIR="$dir" "$CS_BIN" -engine 2>&1) \
        || { echo "  FAIL: cs -engine failed: $output"; return 1; }
    assert_output_contains "$output" "engine: codex" "outside a run the saved preference answers" || return 1
}

test_engine_verb_supports_answers_by_exit_status() {
    local dir output status
    dir=$(_engine_verb_session)
    output=$(CS_SESSION_DIR="$dir" CS_RUN_ENGINE=claude "$CS_BIN" -engine supports rotation 2>&1) \
        || { echo "  FAIL: Claude must support rotation: $output"; return 1; }
    assert_eq "" "$output" "a supported capability prints nothing" || return 1
    status=0
    output=$(CS_SESSION_DIR="$dir" CS_RUN_ENGINE=codex "$CS_BIN" -engine supports idle_mail_wake 2>&1) || status=$?
    assert_eq 1 "$status" "an unsupported capability exits 1" || return 1
    assert_output_contains "$output" "idle_mail_wake is not supported under codex" "and names both" || return 1
    status=0
    output=$(CS_SESSION_DIR="$dir" CS_RUN_ENGINE=claude "$CS_BIN" -engine supports 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: a missing capability name must be refused"; return 1; }
    assert_output_contains "$output" "Usage: cs -engine supports <capability>" || return 1
}

# Codex runs a skill's commands in a sandbox that can refuse every file write,
# temp files included, and macOS's /bin/bash 3.2 writes each here-string to a
# temp file. The probe a skill runs before an adapter feature has to answer
# without one: it once read no capabilities there and called all of them
# unsupported.
test_engine_verb_supports_answers_without_temp_files() {
    require_tool sandbox-exec || return $?  # macOS-only
    local dir output status=0
    dir=$(_engine_verb_session)
    # Every write refused, as in Codex's read-only sandbox. Denying only the
    # temp directories is not enough: bash 3.2 falls back to /var/tmp.
    local policy='(version 1)(allow default)(deny file-write*)(allow file-write* (literal "/dev/null") (literal "/dev/dtracehelper"))'
    output=$(CS_SESSION_DIR="$dir" CS_RUN_ENGINE=claude \
        sandbox-exec -p "$policy" /bin/bash "$CS_BIN" -engine supports rotation 2>&1) \
        || { echo "  FAIL: with temp files refused, Claude must still support rotation: $output"; return 1; }
    assert_eq "" "$output" "a supported capability prints nothing, warnings included" || return 1
    output=$(CS_SESSION_DIR="$dir" CS_RUN_ENGINE=codex \
        sandbox-exec -p "$policy" /bin/bash "$CS_BIN" -engine supports idle_mail_wake 2>&1) || status=$?
    assert_eq 1 "$status" "an unsupported capability still exits 1" || return 1
    assert_eq "idle_mail_wake is not supported under codex in cs" "$output" "with only its own line" || return 1
}

# A skill an engine hands over without its folder (agy's typed /cs:finish)
# asks cs where its install put that skill for the running engine, rather
# than searching the disk for one that may belong to another install.
test_engine_verb_skill_dir_names_the_running_engines_install() {
    local dir output status engine expected
    dir=$(_engine_verb_session)
    local claude_skills="$TEST_TMPDIR/home/.claude/skills" codex_home="$TEST_TMPDIR/codex-home"
    local agy_skills="$TEST_TMPDIR/home/.gemini/config/plugins/cs/skills"
    _register_agy_plugin "$TEST_TMPDIR/home" || return 1
    for expected in "$claude_skills" "$codex_home/skills" "$agy_skills"; do
        mkdir -p "$expected/finish" && printf 'finish\n' > "$expected/finish/SKILL.md"
    done
    for engine in claude codex antigravity; do
        case "$engine" in
            claude) expected="$claude_skills/finish" ;;
            codex) expected="$codex_home/skills/finish" ;;
            antigravity) expected="$agy_skills/finish" ;;
        esac
        output=$(env -u CS_SKILLS_DIR HOME="$TEST_TMPDIR/home" CODEX_HOME="$codex_home" \
            CS_SESSION_DIR="$dir" CS_RUN_ENGINE="$engine" "$CS_BIN" -engine skill-dir finish 2>&1) \
            || { echo "  FAIL: skill-dir under $engine failed: $output"; return 1; }
        assert_eq "$expected" "$output" "$engine's installed finish folder, and nothing else" || return 1
    done
    # Missing there: a refusal naming the folder, never another install's copy.
    rm -rf "$agy_skills/finish"
    status=0
    output=$(HOME="$TEST_TMPDIR/home" CS_SESSION_DIR="$dir" CS_RUN_ENGINE=antigravity \
        "$CS_BIN" -engine skill-dir finish 2>&1) || status=$?
    assert_eq 1 "$status" "a skill not installed for the engine exits 1" || return 1
    assert_output_contains "$output" "No finish skill is installed for antigravity at $agy_skills/finish" \
        "and names where it looked" || return 1
    local name
    for name in '../finish' 'Finish' 'a/b' '-x' ''; do
        status=0
        output=$(HOME="$TEST_TMPDIR/home" CS_SESSION_DIR="$dir" CS_RUN_ENGINE=claude \
            "$CS_BIN" -engine skill-dir "$name" 2>&1) || status=$?
        [ "$status" -ne 0 ] || { echo "  FAIL: skill-dir must refuse the name '$name'"; return 1; }
        assert_output_contains "$output" "Usage: cs -engine skill-dir <skill>" || return 1
    done
    status=0
    output=$(HOME="$TEST_TMPDIR/home" CS_SESSION_DIR="$dir" CS_RUN_ENGINE=claude \
        "$CS_BIN" -engine skill-dir finish extra 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: skill-dir must refuse a second argument"; return 1; }
}

# cs's Antigravity plugin as the installer writes it, under HOME $1.
_register_agy_plugin() {  # home
    ( HOME="$1" && source "$SCRIPT_DIR/../lib/01-manifests.sh" && _antigravity_plugin_register "$CS_BIN" )
}

# The installer writes a skill only as a folder of its own holding a regular
# SKILL.md, never through a link, and agy's only into a plugin that is cs's,
# through a skills/ of its own. Anything else standing there is not this
# install's, so skill-dir names none of it.
test_engine_verb_skill_dir_refuses_what_the_installer_never_writes() {
    local dir output status case engine home="$TEST_TMPDIR/home" other="$TEST_TMPDIR/other"
    local plugin="$TEST_TMPDIR/home/.gemini/config/plugins/cs"
    dir=$(_engine_verb_session)
    mkdir -p "$other/finish" && printf 'not this install\n' > "$other/finish/SKILL.md"
    for case in claude-linked-skill claude-linked-file agy-user-plugin agy-linked-skills agy-linked-skill; do
        rm -rf "$home" && mkdir -p "$home/.claude/skills" || return 1
        engine=claude
        case "$case" in
            claude-linked-skill) ln -s "$other/finish" "$home/.claude/skills/finish" ;;
            claude-linked-file)
                mkdir -p "$home/.claude/skills/finish" && ln -s "$other/finish/SKILL.md" "$home/.claude/skills/finish/SKILL.md" ;;
            agy-user-plugin)
                engine=antigravity
                mkdir -p "$plugin/skills/finish" && printf 'finish\n' > "$plugin/skills/finish/SKILL.md" ;;
            agy-linked-skills)
                engine=antigravity
                _register_agy_plugin "$home" && ln -s "$other" "$plugin/skills" ;;
            agy-linked-skill)
                engine=antigravity
                _register_agy_plugin "$home" && mkdir -p "$plugin/skills" && ln -s "$other/finish" "$plugin/skills/finish" ;;
        esac
        status=0
        output=$(env -u CS_SKILLS_DIR HOME="$home" CS_SESSION_DIR="$dir" CS_RUN_ENGINE="$engine" \
            "$CS_BIN" -engine skill-dir finish 2>&1) || status=$?
        assert_eq 1 "$status" "$case: not this install's skill: $output" || return 1
        assert_output_contains "$output" "Error:" "$case: says why" || return 1
    done
}

test_engine_verb_refuses_outside_a_session() {
    local output status=0
    output=$(env -u CS_RUN_ENGINE -u CS_SESSION_DIR -u CLAUDE_SESSION_DIR "$CS_BIN" -engine 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo "  FAIL: cs -engine outside a session must fail"; return 1; }
    assert_output_contains "$output" "Not in a cs session" || return 1
}

test_builtin_registry_and_safe_names() {
    cs_engine_known claude || { echo '  FAIL: Claude is not registered'; return 1; }
    cs_engine_known codex || { echo '  FAIL: Codex is not registered'; return 1; }
    if cs_engine_known '../claude' || cs_engine_known absent || cs_engine_known 'bad-name'; then
        echo '  FAIL: unregistered or unsafe engine name was accepted'
        return 1
    fi
}

test_fake_adapter_forwards_exact_arguments_and_status() {
    local status=0
    cs_engine_call fixture launch 'two words' '' '*.txt' --tail || status=$?
    assert_eq 37 "$status" 'adapter exit status must be preserved' || return 1
    assert_eq 4 "$(wc -l < "$CS_ADAPTER_ARGS" | tr -d ' ')" 'argument count' || return 1
    assert_eq 'two words' "$(sed -n '1p' "$CS_ADAPTER_ARGS")" 'spaced argument boundary' || return 1
    assert_eq '' "$(sed -n '2p' "$CS_ADAPTER_ARGS")" 'empty argument boundary' || return 1
    assert_eq '*.txt' "$(sed -n '3p' "$CS_ADAPTER_ARGS")" 'glob remains literal' || return 1
    assert_eq --tail "$(sed -n '4p' "$CS_ADAPTER_ARGS")" 'option-like argument preserved' || return 1
}

test_unknown_engine_and_operation_fail_without_invocation() {
    local output status=0
    output=$(cs_engine_call absent launch side-effect 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo '  FAIL: unknown engine was accepted'; return 1; }
    assert_output_contains "$output" 'Unknown engine' 'unknown engine diagnostic' || return 1
    assert_not_exists "$CS_ADAPTER_ARGS" 'unknown engine must not invoke fixture' || return 1

    status=0
    output=$(cs_engine_call fixture run side-effect 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo '  FAIL: unsupported operation was accepted'; return 1; }
    assert_output_contains "$output" 'Unknown adapter operation' 'unknown operation diagnostic' || return 1
    assert_not_exists "$CS_ADAPTER_ARGS" 'unknown operation must not invoke fixture' || return 1
}

test_missing_handler_fails_without_side_effect() {
    local output status=0
    output=$(cs_engine_call fixture nonexistent 2>&1) || status=$?
    # nonexistent is rejected at the operation boundary before handler lookup.
    [ "$status" -ne 0 ] || { echo '  FAIL: unsupported operation was accepted'; return 1; }
    assert_not_exists "$CS_ADAPTER_ARGS" 'unsupported operation must not invoke fixture' || return 1

    # A supported operation with no implementation reaches the missing-handler path.
    status=0
    output=$(cs_engine_call missing launch side-effect 2>&1) || status=$?
    [ "$status" -ne 0 ] || { echo '  FAIL: missing handler was accepted'; return 1; }
    assert_output_contains "$output" 'has no launch adapter operation' 'missing handler diagnostic' || return 1
    assert_not_exists "$CS_ADAPTER_ARGS" 'missing handler must not invoke fixture' || return 1
}

test_capabilities_are_exact_and_runtime_independent() {
    cs_engine_supports claude exact_resume || { echo '  FAIL: Claude exact resume capability missing'; return 1; }
    cs_engine_supports claude feature_finish || { echo '  FAIL: Claude feature finish capability missing'; return 1; }
    cs_engine_supports codex startup_context || { echo '  FAIL: Codex startup context capability missing'; return 1; }
    cs_engine_supports codex feature_finish || { echo '  FAIL: Codex feature finish capability missing'; return 1; }
    # The session-manager features skills check before relying on an adapter.
    local engine capability
    for engine in claude codex; do
        for capability in rotation spawn_brief memory_index mail_delivery; do
            cs_engine_supports "$engine" "$capability" \
                || { echo "  FAIL: $engine must declare $capability"; return 1; }
        done
    done
    cs_engine_supports fixture startup_context || { echo '  FAIL: fixture capability missing'; return 1; }
    if cs_engine_supports fixture startup; then
        echo '  FAIL: capability check must match a complete line'
        return 1
    fi
}

# Only the Claude adapter runs an unattended run: its rails are Claude Code's
# sandbox, permission guard and hooks.
test_only_claude_declares_unattended_run() {
    cs_engine_supports claude unattended_run || { echo '  FAIL: Claude must declare unattended_run'; return 1; }
    if cs_engine_supports codex unattended_run; then
        echo '  FAIL: Codex must not declare unattended_run'
        return 1
    fi
    # This suite loads no Antigravity adapter; its capabilities come from
    # its own fragment.
    if ( source "$SCRIPT_DIR/../lib/79-antigravity.sh" && cs_engine_supports antigravity unattended_run ); then
        echo '  FAIL: Antigravity must not declare unattended_run'
        return 1
    fi
    ( source "$SCRIPT_DIR/../lib/79-antigravity.sh" && cs_engine_supports antigravity task_queue ) \
        || { echo '  FAIL: fixture: the Antigravity fragment must answer its capabilities here'; return 1; }
}

test_fake_dependencies_do_not_require_native_runtimes() {
    local dependencies status=0
    dependencies=$(cs_engine_call fixture dependencies) || status=$?
    assert_eq 0 "$status" 'fake dependency probe status' || return 1
    assert_eq fixture-native-runtime "$dependencies" 'fake dependency result' || return 1
}

test_shared_context_exports_neutral_and_legacy_names() {
    cs_export_session_context 'a session' '/tmp/session path'
    assert_eq 'a session' "$CS_SESSION_NAME" 'neutral session name' || return 1
    assert_eq '/tmp/session path' "$CS_SESSION_DIR" 'neutral directory' || return 1
    assert_eq '/tmp/session path/.cs' "$CS_SESSION_META_DIR" 'neutral metadata directory' || return 1
    assert_eq "$CS_SESSION_NAME" "$CLAUDE_SESSION_NAME" 'legacy name alias' || return 1
    assert_eq "$CS_SESSION_DIR" "$CLAUDE_SESSION_DIR" 'legacy directory alias' || return 1
    assert_eq "$CS_SESSION_META_DIR" "$CLAUDE_SESSION_META_DIR" 'legacy metadata alias' || return 1
}

echo 'Engine adapter contract tests'
test_fake_adapter_prepares_portable_workspace_without_native_helpers() {
    local workspace="$TEST_TMPDIR/workspace" status=0
    mkdir -p "$workspace"
    printf 'User Claude\n' > "$workspace/CLAUDE.md"
    printf 'User agents\n' > "$workspace/AGENTS.md"
    export CS_ADAPTER_STATUS=0
    create_session_structure "$workspace" fixture || status=$?
    assert_eq 0 "$status" 'core workspace must not need native helper functions' || return 1
    assert_eq "$workspace" "$(sed -n '1p' "$CS_ADAPTER_ARGS")" || return 1
    assert_eq create "$(sed -n '2p' "$CS_ADAPTER_ARGS")" || return 1
    assert_file_exists "$workspace/.cs/README.md" || return 1
    [ -d "$workspace/.cs/plans" ] && [ -d "$workspace/.cs/memory" ] || return 1
    assert_not_exists "$workspace/CLAUDE.local.md" || return 1
    assert_not_exists "$workspace/.claude" || return 1
    assert_eq 'User Claude' "$(cat "$workspace/CLAUDE.md")" || return 1
    assert_eq 'User agents' "$(cat "$workspace/AGENTS.md")" || return 1
    export CS_ADAPTER_STATUS=39
    status=0
    cs_engine_call fixture prepare_workspace "$workspace" migrate || status=$?
    assert_eq 39 "$status" 'workspace adapter errors must propagate'
}

test_neutral_context_refreshes_shared_secret_namespace() {
    export CS_SECRETS_SESSION=stale-parent
    cs_export_session_context 'base@worker' '/tmp/feature'
    assert_eq base "$CS_SECRETS_SESSION" || return 1
    cs_export_session_context 'independent' '/tmp/independent'
    assert_eq independent "$CS_SECRETS_SESSION"
}

run_test test_builtin_registry_and_safe_names
run_test test_fake_adapter_forwards_exact_arguments_and_status
run_test test_unknown_engine_and_operation_fail_without_invocation
run_test test_missing_handler_fails_without_side_effect
run_test test_capabilities_are_exact_and_runtime_independent
run_test test_only_claude_declares_unattended_run
run_test test_engine_verb_reports_the_running_engine
run_test test_engine_verb_falls_back_to_the_saved_engine
run_test test_engine_verb_supports_answers_by_exit_status
run_test test_engine_verb_supports_answers_without_temp_files
run_test test_engine_verb_skill_dir_names_the_running_engines_install
run_test test_engine_verb_skill_dir_refuses_what_the_installer_never_writes
run_test test_engine_verb_refuses_outside_a_session
run_test test_fake_dependencies_do_not_require_native_runtimes
run_test test_shared_context_exports_neutral_and_legacy_names
run_test test_fake_adapter_prepares_portable_workspace_without_native_helpers
run_test test_neutral_context_refreshes_shared_secret_namespace
report_results
