# ABOUTME: Claude launch preparation and native invocation under the shared run controller.
# ABOUTME: The final step of opening any session.

# The parent: UUID in a handoff's YAML frontmatter, the conversation that wrote
# it. Prints nothing when the frontmatter names none.
_handoff_parent() {  # handoff_file
    awk '
        NR==1 { if ($0 != "---") exit; next }
        $0 == "---" { exit }
        /^parent:[[:space:]]*/ {
            sub(/^parent:[[:space:]]*/, "")
            gsub(/[[:space:]\r]+$/, "")
            print; exit
        }
    ' "$1" 2>/dev/null
}

# True when the handoff's parent: UUID appears in this checkout's session log,
# meaning this machine ran the conversation that wrote it. The log is
# machine-local by design, so a co-worker's handoff — and this user's own from a
# second machine — both read as absent. This is provenance for the offer to
# show, not a filter: the pick deliberately still offers a handoff from
# elsewhere, because continuing one on another machine is a working flow.
_handoff_is_local() {  # handoff_file, session_dir
    local log parent
    log="$(cs_private_dir "$2/.cs")/session.log" || return 1
    [ -f "$log" ] || return 1
    parent=$(_handoff_parent "$1")
    [ -n "$parent" ] || return 1
    # Anchored to the line session-start.sh writes, not a bare substring: this
    # file can hold the `BASH:` command lines the retired bash-logger hook
    # appended, so an unanchored match reads a logged `claude --resume <uuid>`
    # as proof this checkout ran that conversation and drops the one warning
    # shown before r.
    grep -Fq "Session started" "$log" 2>/dev/null \
        && grep -E -q "Session started \(.*ID: $parent\)" "$log" 2>/dev/null
}

# The handoff a launch offers: the armed one when the marker names an
# unconsumed handoff, otherwise the lexicographically last unconsumed file (the
# YYYY-MM-DD- prefix makes that the newest date). Prints the path, or nothing.
# Shared by the Claude and Codex launch prompts.
#
# .cs/handoffs/ is shared and nothing ever deletes a handoff, so a file
# belonging to another checkout keeps status: unconsumed indefinitely — the
# rotate skill will not supersede one whose parent is absent from this
# machine's session.log, and correctly so. Sorting last, it would shadow the
# handoff this machine armed and r would rotate into someone else's plan. An
# armed marker is an explicit choice, so it outranks the scan; a marker naming
# a spent or absent file is stale and the scan still answers. The marker names
# a basename, never a path: a separator would resolve outside the handoff store.
_pending_handoff_pick() {  # session_dir
    local session_dir="$1" pending="" hf armed handoffs skipped=""
    # An encrypted session keeps its handoffs in its vault; a locked one
    # offers nothing (the open has already refused it).
    handoffs=$(cs_handoff_dir "$session_dir/.cs") || return 0
    for hf in "$handoffs"/*.md; do
        [ -f "$hf" ] || continue
        _handoff_is_unconsumed "$hf" || continue
        _cs_is_plain_name "${hf##*/}" || { skipped=1; continue; }
        pending="$hf"
    done
    [ -z "$skipped" ] || printf 'Skipped a rotation handoff in %s/ whose file name is not plain (only letters, digits and ._@-, at most 160 characters); check who wrote it before renaming it.\n' "${handoffs#"$session_dir/"}" >&2
    armed=$(_rotation_marker_basename "$session_dir")
    if [ -n "$armed" ] && [ -f "$handoffs/$armed" ] \
        && _handoff_is_unconsumed "$handoffs/$armed"; then
        pending="$handoffs/$armed"
    fi
    printf '%s' "$pending"
}

# The basename the pending-handoff marker names, or nothing when there is no
# marker or it names something with a path separator.
_rotation_marker_basename() {  # session_dir
    local marker
    marker="$(cs_private_dir "$1/.cs")/pending-handoff" || return 0
    _rotation_read_marker "$marker"
}

_rotation_read_marker() {  # marker
    local armed=""
    [ -f "$1" ] || return 0
    armed=$(tr -d '[:space:]' < "$1" 2>/dev/null) || armed=""
    case "$armed" in */*|*\\*) armed="" ;; esac
    _cs_is_plain_name "$armed" || armed=""
    printf '%s' "$armed"
}

# A liveness check has no reason to remove a stale marker.
_rotation_peek_armed_handoff() {  # handoffs_dir, marker
    local armed
    armed=$(_rotation_read_marker "$2")
    if [ -n "$armed" ] && [ -f "$1/$armed" ] && _handoff_is_unconsumed "$1/$armed"; then
        printf '%s' "$armed"
    fi
}

# The handoff an armed marker names while it is still unconsumed. A marker
# naming anything else is stale, and is dropped so a later /clear cannot trip
# over it. hooks/session-start.sh resolves Claude's marker the same way.
_rotation_armed_handoff() {  # session_dir
    local armed handoffs private
    handoffs=$(cs_handoff_dir "$1/.cs") || return 0
    private=$(cs_private_dir "$1/.cs") || return 0
    armed=$(_rotation_peek_armed_handoff "$handoffs" "$private/pending-handoff")
    if [ -n "$armed" ]; then
        printf '%s' "$armed"
        return 0
    fi
    rm -f "$private/pending-handoff" 2>/dev/null || true
}

# Retire a handoff by flipping its frontmatter status. Only the first
# "status: unconsumed" line flips (the frontmatter's); a body quoting the
# contract line flush-left stays intact. A consumed handoff names its consumer.
_handoff_set_status() {  # handoff_file, status, [consumed_by]
    _handoff_status_refusal "$@" >/dev/null
}

# The same flip for a caller that reports a refusal: silent with status 0 when
# the write landed, otherwise the store's first stderr line on stdout (a
# stand-in when it wrote none) and status 1. CS_WRITE_QUIET is lifted for this
# one write: under it cs_write_atomic drops every message past its link check,
# and the refusal can be a link out of the session, a directory that cannot be
# written, or a handoff gone since it was chosen.
_handoff_status_refusal() {  # handoff_file, status, [consumed_by]
    local refusal
    refusal=$(CS_WRITE_QUIET='' cs_write_atomic "$1" awk -v status="$2" -v by="${3:-}" '
        !flipped && $0 == "status: unconsumed" {
            print "status: " status
            if (by != "") print "consumed_by: " by
            flipped = 1
            next
        }
        { print }
    ' "$1" 2>&1 >/dev/null) && return 0
    refusal=${refusal%%$'\n'*}
    printf '%s\n' "${refusal:-the write failed without a message}"
    return 1
}

# Spend an armed handoff for the conversation that continues from it: flip it
# consumed, then drop the marker. The marker goes only once the flip landed: a
# handoff still unconsumed with no marker would be offered at the next launch
# but never loaded by /clear, and nobody would be told. Kept, the next start
# or /clear of the session loads the same handoff again and retries the flip
# (hooks/session-start.sh does the same for Claude). On a refusal it prints
# the store's reason and returns 1, and the caller passes the reason on.
_handoff_spend() {  # handoff_file, marker, consumer_id
    local refusal
    refusal=$(_handoff_status_refusal "$1" consumed "$3") || { printf '%s\n' "$refusal"; return 1; }
    rm -f "$2" 2>/dev/null || true
}

# What the conversation continuing from a handoff is told when the flip that
# spends it was refused, in the words hooks/session-start.sh gives Claude.
_handoff_refusal_warning() {  # shown_handoff, refusal, shown_marker
    printf "WARNING: cs could not mark %s consumed: %s. Its frontmatter still says \`status: unconsumed\` and the marker %s stays armed, so the next startup or /clear of this session will load this same handoff again and retry the flip. Tell the user before anything else, with that reason. To stop the retry instead, set its \`status:\` to \`consumed\` and remove the marker by hand." \
        "$1" "$2" "$3"
}

# The terminal's line for the same refusal, before the native CLI starts.
_handoff_refusal_notice() {  # shown_handoff, refusal, shown_marker
    warn "cs could not mark $1 consumed: $2. The marker $3 stays armed, so the next start or /clear of this session loads this handoff again and retries; to stop that, set its status: to consumed and remove the marker."
}

# Shared rotation context for native launch prompts and hooks.
_rotation_preamble() {  # handoff_basename, actor_slug, [handoff dir as shown]
    local dir="${3:-.cs/handoffs}"
    printf '%s\n' \
        '--- Conversation Rotation ---' \
        "This fresh conversation continues rotated work. Read $dir/$1 FIRST — it is the previous conversation's handoff; the prior conversation is not loaded, and the handoff plus your own .cs/memory/narrative.$2.md carry the context." \
        '' \
        'The message that arrives with this context starts the work. A bare nudge — "go", "continue", "ok" — means begin: execute the handoff'"'"'s next step and report what you did, without re-summarising the handoff or asking which part to start with. A message carrying its own content takes precedence over the handoff; answer that instead. Ask first only where you normally would: the handoff is missing, unreadable, or genuinely ambiguous, or its next step is destructive or irreversible.' \
        '' \
        "Once that next step is done, append a \`## Successor report\` section to the end of $dir/$1: each thing you had to look up again, re-derive, or found wrong in the handoff, with how you found out, or \`none\`. Append only; never rewrite what the previous conversation wrote."
}

# A launch carries only the handoff it selected before starting the native
# child. Called under the run lease, once that child reaches its first turn.
# Do not remove a newer marker an agent may have armed in the meantime.
_launch_handoff_consume() {  # session_dir, handoff_basename, conversation_id
    local dir="$1" handoff="$2" id="$3" handoffs private
    _cs_is_plain_name "$handoff" && _is_uuid "$id" || return 1
    ! cs_files_tracked_notice "$dir/.cs" "$dir" >/dev/null || return 1
    handoffs=$(cs_handoff_dir "$dir/.cs") || return 1
    private=$(cs_private_dir "$dir/.cs") || return 1
    _handoff_is_unconsumed "$handoffs/$handoff" || return 1
    _handoff_set_status "$handoffs/$handoff" consumed "$id" || return 1
    if [ "$(_rotation_marker_basename "$dir")" = "$handoff" ]; then
        rm -f "$private/pending-handoff" 2>/dev/null || true
    fi
}

# Native adapters that learn the conversation ID only at the first model call
# journal its receipt BEFORE changing the binding or handoff. Keep the journal
# in the trusted cache, outside the agent-writable session, across failed runs.
_launch_handoff_receipt_dir() {  # session_dir, engine
    cs_engine_known "$2" || return 1
    local dir
    dir=$(cs_retire_cache_dir launch-handoffs "$1") || return 1
    printf '%s/%s\n' "$dir" "$2"
}

_launch_handoff_receipt_dir_ok() {  # dir, session_dir
    cs_cache_dir_private "$1" \
        && ! _codex_run_dir_in_sandbox_root "$1" "$2" \
        && ! _codex_run_dir_in_config_root "$1" "$2"
}

# A read-only preflight for --resume with no binding yet. Presence requires
# recovery, including an ambiguous intent; only the leased launch may repair
# it or decide that it cannot safely recover a consumer.
_launch_handoff_needs_recovery() {  # session_dir, engine
    local dir file found=""
    # Only a safely inspected absence proves there is no attempt. An unsafe
    # directory or entry must take the recovery path, never replay advice.
    dir=$(_launch_handoff_receipt_dir "$1" "$2") || return 0
    [ -e "$dir" ] || [ -L "$dir" ] || return 1
    _launch_handoff_receipt_dir_ok "$dir" "$1" || return 0
    for file in "$dir/intent.json" "$dir/pending.json"; do
        if [ -e "$file" ] || [ -L "$file" ]; then
            [ -f "$file" ] && [ ! -L "$file" ] || return 0
            found=1
        fi
    done
    [ -n "$found" ]
}

# Persist intent before the native child can see a prompt. An attempt with no
# consumer is ambiguous, not proof that the native runtime did no work.
_launch_handoff_prepare() {  # session_dir, engine, handoff
    local dir tmp previous
    _cs_is_plain_name "$3" && _is_uuid "${CS_RUN_ID:-}" || return 1
    previous=$(cs_binding_read "$1" "$2") || return 1
    dir=$(_launch_handoff_receipt_dir "$1" "$2") || return 1
    cs_cache_dir_make_private "$dir" && _launch_handoff_receipt_dir_ok "$dir" "$1" || return 1
    [ ! -e "$dir/intent.json" ] && [ ! -L "$dir/intent.json" ] \
        && [ ! -e "$dir/pending.json" ] && [ ! -L "$dir/pending.json" ] || return 1
    rm -f "$dir/consumer" "$dir/claim-open" || return 1
    tmp=$(mktemp "$dir/.intent.XXXXXX") || return 1
    if ! { jq -nc --arg run "$CS_RUN_ID" --arg previous "$previous" --arg handoff "$3" \
        '{run: $run, previous: $previous, handoff: $handoff}' > "$tmp" \
        && ( umask 077; set -C; : > "$dir/claim-open" ) \
        && mv -f "$tmp" "$dir/intent.json"; }; then
        rm -f "$tmp"
        return 1
    fi
}

# Claim once, before the fallible receipt write. Taking away the permit first
# means even a partial consumer write cannot let a later ID take ownership.
_launch_handoff_claim() {  # session_dir, engine, handoff, id, previous
    local dir consumer
    dir=$(_launch_handoff_receipt_dir "$1" "$2") || return 1
    _launch_handoff_receipt_dir_ok "$dir" "$1" \
        && [ ! -L "$dir/intent.json" ] \
        && jq -e --arg run "${CS_RUN_ID:-}" --arg h "$3" --arg previous "$5" \
            '.run == $run and .handoff == $h and .previous == $previous' "$dir/intent.json" >/dev/null || return 1
    if [ -e "$dir/consumer" ] || [ -L "$dir/consumer" ]; then
        [ -f "$dir/consumer" ] && [ ! -L "$dir/consumer" ] || return 1
        IFS= read -r consumer < "$dir/consumer" || return 1
        [ "$consumer" = "$4" ]
        return $?
    fi
    [ -f "$dir/claim-open" ] && [ ! -L "$dir/claim-open" ] || return 1
    rm "$dir/claim-open" || return 1
    ( umask 077; set -C; printf '%s\n' "$4" > "$dir/consumer" )
}

_launch_handoff_record() {  # session_dir, engine, handoff, id, previous
    local dir tmp
    _cs_is_plain_name "$3" && _is_uuid "$4" || return 1
    dir=$(_launch_handoff_receipt_dir "$1" "$2") || return 1
    cs_cache_dir_make_private "$dir" && _launch_handoff_receipt_dir_ok "$dir" "$1" || return 1
    # An unfinished receipt belongs to its original consumer. Never replace
    # it with another conversation's claim, even if a hook arrives late.
    if [ -e "$dir/pending.json" ] || [ -L "$dir/pending.json" ]; then
        [ ! -L "$dir/pending.json" ] && jq -e --arg id "$4" --arg h "$3" \
            '.id == $id and .handoff == $h' "$dir/pending.json" >/dev/null
        return $?
    fi
    tmp=$(mktemp "$dir/.receipt.XXXXXX") || return 1
    if ! { jq -nc --arg id "$4" --arg previous "$5" --arg handoff "$3" \
        '{id: $id, previous: $previous, handoff: $handoff}' > "$tmp" \
        && mv -f "$tmp" "$dir/pending.json"; }; then
        rm -f "$tmp"
        return 1
    fi
}

# Also called before selecting a handoff at the next launch. A failed receipt
# write is retried without sending the initial prompt a second time. Each
# transition is idempotent; a crash after the timeline append cannot duplicate
# lineage. The caller owns the run lease.
_launch_handoff_recover() {  # session_dir, engine
    local session_dir="$1" engine="$2" dir file id previous handoff current handoffs consumer intent
    dir=$(_launch_handoff_receipt_dir "$session_dir" "$engine") || return 1
    file="$dir/pending.json"
    intent="$dir/intent.json"
    if [ -e "$intent" ] || [ -L "$intent" ]; then
        _launch_handoff_receipt_dir_ok "$dir" "$session_dir" \
            && [ -f "$intent" ] && [ ! -L "$intent" ] \
            && [ -f "$dir/consumer" ] && [ ! -L "$dir/consumer" ] || return 1
        IFS= read -r id < "$dir/consumer" && _is_uuid "$id" || return 1
        previous=$(jq -er '.previous | strings' "$intent") || return 1
        handoff=$(jq -er '.handoff' "$intent") && _cs_is_plain_name "$handoff" || return 1
        # Also covers a crash after ownership was claimed but before the
        # first receipt could be created. No initial prompt is sent again.
        _launch_handoff_record "$session_dir" "$engine" "$handoff" "$id" "$previous" || return 1
    fi
    [ -e "$file" ] || [ -L "$file" ] || return 0
    _launch_handoff_receipt_dir_ok "$dir" "$session_dir" && [ ! -L "$file" ] && [ -f "$file" ] || return 1
    id=$(jq -er '.id' "$file") && _is_uuid "$id" || return 1
    previous=$(jq -r '.previous // ""' "$file") || return 1
    handoff=$(jq -er '.handoff' "$file") && _cs_is_plain_name "$handoff" || return 1
    current=$(cs_binding_read "$session_dir" "$engine") || return 1
    [ "$current" = "$previous" ] || [ "$current" = "$id" ] || return 1
    handoffs=$(cs_handoff_dir "$session_dir/.cs") || return 1
    if _handoff_is_unconsumed "$handoffs/$handoff"; then
        _launch_handoff_consume "$session_dir" "$handoff" "$id" || return 1
    else
        consumer=$(awk 'NR == 1 { if ($0 != "---") exit; next } $0 == "---" {exit} /^consumed_by: / {print $2; exit}' "$handoffs/$handoff") || return 1
        [ "$consumer" = "$id" ] || return 1
    fi
    cs_binding_write "$session_dir" "$engine" "$id" || return 1
    _cs_set_local_state_unlocked "$session_dir/.cs/local/state" engine "$engine" || return 1
    if _is_uuid "$previous" && [ "$previous" != "$id" ]; then
        if ! jq -se --arg from "$previous" --arg to "$id" --arg h "$handoff" --arg e "$engine" \
            'any(.[]; .event == "rotated" and .from == $from and .to == $to and .handoff == $h and .engine == $e)' \
            "$session_dir/.cs/timeline.jsonl" >/dev/null 2>&1; then
            _timeline_rotated "$session_dir" "$previous" "$id" handoff "$handoff" "$engine" || return 1
        fi
    fi
    rm -f "$file" "$intent" "$dir/consumer" "$dir/claim-open"
}

# The last context usage stamped in this session, 0-100, or nothing.
# cs-statusline keys the stamp by SESSION NAME, not by conversation, so it is
# the newest render from any conversation opened here — usually the one being
# resumed, but not when a second conversation (a teammate, or one opened
# outside cs) rendered more recently. The card words it that way rather than
# claiming more than the file knows. Silent on every unusable shape: the stamp
# only exists where the status line is installed, so the readout is a bonus and
# never a reason to fail a launch. 10# because a stamp like 08 is a hard
# arithmetic error read as octal.
# The forcing ships on, so a machine that has never been told gets one notice
# at launch and never again. Marker under the config dir, beside the status
# line's caps answer; an unwritable config dir prints the notice every launch
# rather than aborting the launch, which is the harmless half of the trade.
_rotate_force_notice_file() {
    echo "${CS_CONFIG_DIR:-$HOME/.config/cs}/rotate-force-notice"
}

# Mirrors forceThreshold() in mods/cs/hooks/register.tsx: unset is the
# default, `off` (any case) and zero turn it off, 1 to 100 moves it, and
# anything else, a number past 100 included, is the default rather than
# silence. KEEP IN SYNC with that resolver. The variable carries a settings
# file's value too: cs_config_load fills every unpinned key before the launch.
_rotate_force_threshold() {  # -> prints the percentage, or nothing when off
    local raw="${CS_ROTATE_FORCE_CTX-}"
    raw="$(printf '%s' "$raw" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
    [ -z "$raw" ] && { echo 80; return 0; }
    case "$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]')" in
        off) return 0 ;;
    esac
    case "$raw" in
        *[!0-9]*) echo 80; return 0 ;;
        *) [ "$((10#$raw))" -eq 0 ] && return 0
           [ "$((10#$raw))" -gt 100 ] && { echo 80; return 0; }
           echo "$((10#$raw))" ;;
    esac
}

_rotate_force_notice() {
    local pct f
    # The mod that forces is a function-hooks plugin: without the loader flag
    # (withheld by CS_NO_FUNCTION_HOOKS, or 0 from the shell) nothing rotates,
    # so there is nothing to announce and the marker must stay unspent.
    case "${CLAUDE_CODE_ENABLE_FUNCTION_HOOKS:-}" in ''|0) return 0 ;; esac
    pct="$(_rotate_force_threshold)"
    [ -n "$pct" ] || return 0
    f="$(_rotate_force_notice_file)"
    [ -f "$f" ] && return 0
    printf '%s\n' "cs now rotates a conversation on its own once it ends a turn past ${pct}% context: it writes a handoff, then counts down 20 seconds to the /clear (press Ctrl+X 1 to go now, type anything to stop it)."
    printf '%s\n' "To turn that off, export CS_ROTATE_FORCE_CTX=off; to move it, set a percentage. Said once per machine."
    mkdir -p "$(dirname "$f")" 2>/dev/null && { printf '%s\n' "notified" > "$f"; } 2>/dev/null || true
}

_resume_context_pct() {  # session_dir
    local f="$1/.cs/local/context-pct" v=""
    [ -f "$f" ] || return 0
    v=$(tr -d '[:space:]' < "$f" 2>/dev/null || true)
    case "$v" in ''|*[!0-9]*) return 0 ;; esac
    # Assignment, not (( )): the latter returns 1 on a zero value, which under
    # set -e would end the launch on a legitimately empty context window.
    v=$((10#$v))
    [ "$v" -le 100 ] || return 0
    printf '%s' "$v"
}

# Where a context reading sits against the status line's own thresholds,
# CS_STATUSLINE_CTX_WARN and CS_STATUSLINE_CTX_CRIT: crit, warn, or none, and
# none for no reading. Each knob parses as the bar's _num_or does, one to three
# digits or else the default, so a crit of 101 never fires here either. The
# defaults are the config record's; test_config.sh holds the bar's own
# literals to the same record.
_resume_context_heat() {  # pct
    local warn crit
    _config_fields CS_STATUSLINE_CTX_WARN
    warn=$_CF_DEFAULT
    _config_fields CS_STATUSLINE_CTX_CRIT
    crit=$_CF_DEFAULT
    case "${CS_STATUSLINE_CTX_WARN:-}" in ''|*[!0-9]*|????*) ;; *) warn="$CS_STATUSLINE_CTX_WARN" ;; esac
    case "${CS_STATUSLINE_CTX_CRIT:-}" in ''|*[!0-9]*|????*) ;; *) crit="$CS_STATUSLINE_CTX_CRIT" ;; esac
    if [ -z "$1" ]; then
        echo none
    elif [ "$1" -ge "$crit" ]; then
        echo crit
    elif [ "$1" -ge "$warn" ]; then
        echo warn
    else
        echo none
    fi
}

# Drop a rotation marker the user declined to consume. Armed by the rotate
# skill for a /clear, or by an earlier r, it must not outlive the answer: left
# in place it would be consumed by an unrelated /clear hours later, injecting a
# handoff the user already passed on. Announced, because a silent removal turns
# the /clear route into a no-op the user cannot explain.
#
# Pass the handoff that is still pending AFTER this answer, empty when none is.
# Only then does pointing at r hold: an orphaned marker names a spent handoff,
# the r fallthrough is reached precisely because no handoff was offered, and d
# retires the one it had. Offering r in those cases sends the user back for
# something that no longer exists.
_disarm_rotation_marker() {  # session_dir [surviving_handoff]
    local marker
    marker="$(cs_private_dir "$1/.cs")/pending-handoff" || return 0
    [ -f "$marker" ] || return 0
    rm -f "$marker" 2>/dev/null || true
    # An explicit if: `[ ... ] && return 0` as the last command returns 1 when
    # the test fails, which set -e reads as this function failing.
    if [ -z "${2:-}" ]; then
        printf "${DIM}Rotation marker disarmed.${NC}\n"
        return 0
    fi
    printf "${DIM}Rotation marker disarmed; the handoff stays pending — answer r, or re-run the rotate skill.${NC}\n"
}

# A session whose .cs/claude-config exists keeps Claude Code's whole config
# dir there (transcripts, prompt history, .claude.json and its backups), so an
# encrypted session's conversation never lands in ~/.claude. The login stays
# the one the shell would use: CLAUDE_SECURESTORAGE_CONFIG_DIR names the
# keychain entry independently of the config dir, and empty selects the
# default entry. A value inherited from a parent launch into such a session is
# recognisable by its path and dropped, so a session without the link opens
# on the shell's own config. Under code-sessions that is the profile's, on the
# shared login: ~/.claude belongs to the original cs.
_export_session_claude_config() {  # session_dir
    local config="$1/.cs/claude-config" shell_config
    case "${CLAUDE_CONFIG_DIR:-}" in
        */.cs/claude-config)
            shell_config="${CLAUDE_SECURESTORAGE_CONFIG_DIR:-}"
            unset CLAUDE_CONFIG_DIR CLAUDE_SECURESTORAGE_CONFIG_DIR
            if [ -n "${CODE_SESSIONS_HOME:-}" ]; then
                export CLAUDE_CONFIG_DIR="$CODE_SESSIONS_HOME/.claude" CLAUDE_SECURESTORAGE_CONFIG_DIR=''
            elif [ -n "$shell_config" ]; then
                export CLAUDE_CONFIG_DIR="$shell_config"
            fi
            ;;
    esac
    [ -e "$config" ] || return 0
    _link_shared_claude_config "$config" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
    # Claude Code keeps .claude.json beside the config dir by default, inside it
    # when CLAUDE_CONFIG_DIR is set.
    _seed_session_claude_json "$config" "$(_cs_claude_json_path "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" "${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json")" || return $?
    export CLAUDE_SECURESTORAGE_CONFIG_DIR="${CLAUDE_SECURESTORAGE_CONFIG_DIR-${CLAUDE_CONFIG_DIR-}}"
    export CLAUDE_CONFIG_DIR="$config"
}

# The session's config dir shares the shell's settings, instructions and
# extensions by symlink, so hooks, skills and plugins behave as they do
# anywhere else. Only these names are shared: everything else Claude Code
# writes (projects/, history.jsonl, backups/, todos/) is born in the session's
# config dir and stays behind the vault. Recognized profile links follow the
# selected shell configuration; the session's own overrides stay in place.
_link_shared_claude_config() {  # session_config_dir, shell_config_dir
    local name legacy="$HOME/.local/share/code-sessions/home/.claude"
    for name in settings.json settings.local.json CLAUDE.md AGENTS.md rules skills \
        commands agents hooks plugins output-styles keybindings.json vale; do
        if [ "$2" != "$legacy" ] && [ -L "$1/$name" ] && [ "$(readlink "$1/$name")" = "$legacy/$name" ]; then
            # Retarget missing targets too, so old profile settings cannot
            # reappear when the selected config has no corresponding entry.
            ln -sfn "$2/$name" "$1/$name" || error "could not relink $1/$name to $2/$name."
            continue
        fi
        [ -e "$2/$name" ] || continue
        [ -e "$1/$name" ] || [ -L "$1/$name" ] && continue
        ln -s "$2/$name" "$1/$name" || error "could not link $1/$name to $2/$name."
    done
}

# Claude selects a regular, nonempty legacy config first. An empty one wins
# only with native write permission bits and no modern config alongside it.
_cs_claude_json_path() {  # config_dir, fallback_json
    local legacy="$1/.config.json" mode
    if [ -f "$legacy" ] && {
        [ -s "$legacy" ] || {
            [ ! -e "$2" ] && mode=$(_cs_file_mode "$legacy") &&
                [ $((0$mode & 0222)) -ne 0 ]
        }
    }; then
        printf '%s\n' "$legacy"
    else
        printf '%s\n' "$2"
    fi
}

# Native locks must stay empty. Keep their inode identity outside the directory
# so a stale-lock takeover cannot turn our cleanup into the successor's unlock.
_cs_claude_lock_identity() {  # lock directory
    if stat --version >/dev/null 2>&1; then
        stat -L -c '%d:%i' "$1"
    else
        stat -L -f '%d:%i' "$1"
    fi
}

_cs_claude_lock_heartbeat() {  # lock directory, identity, readiness file
    local started ready="$3"
    # Only the parent retains the FIFO's writer. EOF stops us even if SIGKILL
    # prevents its EXIT trap from running. Bash 3.2 returns 1 for both EOF and
    # a timed read, so distinguish them by the time spent waiting.
    exec 8>&-
    while [ ! -L "$1" ] && [ "$(_cs_claude_lock_identity "$1" 2>/dev/null)" = "$2" ]; do
        # Descriptor 9 retains the acquired inode across a stale-lock takeover.
        touch /dev/fd/9 || return 1
        if [ -n "$ready" ]; then : > "$ready"; ready=""; fi
        started=$SECONDS
        IFS= read -r -t 2 <&7 || true
        [ $((SECONDS - started)) -ge 1 ] || return 0
    done
    return 1
}

# Carry shell preferences on first creation, then refresh only the selected
# login. Claude and the sidebar use proper-lockfile directories without pid
# files: never reclaim their lock with cs's pid-based lock helper.
_seed_session_claude_json() (  # session_config_dir, shell_claude_json
    local dest tmp="" lock="" rc=0 link hops=0 parent
    [ -e "$2" ] || return 0
    dest=$(_cs_claude_json_path "$1" "$1/.claude.json")
    # proper-lockfile locks the canonical config target. A symlink alias must
    # therefore share its target's lock, as well as its atomic write.
    while [ -L "$dest" ]; do
        [ "$hops" -lt 16 ] || error "too many config symlinks: $dest"
        link=$(readlink "$dest") || return 1
        case "$link" in
            /*) dest="$link" ;;
            *) dest="$(dirname "$dest")/$link" ;;
        esac
        hops=$((hops + 1))
    done
    parent=$(cd -- "$(dirname "$dest")" && pwd -P) || return 1
    dest="$parent/$(basename "$dest")"
    lock="$dest.lock"
    # Bash 3.2 unwinds function locals before an EXIT trap after error().
    # These cleanup names live only in this subshell and survive that unwind.
    _cs_seed_temp_file="" _cs_seed_ready_file="" _cs_seed_watch_fifo="" _cs_seed_heartbeat=""
    _cs_seed_lock="$lock" _cs_seed_lock_identity=""
    trap '
        [ -z "$_cs_seed_temp_file" ] || rm -f "$_cs_seed_temp_file"
        [ -z "$_cs_seed_ready_file" ] || rm -f "$_cs_seed_ready_file"
        [ -z "$_cs_seed_watch_fifo" ] || rm -f "$_cs_seed_watch_fifo"
        if [ -n "$_cs_seed_lock_identity" ] &&
            [ ! -L "$_cs_seed_lock" ] &&
            [ "$(_cs_claude_lock_identity "$_cs_seed_lock")" = "$_cs_seed_lock_identity" ]; then
            rmdir "$_cs_seed_lock" 2>/dev/null || true
        fi
        if [ -n "$_cs_seed_heartbeat" ]; then
            kill "$_cs_seed_heartbeat" 2>/dev/null || true
            wait "$_cs_seed_heartbeat" 2>/dev/null || true
        fi
    ' EXIT
    trap 'exit 143' TERM
    trap 'exit 130' INT
    if ! mkdir "$lock" 2>/dev/null; then
        # Native locks heartbeat and become stale after ten seconds. Wait a
        # conservative minute before reclaiming an empty abandoned directory,
        # including one a SIGKILL left. Never use cs's two-second pid protocol.
        if [ -d "$lock" ] && [ ! -L "$lock" ] && [ -n "$(find "$lock" -prune -mmin +1 2>/dev/null)" ]; then
            rmdir "$lock" 2>/dev/null && mkdir "$lock" 2>/dev/null \
                || error "Claude config is busy: $dest; retry after its writer finishes."
        else
            error "Claude config is busy: $dest; retry after its writer finishes."
        fi
    fi
    _cs_seed_lock_identity=$(_cs_claude_lock_identity "$lock") || error "could not identify Claude config lock: $lock"
    exec 9<"$lock" || error "could not open Claude config lock: $lock"
    [ ! -L "$lock" ] && [ "$(_cs_claude_lock_identity "$lock")" = "$_cs_seed_lock_identity" ] \
        || error "lost Claude config lock: $lock"
    tmp=$(mktemp "$parent/.claude.json.XXXXXX") || error "could not create a temporary file in $parent."
    _cs_seed_temp_file="$tmp"
    _cs_seed_ready_file="$tmp.ready"
    _cs_seed_watch_fifo="$tmp.watch"
    mkfifo "$_cs_seed_watch_fifo" || error "could not create Claude config lock heartbeat pipe."
    exec 8<>"$_cs_seed_watch_fifo" 7<"$_cs_seed_watch_fifo"
    _cs_claude_lock_heartbeat "$lock" "$_cs_seed_lock_identity" "$_cs_seed_ready_file" &
    _cs_seed_heartbeat=$!
    exec 7<&-
    while [ ! -f "$_cs_seed_ready_file" ]; do
        kill -0 "$_cs_seed_heartbeat" 2>/dev/null || error "could not heartbeat Claude config lock: $lock"
        sleep 0.05
    done
    if [ -e "$dest" ]; then
        jq -es 'if length != 2 or any(.[]; type != "object") then error("expected objects")
            else .[0] as $shell | .[1] |
                if ($shell | has("oauthAccount")) then .oauthAccount = $shell.oauthAccount
                else del(.oauthAccount) end end' "$2" "$dest" > "$tmp" 2>/dev/null 8>&- || rc=1
    else
        jq -e 'if type == "object" then .projects = {} else error("expected object") end' \
            "$2" > "$tmp" 2>/dev/null 8>&- || rc=1
    fi
    if [ "$rc" = 0 ]; then
        kill -0 "$_cs_seed_heartbeat" 2>/dev/null &&
            [ ! -L "$lock" ] &&
            [ "$(_cs_claude_lock_identity "$lock")" = "$_cs_seed_lock_identity" ] \
            || error "lost Claude config lock: $lock; retry after its writer finishes."
        cs_write_atomic "$dest" cat "$tmp" 8>&- && chmod 600 "$dest" || rc=1
    fi
    [ "$rc" = 0 ] || error "could not refresh $dest from $2; fix its JSON, then reopen."
)

# Values travel through argv and the switch marker, never shell evaluation.
_cs_launch_option_value() {  # option, value
    case "${2:-}" in
        ''|*$'\n'*|*$'\r'*) error "$1 needs a nonempty single-line value" ;;
    esac
}

_cs_native_launch_options() {  # engine; sets CS_NATIVE_LAUNCH_ARGS
    CS_NATIVE_LAUNCH_ARGS=()
    [ -z "${CS_LAUNCH_MODEL:-}" ] || CS_NATIVE_LAUNCH_ARGS+=(--model "$CS_LAUNCH_MODEL")
    case "$1" in
        claude)
            [ -z "${CS_LAUNCH_EFFORT:-}" ] || CS_NATIVE_LAUNCH_ARGS+=(--effort "$CS_LAUNCH_EFFORT")
            [ "${CS_LAUNCH_APPROVAL:-}" != auto ] || CS_NATIVE_LAUNCH_ARGS+=(--permission-mode auto)
            ;;
        codex)
            if [ -n "${CS_LAUNCH_EFFORT:-}" ]; then
                local quoted_effort
                quoted_effort=$(printf '%s' "$CS_LAUNCH_EFFORT" | jq -Rs .) || return 1
                CS_NATIVE_LAUNCH_ARGS+=(-c "model_reasoning_effort=$quoted_effort")
            fi
            [ "${CS_LAUNCH_APPROVAL:-auto}" = native ] || CS_NATIVE_LAUNCH_ARGS+=(--approve-for-me)
            ;;
        antigravity)
            [ -z "${CS_LAUNCH_EFFORT:-}" ] || CS_NATIVE_LAUNCH_ARGS+=(--effort "$CS_LAUNCH_EFFORT")
            # Auto mode approves edits and safe commands and still asks before
            # irreversible actions, as Claude's auto permission mode does.
            [ "${CS_LAUNCH_APPROVAL:-}" != auto ] || CS_NATIVE_LAUNCH_ARGS+=(--mode auto)
            ;;
    esac
}

# One row of the pending-handoff answers: the key, a padded label, and a dim
# consequence column, in the already-open menu's layout.
_resume_menu_row() {  # key color label consequence
    printf '    %b%b%s%b  %b%-16s%b%b%s%b\n' \
        "$BOLD" "$2" "$1" "$NC" "$WHITE" "$3" "$NC" "$DIM" "$4" "$NC"
}

_cs_claude_adapter_dependencies() {
    # The binary-plus-arguments override: its first word is the command.
    local word
    word=$(_claude_bin_word)
    case "$word" in
        ''|-*) error "CLAUDE_CODE_BIN must start with a command: '$CLAUDE_CODE_BIN'" ;;
    esac
    command -v "$word" >/dev/null 2>&1 || printf '%s\n' claude-code
    return 0
}

_cs_claude_adapter_capabilities() {
    # These describe this integration, not every feature a runtime may offer.
    # rotation: handoff marker consumed by SessionStart, /clear rebinds.
    # spawn_brief: a spawned session's first turn reads .cs/brief.md.
    # memory_index: .cs/memory/MEMORY.md loads at every session start.
    # mail_delivery: hooks surface `cs -msg` mail inside the conversation.
    # clear_rotation: /clear carries the armed rotation into the new session.
    # unattended_run: cs -spawn --unattended works a brief behind Claude
    # Code's sandbox, permission guard and hooks (lib/52-unattended.sh).
    printf '%s\n' launch exact_resume startup_context feature_finish \
        rotation engine_switch spawn_brief memory_index mail_delivery recovery_autosave clear_rotation task_queue \
        unattended_run
}

# Where the installer puts cs's skills for Claude Code. CS_SKILLS_DIR replaces
# it for tests, as it does for doctor; the installer never reads it.
_cs_claude_adapter_skill_dir() {
    printf '%s\n' "${CS_SKILLS_DIR:-$HOME/.claude/skills}"
}

_claude_native_id_valid() {  # native conversation ID
    [[ "$1" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]
}

_cs_claude_adapter_launch() {
    _launch_claude_bound "$@"
}

launch_claude_code() {
    cs_launch_session claude "$@"
}

# The installed Claude Code's version, for the records of a carried-over
# transcript; empty when it does not say.
_claude_transplant_version() {
    local out
    # shellcheck disable=SC2086
    out=$($CLAUDE_CODE_BIN --version 2>/dev/null) || out=""
    [[ "$out" =~ ([0-9]+\.[0-9]+\.[0-9]+) ]] && printf '%s\n' "${BASH_REMATCH[1]}"
    return 0
}

# Offered when the session's newer conversation is Codex's or Antigravity's
# (lib/47-transplant.sh). The conversation is converted before the question, so
# an empty or unreadable one is never offered: the latter is named in one dim
# line and the usual question follows. Sets the caller's transplant_from,
# transplant_id, transplant_size, transplant_uuid and transplant_file (the
# converted transcript). It waits for the answer in Claude Code's projects dir,
# beside the conversation it would become, never in the session's agent-writable
# .cs/local; its dot name without .jsonl keeps Claude Code and discovery from
# listing it.
_claude_transplant_prepare() {  # session_dir
    local session_dir="$1" source from src_id helper stats cwd branch proj file uuid agy_home
    local -a src_args=()
    proj=$(_claude_project_dir "$session_dir")
    # A conversion an interrupted launch left behind is never placed.
    rm -f "$proj"/.cs-transplant-* 2>/dev/null || true
    source=$(_transplant_source "$session_dir" claude) || return 0
    from=${source%% *}
    src_id=${source#* }
    helper=$(_codex_thread_helper 2>/dev/null) && [ -x "$helper" ] || return 0
    case "$from" in
        codex) src_args=(--thread-id "$src_id") ;;
        antigravity)
            agy_home=$(_transplant_antigravity_home "$session_dir") || return 0
            src_args=(--from-antigravity "$src_id" --antigravity-home "$agy_home")
            ;;
        *) return 0 ;;
    esac
    uuid=$(_alloc_uuid) || return 0
    cwd=$(cd -- "$session_dir" 2>/dev/null && pwd -P) || return 0
    branch=$(git -C "$session_dir" branch --show-current 2>/dev/null) || branch=""
    # Made before the answer, so made the way Claude Code makes it: private.
    (umask 077 && mkdir -p "$proj") || return 0
    file="$proj/.cs-transplant-$uuid"
    if ! stats=$("$helper" --export-claude "${src_args[@]}" --session-id "$uuid" \
        --cwd "$cwd" --out "$file" --claude-version "$(_claude_transplant_version)" \
        --git-branch="$branch" 2>&1); then
        rm -f "$file"
        _transplant_unreadable "$from" "$stats"
        return 0
    fi
    if [ "$(_transplant_count "$stats")" -lt 1 ] || [ ! -f "$file" ]; then
        rm -f "$file"
        return 0
    fi
    transplant_from=$from
    transplant_id=$src_id
    transplant_size=$(_transplant_size "$stats")
    transplant_uuid=$uuid
    transplant_file=$file
}

# y renames the converted transcript, already beside the session's
# conversations, to the name Claude Code resumes, so no reader ever sees half
# of one. Never over an existing conversation, and never a staged name that is
# no longer a plain file: a link would place whatever it points at.
_claude_transplant_place() {  # session_dir, converted file, conversation id
    local dest
    dest="$(_claude_project_dir "$1")/$3.jsonl"
    [ ! -e "$dest" ] && [ ! -L "$dest" ] || return 1
    [ -f "$2" ] && [ ! -L "$2" ] || return 1
    mv "$2" "$dest"
}

_launch_claude_bound() {
    local -a CS_NATIVE_LAUNCH_ARGS
    _cs_native_launch_options claude || return 1
    # Claude Code downgrades its branding (logo, "thinking" animation) and statusline
    # truecolor to a muted palette when it detects tmux, regardless of actual color
    # support (anthropics/claude-code#35148). cs owns the environment before it execs
    # claude, so it restores the documented override here for every launch path,
    # unless the user has already set the variable themselves. (`if`, not `[ ] &&`,
    # so the false branch does not trip `set -e` at top level.)
    if [ -z "${CLAUDE_CODE_TMUX_TRUECOLOR+x}" ]; then
        export CLAUDE_CODE_TMUX_TRUECOLOR=1
    fi

    local session_name="$1"
    local session_dir="$2"
    local is_new="$3"
    local force="${4:-}"
    # What claude is told the session is called, and what ps shows for a
    # running one (cs_claude_name).
    local claude_name
    claude_name=$(cs_claude_name "$session_name")
    local merge_feature="${5:-}"
    local intent="${6:-auto}"
    local remote_mode="${7:-}"

    # The core acquired the lease and exported this run's session context.
    # A force selected in its collision menu also bypasses native duplicates.
    [ "${CS_COLLISION_FORCE:-}" = "1" ] && force="true"

    # Read the session's recorded UUID (allocated by create_session_structure
    # on new sessions or bound by migrate_session Phase 8 to a transcript on
    # disk). Used for both the CS_CLAUDE_SESSION_ID env export below and for
    # the spawn args at exec time. Empty on an existing session that has never
    # had a conversation, such as the first open after cs -adopt; the launch
    # below starts one and records it. Both recorded values reach claude's
    # argv, so each is checked here: a value that is not a UUID names no
    # conversation and counts as empty, a colour claude would reject passes no
    # colour. Neither is dropped without a line saying so.
    local claude_session_id claude_session_color
    claude_session_id=$(cs_binding_read "$session_dir" claude) || return 1
    if [ -n "$claude_session_id" ] && ! _claude_native_id_valid "$claude_session_id"; then
        # An explicit --resume names this binding, and nothing can stand in
        # for it. Any other open treats it as no conversation.
        if [ "$intent" = resume ]; then
            printf 'Error: Invalid Claude conversation binding in %s/.cs/local/state; repair it before launching.\n' "$session_dir" >&2
            return 1
        fi
        warn "ignoring claude_session_id in .cs/local/state: not a UUID, so it names no conversation"
        # Dropped from state too: SessionStart commits the staged conversation
        # only over the predecessor it names, and that is none.
        _unset_local_state "$session_dir/.cs/local/state" claude_session_id
        claude_session_id=""
    fi
    # No recorded conversation does not mean no conversation: a feature
    # worktree's open runs no migrate_session, so Phase 8 never looked, and a
    # dropped non-UUID leaves the slot empty with the transcript still on disk.
    # Look once at the folder's transcripts before calling the session unbound,
    # so a real conversation is offered rather than abandoned.
    if [ -z "$claude_session_id" ] && [ "$is_new" = "false" ]; then
        local _found
        _found=$(_discover_session_uuid_in "$(_claude_project_dir "$session_dir")")
        if _is_uuid "$_found"; then
            _set_local_state "$session_dir/.cs/local/state" claude_session_id "$_found"
            notice .cs/local/state "bound claude_session_id to $_found"
            claude_session_id="$_found"
        fi
    fi
    claude_session_color=$(_read_local_state "$session_dir/.cs/local/state" claude_session_color)
    if [ -n "$claude_session_color" ] && ! _is_session_color "$claude_session_color"; then
        warn "ignoring claude_session_color in .cs/local/state: not one of claude's colours"
        claude_session_color=""
    fi

    # Build the trailing positional prompt arg that applies the session's
    # color at launch. Claude has no --color CLI flag (verified through
    # 2.1.162); the slash command as a positional prompt is the only
    # mechanism. Slash commands at launch produce no transcript entry —
    # confirmed by grep against this session's own jsonl after a /color
    # invocation — so re-applying every launch is free.
    local color_arg=""
    [ -n "$claude_session_color" ] && color_arg="/color $claude_session_color"

    # Live-duplicate guard: refuse to spawn a second claude process for the
    # same session UUID. Mostly catches "I opened this in two tabs" accidents.
    # --force overrides. Tests stub `ps` via CS_PS_BIN to inject canned output;
    # production runs the real `ps`. Best-effort — ps failures fall through.
    #
    # The match uses a bash builtin (`[[ ... == *needle* ]]`) rather than
    # piping ps to grep, to avoid the classic grep-finds-itself bug: with
    # `ps -Ao args= | grep -F -- "$UUID"`, grep's own argv contains the
    # UUID and ps sees it, producing a false-positive self-match. The
    # builtin substring test runs entirely in-process and never exposes
    # the UUID as a subprocess argv.
    #
    # Skip when is_new=true: the UUID was just allocated by
    # create_session_structure milliseconds ago, so no other process can
    # be holding it. Spares the ps fork on fresh-spawn. An unbound session
    # has no UUID to match, so only the --name half runs for it.
    if [ "$force" != "true" ] && [ "$is_new" != "true" ]; then
        local _ps_out
        _ps_out=$("${CS_PS_BIN:-ps}" -Ao args= 2>/dev/null || true)
        # An in-app /clear rebinds the recorded UUID while the live process's
        # argv still names its launch UUID, so the UUID test alone goes blind.
        # --name is stable for the process's whole life. The trailing delimiter
        # keeps a name that prefixes another (sym vs sym-comfy-nodes) from
        # matching; the appended newline covers --name being the final argument.
        # The UUID counts only after a flag claude takes it with (--session-id
        # at launch, --resume or -r on a continue, --parent-session-id on a
        # teammate that outlived its lead and still writes to .cs/local/): a
        # Bash-tool child carries the same UUID in the shell snapshot it is
        # started from, and one left running in the background outlives the
        # conversation as an orphan. Each flag in both spellings, with a space
        # or with `=`.
        _ps_out="$_ps_out"$'\n'
        local _flag _hit=""
        if [ -n "$claude_session_id" ]; then
            for _flag in "--session-id " "--session-id=" "--resume " "--resume=" " -r " "--parent-session-id " "--parent-session-id="; do
                if [[ "$_ps_out" == *"$_flag$claude_session_id "* ]] \
                    || [[ "$_ps_out" == *"$_flag$claude_session_id"$'\n'* ]]; then
                    _hit=1; break
                fi
            done
        fi
        # Both spellings of the name: a claude launched before cs mapped the
        # '@' still runs under it (cs_claude_name).
        if [ -n "$_hit" ] \
            || [[ "$_ps_out" == *"--name $claude_name "* ]] \
            || [[ "$_ps_out" == *"--name $claude_name"$'\n'* ]] \
            || [[ "$_ps_out" == *"--name $session_name "* ]] \
            || [[ "$_ps_out" == *"--name $session_name"$'\n'* ]]; then
            error "Session $session_name is live elsewhere${claude_session_id:+ (UUID $claude_session_id)}. Use --force to override."
        fi
    fi

    # Set environment variables
    cs_export_session_context "$session_name" "$session_dir"
    # A pane claude opens itself (an agent-team teammate) is started by the
    # tmux server, which hands it the server's session environment, not the
    # lead's: the truecolor override cs exported for claude never reaches it,
    # so the teammate's status line renders in the muted 256-colour fallback,
    # and neither does the sessions root, which the teammate's hooks need to
    # recognise this session when they walk in from its directory (a session
    # under a non-default root would decline). Publish both into the tmux
    # session this launch runs in, so panes split from it inherit them.
    # Best-effort: a pane cs did not launch is the documented fallback, not a
    # failure.
    if [ -n "${TMUX:-}" ]; then
        _tmux set-environment CLAUDE_CODE_TMUX_TRUECOLOR "$CLAUDE_CODE_TMUX_TRUECOLOR" 2>/dev/null || true
        _tmux set-environment CS_SESSIONS_ROOT "$SESSIONS_ROOT" 2>/dev/null || true
    fi
    _iterm_tab_through_tmux
    # An adopted session's name lives only in the symlink pointing here, which a
    # hook walking up from the directory never sees. Record it on open, so
    # sessions adopted before cs wrote the key get it too. Only for those: an
    # ordinary session IS its directory, and a recorded name there would go
    # stale the moment the directory was renamed — outranking a basename that
    # is still right.
    if [ -L "$SESSIONS_ROOT/$session_name" ]; then
        cs_run_with_lease "$session_dir/.cs" _cs_set_local_state_unlocked "$session_dir/.cs/local/state" session_name "$session_name" || return 1
    fi
    # Prompt rewriting rides Claude Code's external-editor round-trip: ctrl+g
    # writes the composer buffer to a temp file, runs $EDITOR on it, and replaces
    # the composer with whatever comes back. Capture the real editor first so the
    # shim can hand it every file that is NOT a composer buffer.
    if [ "${CS_REWRITE_DISABLE:-}" != "1" ] && [ -x "$HOOKS_DEPLOY_DIR/prompt-rewriter.sh" ]; then
        export CS_REAL_EDITOR="${CS_REAL_EDITOR:-${VISUAL:-${EDITOR:-vi}}}"
        export EDITOR="$HOOKS_DEPLOY_DIR/prompt-rewriter.sh"
        export VISUAL="$EDITOR"
    fi
    # A feature worktree keeps its own task list, keyed like its conversation
    # to the full `base@task` name: the base's list is the base's work, and a
    # feature opening on it would show and edit tasks that are not its own.
    # Secrets still key to the base (cs_base, worktree local state only).
    local cs_base
    cs_base=$(_read_local_state "$session_dir/.cs/local/state" cs_base)
    export CLAUDE_CODE_TASK_LIST_ID="$session_name"
    # Claude Code 2.1.233+ withholds the Task tools on Opus 4.8, Sonnet 5 and
    # Fable 5 unless the session opts in. The rotation wake, the walk-away
    # drain and the rotate skill all address the native task list, so a cs
    # launch opts in; CS_NO_TASK_TOOLS=1 hands the choice back to Claude Code.
    if [ -z "${CS_NO_TASK_TOOLS:-}" ]; then
        export CLAUDE_CODE_ENABLE_TODO_TOOLS=1
    fi
    # Claude Code loads function-hooks plugins only behind this early-access
    # flag, and the rotate mod the installer deploys is one. A cs launch turns
    # them on for the session, keeping a value the shell already set (0 keeps
    # them off). CS_NO_FUNCTION_HOOKS=1 leaves the session without the flag
    # even when the shell carried one, as a nested launch inherits it.
    if [ -n "${CS_NO_FUNCTION_HOOKS:-}" ]; then
        unset CLAUDE_CODE_ENABLE_FUNCTION_HOOKS
    else
        export CLAUDE_CODE_ENABLE_FUNCTION_HOOKS="${CLAUDE_CODE_ENABLE_FUNCTION_HOOKS:-1}"
    fi
    # The secrets identity is this session's alone: a base launched from a
    # shell inside a feature, or from one a cs -secrets arm started, would
    # otherwise hand its claude that session's target (CS_SECRETS_SESSION) or
    # caller (CS_SECRETS_CALLER), and cs-secrets reads both ahead of
    # CLAUDE_SESSION_NAME.
    if [ -n "$cs_base" ]; then
        export CS_SECRETS_SESSION="$cs_base"
    else
        unset CS_SECRETS_SESSION
    fi
    unset CS_SECRETS_CALLER
    # Export both names defensively: Claude Code's auto-memory resolver reads
    # CLAUDE_COWORK_MEMORY_PATH_OVERRIDE; the older CLAUDE_CODE_AUTO_MEMORY_PATH
    # is kept in case other Claude Code versions honor it instead.
    local memory_path="$session_dir/.cs/memory"
    export CLAUDE_CODE_AUTO_MEMORY_PATH="$memory_path"
    export CLAUDE_COWORK_MEMORY_PATH_OVERRIDE="$memory_path"
    # code-sessions shares the default Claude login, the one the Agents sidebar
    # switches, and its launcher says so with an empty value. A launch that
    # skipped that launcher, such as a feature or tmux window opened from a
    # session an older launcher started, would otherwise file its login under
    # the profile's own keychain entry, which no switch reaches. A value
    # chosen on purpose stays.
    if [ -n "${CODE_SESSIONS_HOME:-}" ] && [ -z "${CLAUDE_SECURESTORAGE_CONFIG_DIR+set}" ]; then
        export CLAUDE_SECURESTORAGE_CONFIG_DIR=''
    fi
    if [ -n "${CODE_SESSIONS_HOME:-}" ] && [ -z "$CLAUDE_SECURESTORAGE_CONFIG_DIR" ]; then
        _seed_session_claude_json "$CODE_SESSIONS_HOME/.claude" "$(_cs_claude_json_path "$HOME/.claude" "$HOME/.claude.json")" || return $?
    fi
    _export_session_claude_config "$session_dir" || return $?
    # Codex's home too: one inherited from another encrypted session is
    # dropped, and an encrypted session where Codex has run points at its own,
    # so a carry reads Codex's history from the vault and a codex the agent
    # starts keeps its conversation there. Claude opens without it if it cannot
    # be prepared; the carry then finds nothing to offer.
    _export_session_codex_home "$session_dir" existing || true
    # Expose the recorded session UUID to hooks. Hooks can use this to
    # reverse-look-up which cs session they're firing inside without having
    # to depend on $CLAUDE_CODE_SESSION_ID (set by Claude Code itself, but
    # only in-session) or walk the filesystem.
    if [ -n "$claude_session_id" ]; then
        export CS_CLAUDE_SESSION_ID="$claude_session_id"
    fi
    # Hooks identify the native lead through its SessionStart claim and this
    # run's lease; descendants cannot inherit ownership merely from the environment.
    export CS_LEAD_PID=$$
    # The other test is the lead's claim on this launch, which its SessionStart
    # writes to .cs/local/lead-pid (cs_lead_claim): the resume arm runs claude
    # as this shell's child, and a CLAUDE_CODE_BIN that forks claude puts it
    # further below. A claim a previous launch left is keyed by that launch's
    # pid, which this one may have drawn again, so it goes before claude starts.
    # After the lock: a launch that met a live session and stopped at the
    # collision menu never gets here, so it leaves the live lead's claim.
    # A link there is removed, not followed. A directory may hold what
    # someone put there, so it is not removed: the open stops and names it.
    # CS_LEAD_CLAIM tells the hooks this launch clears the file and takes the
    # claim; under a launch without it they know the lead by the pid alone.
    local claim_file="$session_dir/.cs/local/lead-pid"
    if [ -d "$claim_file" ] && [ ! -L "$claim_file" ]; then
        error "$claim_file is a directory, where cs keeps the lead's claim on its launch; remove it and open the session again"
    fi
    rm -f "$claim_file"
    export CS_LEAD_CLAIM=1

    # Where this cs is, for the mods: `$.process.run` takes no shell and the
    # claude process's PATH is not this shell's. Set on every launch, so a
    # value inherited from a parent launch is always replaced by this one's.
    local self_bin
    self_bin="$(cd -- "$(dirname "$0")" && pwd -P)/$(basename "$0")"
    export CS_BIN="$self_bin"
    # The fork never hands the cs-update mod a pending version (below), so
    # the mod reads this to answer /cs-update with the fork's sync workflow.
    export CS_FORK

    # The cs-update mod draws the pending release's notes and runs the update
    # from inside the session. It gets the launch's verdict, never its own:
    # the version check_update_notify found newer than this cs. Absent when
    # nothing is pending, so the mod is silent by absence rather than by a
    # value it has to read; cleared first, since a nested launch inherits its
    # parent's verdict. A version declined at the launch's question is named
    # beside it, so the mod says it is there instead of opening its pane. The
    # fork reports upstream releases before either adapter: the mod's install
    # action is only for the original cs.
    unset CS_UPDATE_AVAILABLE CS_UPDATE_DECLINED
    if [ -n "$UPDATE_AVAILABLE" ] && [ "${CS_FORK:-}" != code-sessions ] && [ -z "${CODE_SESSIONS_HOME:-}" ]; then
        export CS_UPDATE_AVAILABLE="$UPDATE_AVAILABLE"
        [ -z "$UPDATE_DECLINED_PENDING" ] || export CS_UPDATE_DECLINED="$UPDATE_AVAILABLE"
    fi

    # The session is open and every export above is in place: `--remote`
    # serves it through claude remote-control instead of starting claude.
    # A staged spawn seed stays staged for an interactive open, since the
    # server takes no prompt to kick it with, and one line says so.
    if [ -n "$remote_mode" ]; then
        [ ! -f "$SESSIONS_ROOT/.spawn/$session_name.seed" ] \
            || warn "A spawn seed is staged for $session_name; it stays staged for the next cs $session_name, since claude remote-control takes no prompt to start it with."
        _serve_remote "$session_name" "$session_dir" "$remote_mode"
        return $?
    fi

    local spawn_kick=""
    _spawn_prepare_launch "$session_name" "$session_dir"
    # Arming the ritual is an explicit action the user took seconds ago, so it
    # outranks a spawn seed staged earlier. The queue is already armed by this
    # point, so nothing is lost — but the drain is the Stop hook, which fires
    # at the first turn end, so do not promise it runs after the merge.
    local merge_kick=""
    [ -n "$merge_feature" ] && merge_kick="/finish $merge_feature"
    if [ -n "$merge_kick" ] && [ -n "$spawn_kick" ]; then
        warn "A walk-away queue is armed here; it will begin at the first turn end."
    fi
    # The kick prompt takes claude's single positional-prompt slot, displacing
    # the /color re-apply for this one launch (color returns next open).
    local launch_prompt="${merge_kick:-${spawn_kick:-$color_arg}}"

    # Status indicator. An engine's first conversation in an existing
    # workspace (no binding yet) and an explicit --fresh both start a new
    # conversation; labelling them "resuming" also put the previous
    # conversation's context figure on the card.
    local status_icon status_text
    if [ "$is_new" = "true" ] || [ -z "$claude_session_id" ]; then
        status_icon="+"
        status_text="new"
    elif [ "$intent" = fresh ]; then
        status_icon="+"
        status_text="fresh"
    elif [ "$intent" = handoff ]; then
        status_icon="+"
        status_text="from handoff"
    else
        status_icon="↻"
        status_text="resuming"
    fi
    # The last context reading in this session and where it sits against the
    # status line's thresholds, read once for the card's context row and the
    # resume ask. Only a conversation to resume has a figure to describe, and
    # only one that has replied: the status line stamps the reading per
    # session once a conversation replies, so a conversation left before its
    # first reply has said nothing, and the stamp beside it is the one its
    # predecessor left. Claude Code writes the transcript with the first
    # prompt, before any reply, so what counts is an assistant record in it.
    local ctx_pct="" ctx_heat=none _transcript
    if [ "$status_text" = "resuming" ] \
        && _transcript=$(_conversation_transcript "$session_dir" "$claude_session_id") \
        && grep -q -m1 '"type":"assistant"' "$_transcript" 2>/dev/null; then
        ctx_pct=$(_resume_context_pct "$session_dir")
        ctx_heat=$(_resume_context_heat "$ctx_pct")
    fi

    # Count secrets for this session
    local secret_count=0
    local secrets_bin
    if secrets_bin=$(find_secrets_script); then
        secret_count=$("$secrets_bin" list 2>/dev/null | grep -c "^  - " 2>/dev/null) || secret_count=0
        # Ensure it's a valid integer
        [[ "$secret_count" =~ ^[0-9]+$ ]] || secret_count=0
    fi

    # Display banner with gradient bar (rust → amber)
    # Gradient colors for left bar
    local BAR1='\033[38;2;230;74;25m▌'    # rust #e64a19
    local BAR2='\033[38;2;245;124;0m▌'    # dark orange #f57c00
    local BAR3='\033[38;2;255;152;0m▌'    # orange #ff9800
    local BAR4='\033[38;2;255;179;0m▌'    # amber #ffb300

    # One bar per row, and the card can reach five: version, session, path,
    # secrets-and-context, update. The last colour repeats rather than the index
    # running off the end — under `set -u` that is an unbound-variable abort of
    # the whole launch, not a missing bar.
    local BAR5='\033[38;2;255;193;7m▌'    # amber-light #ffc107
    local BAR6='\033[38;2;255;202;40m▌'   # amber-lighter #ffca28
    local bar_idx=0
    local bars=("$BAR1" "$BAR2" "$BAR3" "$BAR4" "$BAR5" "$BAR6")

    echo ""
    echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC} ${ORANGE}cs${NC} ${GREEN}$VERSION${NC}"; ((++bar_idx))
    echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC} ${WHITE}${BOLD}$session_name${NC} ${COMMENT}($status_icon $status_text)${NC} ${DIM}${ICON_HOST} $(hostname -s)${NC}"; ((++bar_idx))
    echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC} ${GOLD}$session_dir${NC}"; ((++bar_idx))
    # Secrets and context are one short fact each, so they share a row rather
    # than costing the card two. Built as segments and emitted once: either can
    # be absent (no secrets stored; a new session, which has no conversation for
    # a context figure to describe), and the row appears whenever at least one
    # is present.
    local _seg_secrets="" _seg_ctx=""
    if [ "$secret_count" -gt 0 ]; then
        local secret_word="secret"
        [ "$secret_count" -gt 1 ] && secret_word="secrets"
        _seg_secrets="${COMMENT}${ICON_LOCK}${NC} ${YELLOW}$secret_count${NC} ${COMMENT}$secret_word${NC}"
    fi
    if [ -n "$ctx_pct" ]; then
        # The figure in the status line's crit red: bold in the crit ink from
        # warn, and from crit the bar's inverted capsule, bold white on the
        # crit red with a space each side. The spaces belong to the fill, so a
        # card without colour reads the same at every level.
        local _ctx_fig="" _pad=""
        [ -z "$NC" ] || _pad=" "
        case "$ctx_heat" in
            none) _ctx_fig="${YELLOW}${ctx_pct}%${NC}" ;;
            warn) _ctx_fig="${BOLD}${CRIT}${ctx_pct}%${NC}" ;;
            crit) _ctx_fig="${BOLD}${CRIT_FILL}${_pad}${ctx_pct}%${_pad}${NC}" ;;
            *) error "context heat '$ctx_heat' is not none, warn or crit" ;;
        esac
        _seg_ctx="${COMMENT}${ICON_CTX}${NC} ${_ctx_fig} ${COMMENT}context used${NC}"
    fi
    if [ -n "$_seg_secrets" ] || [ -n "$_seg_ctx" ]; then
        local _row="$_seg_secrets"
        # Literal glyph, not an escape: /bin/bash 3.2 (the floor) prints
        # `\u00b7` from echo -e as six characters, and every other middle dot
        # in cs is a literal for the same reason.
        if [ -n "$_seg_secrets" ] && [ -n "$_seg_ctx" ]; then
            _row="${_row}  ${DIM}·${NC}  ${_seg_ctx}"
        else
            _row="${_row}${_seg_ctx}"
        fi
        echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC} ${_row}"; ((++bar_idx))
    fi

    if [ -n "$UPDATE_AVAILABLE" ] && [ "${CS_FORK:-}" != code-sessions ] && [ -z "${CODE_SESSIONS_HOME:-}" ]; then
        # The update block continues the card's bar stack rather than starting
        # its own column: same bar, same one-space gutter, so it reads as the
        # last fact about this session and not as a separate widget.
        echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC} ${BOLD}${YELLOW}${ICON_UP}${NC} ${BOLD}${GREEN}$UPDATE_AVAILABLE${NC} ${BOLD}${COMMENT}available${NC} ${BOLD}${DIM}(you have $VERSION — run${NC} ${BOLD}${GOLD}cs -update${NC}${BOLD}${DIM})${NC}"; ((++bar_idx))
        local notes_cache="${CS_CACHE_DIR:-$HOME/.cache/cs}/update-notes-$UPDATE_AVAILABLE"
        # The cs-update mod draws these same notes in full inside the session
        # once function hooks are on, so printing them here too would be a
        # second copy of the same list. This card is the fallback for when
        # the mod is withheld: mirrors the export above (CS_NO_FUNCTION_HOOKS
        # set, or the flag pinned to 0) — it runs after that block, so the
        # exported value already carries both cases. KEEP IN SYNC with
        # _rotate_force_notice's identical check.
        local _mod_withheld=""
        case "${CLAUDE_CODE_ENABLE_FUNCTION_HOOKS:-}" in ''|0) _mod_withheld=1 ;; esac
        if [ -n "$_mod_withheld" ] && [ -s "$notes_cache" ]; then
            local card_w nver nsum indent wrap_w line first
            card_w=$(tput cols 2>/dev/null) || card_w=80
            case "$card_w" in ''|*[!0-9]*) card_w=80 ;; esac
            # "▌ " + the note's own 3-space indent, and a right margin so the
            # text never touches the edge. Wrapped on word boundaries with
            # `fold -s` instead of cut mid-word: a summary that stops at "that
            # re" reads as a rendering bug, and the cache holds full sentences.
            indent="     "
            wrap_w=$((card_w - ${#indent} - 2))
            [ "$wrap_w" -ge 24 ] || wrap_w=24
            # A bare bar between the "available" line and the notes: they are a
            # different kind of thing (what changed, versus what to run), and
            # run together they read as one wrapped paragraph.
            echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC}"
            while IFS=$'\t' read -r nver nsum; do
                [ -n "$nsum" ] || continue
                first=1
                # Continuation lines align under the summary, not under the
                # version, so a wrapped note reads as one paragraph.
                while IFS= read -r line; do
                    if [ -n "$first" ] && [ "$nver" != "+" ]; then
                        echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC} ${DIM}  ${NC}${GREEN}${nver}${NC} ${COMMENT}${line}${NC}"
                        first=""
                    else
                        echo -e "${bars[$((bar_idx < ${#bars[@]} ? bar_idx : ${#bars[@]} - 1))]}${NC} ${indent}${COMMENT}${line}${NC}"
                    fi
                done <<EOF
$(printf '%s\n' "$nsum" | fold -s -w "$wrap_w")
EOF
            done < "$notes_cache"
            ((++bar_idx))
        fi
    fi
    # One notice per machine that the forcing is on, after the card so it reads
    # as news about cs rather than a fact about this session.
    _rotate_force_notice

    echo ""

    # Title the terminal tab; the session colour stays inside the terminal
    # (band rule, status line, pill), never on the tab.
    set_tab_title "cs: $session_name" "$session_name"

    cd -- "$session_dir" || return 1

    # A new session with no recorded conversation stages its first identity
    # without asking. An existing one without a conversation is the resume
    # question's: it offers a pending handoff before starting fresh.
    if [ -z "$claude_session_id" ] && [ "$is_new" = "true" ]; then
        _exec_fresh_rebind "$session_name" "$session_dir" fresh "" "$spawn_kick" "$merge_kick"
        return $?
    fi

    # For existing sessions, ask if user wants to continue previous conversation.
    # The answer sets the id to resume; it goes to claude as one quoted argument.
    # An existing session with no recorded conversation has nothing to resume:
    # an engine's first open in an existing workspace, the first open after
    # cs -adopt, or records whose machine-local state did not travel. It takes
    # the fresh answer without asking, unless a rotation handoff is pending:
    # that is the user's call, so the offer is made with the rows that apply.
    # An explicit --fresh asks nothing.
    local resume_id=""
    if [ "$is_new" = "false" ] && [ "$intent" != fresh ]; then
        # cs records only the conversation it launched, so one started any other
        # way on this folder — a `/desktop` handoff, a claude opened on the
        # directory — leaves the recorded uuid naming an older conversation.
        # That uuid still resolves, so `--resume` can succeed: the launch would continue a superseded
        # prefix with nothing said. Name the newer one rather than switching to
        # it, which would hand the session to whatever was last opened here.
        # A launch from the handoff resumes nothing, so it has nothing to name.
        if [ -n "$claude_session_id" ] && [ "$intent" != handoff ]; then
            local _proj _newest
            _proj=$(_claude_project_dir "$session_dir")
            # Suggest a newer conversation only when the recorded transcript
            # exists. Missing transcripts never authorize replacing a binding,
            # and reporting the repair target as a rival would be nonsense.
            if [ -f "$_proj/$claude_session_id.jsonl" ]; then
                _newest=$(_discover_session_uuid_in "$_proj")
                # "Newer" is a claim about the clock, so check it rather than
                # infer it from "discovery returned something else". Discovery
                # skips teammates and headless runs, so when the recorded slot
                # is itself a teammate's — the state this gate exists to stop — what comes
                # back is genuinely OLDER, and announcing it as newer would be
                # a lie built on a correct skip.
                if [ -n "$_newest" ] && [ "$_newest" != "$claude_session_id" ] \
                    && [ "$_proj/$_newest.jsonl" -nt "$_proj/$claude_session_id.jsonl" ]; then
                    printf "${DIM}A newer conversation was opened here outside cs:${NC} %s\n" "$_newest"
                    printf "${DIM}Resuming the recorded one instead. To continue the newer:${NC} claude --resume %s\n" "$_newest"
                fi
            fi
        fi

        # Deliberate rotation: an unconsumed handoff written by the rotate
        # skill adds a third answer (_pending_handoff_pick says which). An
        # encrypted session keeps its handoffs and the marker in its vault;
        # the open has already refused a locked one.
        local pending_handoff _marker_dir
        _marker_dir=$(cs_private_dir "$session_dir/.cs") && cs_handoff_dir "$session_dir/.cs" >/dev/null \
            || error "$session_name: .cs/private dangles after the open checked it (vault unmounted mid-launch?). Mount it, then reopen."
        pending_handoff=$(_pending_handoff_pick "$session_dir")
        # Reopened here after a run under Codex: its conversation is the newer
        # one, and an attended open offers to carry it over (lib/47-transplant.sh).
        local transplant_from="" transplant_id="" transplant_size="" transplant_uuid="" transplant_file=""
        local do_transplant=""
        if [ "$intent" = auto ] && [ -z "$spawn_kick" ] && cs_interactive; then
            _claude_transplant_prepare "$session_dir"
        fi
        # A spawned launch is unattended: take the default (resume) instead
        # of parking the tmux window on an interactive ask. So is an explicit
        # --resume, and an open with no terminal to ask on. Unbound, the
        # default is fresh, and a pending handoff waits for an attended open.
        # --from-handoff (and the relaunch of a cs -switch) is the r answer,
        # unasked; a switch relaunched with --resume resumes, and its handoff
        # rides along as the first message (lib/78-switch.sh).
        if [ "$intent" = handoff ]; then
            if [ -z "$pending_handoff" ]; then
                printf 'Error: %s\n' "$(_switch_no_handoff_message "$session_name")" >&2
                return 1
            fi
            printf "${DIM}Continuing from handoff:${NC} %s%b\n" "$(basename "$pending_handoff")" \
                "$(_switch_handoff_origin "$pending_handoff" "$session_dir")"
            response=r
        elif [ "$intent" = resume ] && [ -n "${_cs_switch_resume:-}" ] && [ -n "$claude_session_id" ]; then
            response=switch-resume
        elif [ "$intent" = resume ] || [ -n "$spawn_kick" ] || ! cs_interactive; then
            response=""
            [ -n "$claude_session_id" ] || response="n"
        elif [ -z "$claude_session_id" ] && [ -z "$pending_handoff" ] && [ -z "$transplant_from" ]; then
            response="n"
        else
            # From the status line's crit threshold the ask defaults to a
            # fresh conversation: one line above it says so, and the default
            # mark moves off resume. That conversation picks up a pending
            # handoff, r, only when the bound conversation wrote it, its
            # parent, and no merge is armed: otherwise it is n and the handoff
            # waits. One from another checkout, or an older one an earlier
            # conversation here wrote, is the user's to choose: armed by a key
            # they did not mean for it, SessionStart would mark it consumed.
            # And r displaces the merge -finish armed for this launch, which
            # only a typed r may do; n keeps it. From the warn threshold up
            # to crit, a line in the same ink gives the reading and points at
            # n, and the ask, its default and every key keep their meaning.
            # The status line stamps the figure per session, not per
            # conversation, so the line calls it the last reading in this
            # session and claims no more.
            local _resume_default=' · default' _handoff_default='' _fresh_default='' _ask_keys='[Y/n]'
            local _crit_default=n _crit_start='a fresh conversation' _crit_press='Press y to resume.'
            [ -z "$transplant_from" ] \
                || _crit_press="Press y to carry the $(_transplant_label "$transplant_from") conversation over."
            if [ "$ctx_heat" = crit ]; then
                _resume_default=''
                _ask_keys="[y/${BOLD}N${NC}]"
                if [ -n "$pending_handoff" ] && [ -z "$merge_kick" ] \
                    && [ "$(_handoff_parent "$pending_handoff")" = "$claude_session_id" ]; then
                    _crit_default=r
                    _crit_start='a fresh conversation from the handoff'
                    _handoff_default=' · default'
                else
                    _fresh_default=' · default'
                fi
                printf "${BOLD}${CRIT}%s${NC}\n" "${ICON_CTX} The last context reading in this session was ${ctx_pct}%, so ${_crit_start} is the default. ${_crit_press}"
            elif [ "$ctx_heat" = warn ]; then
                printf "${BOLD}${CRIT}%s${NC}\n" "${ICON_CTX} The last context reading in this session was ${ctx_pct}%. Press n for a fresh conversation."
            fi
            if [ -n "$transplant_from" ]; then
                # The carry-over offer, with the handoff's rows when one waits.
                if [ -n "$pending_handoff" ]; then
                    local _t_origin=""
                    _handoff_is_local "$pending_handoff" "$session_dir" \
                        || _t_origin=" ${DIM}(from another checkout)${NC}"
                    printf "${DIM}Rotation handoff pending:${NC} %s%b\n" "$(_cs_plain_name "$(basename "$pending_handoff")" 160)" "$_t_origin"
                fi
                local _t_default=y
                [ "$ctx_heat" != crit ] || _t_default=$_crit_default
                _transplant_offer_print "$transplant_from" "$transplant_id" claude "$transplant_size" \
                    "$claude_session_id" "$pending_handoff" "$_t_default"
            elif [ -n "$pending_handoff" ]; then
                # Answering blind is the hazard this label exists for: r arms
                # the marker with this basename, and the next SessionStart flips
                # that file to consumed under this machine's UUID — on a
                # colleague's live rotation, that is their artifact being taken.
                local _origin=""
                _handoff_is_local "$pending_handoff" "$session_dir" \
                    || _origin=" ${DIM}(from another checkout)${NC}"
                # .cs/handoffs/ is tracked, so a clone chooses the file name:
                # it is printed as a plain name.
                printf "${DIM}Rotation handoff pending:${NC} %s%b\n" "$(_cs_plain_name "$(basename "$pending_handoff")" 160)" "$_origin"
                # One answer per row, key first, laid out like the already-open
                # menu; the keys stay the letters the one-line ask used.
                echo
                if [ -n "$claude_session_id" ]; then
                    _resume_menu_row y "$GREEN" 'resume' "continue the previous conversation$_resume_default"
                    _resume_menu_row r "$GOLD" 'from handoff' "fresh conversation that picks up the handoff$_handoff_default"
                    _resume_menu_row n "$COMMENT" 'fresh' "fresh conversation; the handoff waits for later$_fresh_default"
                    _resume_menu_row d "$ORANGE" 'discard' 'retire the handoff, then resume'
                else
                    _resume_menu_row r "$GOLD" 'from handoff' 'fresh conversation that picks up the handoff'
                    _resume_menu_row n "$COMMENT" 'fresh' 'fresh conversation; the handoff waits for later · default'
                    _resume_menu_row d "$ORANGE" 'discard' 'retire the handoff, then start fresh'
                fi
                echo
                printf '    %b›%b ' "$GOLD" "$NC"
            else
                printf "${DIM}Continue previous conversation?${NC} ${_ask_keys} "
            fi
            # Single keypress, no Enter needed (mirrors the collision menu).
            # ESC or EOF (piped close) cancels the launch; Enter takes the
            # default: resume via the case's *) arm below, or at crit a fresh
            # conversation, via the r arm for a handoff the bound conversation
            # wrote with no merge armed, and the n arm otherwise.
            IFS= read -rsn1 response || { echo; [ -z "$transplant_file" ] || rm -f "$transplant_file"; exit 130; }
            echo
            case "$response" in $'\e') [ -z "$transplant_file" ] || rm -f "$transplant_file"; exit 130 ;; esac
            # At crit only y resumes, and n starts fresh as it always does.
            # Enter and any key not offered take the crit default, disarm
            # included on the n arm; r and d keep their meaning while a
            # handoff is offered.
            if [ "$ctx_heat" = crit ]; then
                case "$response" in
                    [yYnN]) ;;
                    [rRdD]) [ -n "$pending_handoff" ] || response=$_crit_default ;;
                    [eE]) [ -n "$transplant_from" ] && [ -n "$claude_session_id" ] || response=$_crit_default ;;
                    *) response=$_crit_default ;;
                esac
            fi
        fi
        # e, offered beside a carry-over when this engine has a conversation of
        # its own, resumes that one. Anywhere else it is a key not offered.
        case "$response" in
            [eE]) [ -z "$transplant_from" ] || [ -z "$claude_session_id" ] || response=earlier ;;
        esac
        case "$response" in
            [nN]|[nN][oO])
                _disarm_rotation_marker "$session_dir" "$pending_handoff"
                resume_id=""
                ;;
            [rR])
                if [ -n "$pending_handoff" ]; then
                    mkdir -p "$_marker_dir"
                    printf '%s\n' "$(basename "$pending_handoff")" > "$_marker_dir/pending-handoff"
                    echo ""
                    # r is the user explicitly choosing the rotation handoff
                    # over resuming; a merge armed moments earlier must not
                    # silently override the choice they just made.
                    if [ -n "$merge_kick" ]; then
                        warn "Rotation handoff takes this launch; re-run: cs $session_name -finish $merge_feature"
                    fi
                    [ -z "$transplant_file" ] || rm -f "$transplant_file"
                    _exec_fresh_rebind "$session_name" "$session_dir" handoff "$(basename "$pending_handoff")" "$spawn_kick" ""
                    return $?
                fi
                # r without a pending handoff was never offered. At crit the
                # ask has already turned it into n, so it reaches here only
                # below crit, where the default is resume (or the carry-over
                # when one is offered), disarm included.
                _disarm_rotation_marker "$session_dir"
                resume_id="$claude_session_id"
                [ -z "$transplant_from" ] || do_transplant=1
                ;;
            [dD])
                # Nothing survives d: it retires the handoff it was offered, and
                # an orphaned marker had none to begin with.
                _disarm_rotation_marker "$session_dir"
                if [ -n "$pending_handoff" ]; then
                    _handoff_set_status "$pending_handoff" discarded || true
                    printf "${DIM}Handoff discarded:${NC} %s\n" "$(basename "$pending_handoff")"
                fi
                # d without a pending handoff was never offered. As with r, it
                # reaches here only below crit, where the default is resume.
                # Beside a carry-over, d retires the handoff and carries over.
                resume_id="$claude_session_id"
                [ -z "$transplant_from" ] || do_transplant=1
                ;;
            earlier)
                # Never typed: e, beside a carry-over, resuming this engine's
                # own conversation instead. The handoff waits, as on y.
                _disarm_rotation_marker "$session_dir" "$pending_handoff"
                resume_id="$claude_session_id"
                ;;
            switch-resume)
                # Never typed (one keypress is read): set above for a switch
                # relaunched with --resume. Spends the armed handoff and makes
                # it this resume's prompt.
                _switch_resume_handoff "$session_dir" "$claude_session_id" launch_prompt
                resume_id="$claude_session_id"
                ;;
            *)
                # y, and below crit Enter or any key not offered. Also the
                # unattended spawn path and --resume, which resume without
                # asking.
                _disarm_rotation_marker "$session_dir" "$pending_handoff"
                # --resume <uuid>, never --continue: the uuid names the exact
                # conversation, while --continue means "most recent" and may
                # resolve to a sibling Claude session the user ran in a
                # different terminal between cs launches. Empty on an unbound
                # session, which the fresh path below starts. Beside a
                # carry-over, y takes it instead.
                resume_id="$claude_session_id"
                [ -z "$transplant_from" ] || do_transplant=1
                ;;
        esac
        echo ""
    fi

    # y on a carry-over: the converted Codex thread becomes a new Claude
    # conversation that Claude resumes, staged as this engine's binding with
    # reason transplant; SessionStart commits it once Claude has it open. When
    # it cannot be placed or staged, one line says so and the launch does what
    # y did before: resume this engine's own conversation, or start fresh.
    if [ -n "${do_transplant:-}" ]; then
        local _t_label _t_dest _t_sum
        _t_label=$(_transplant_label "$transplant_from")
        _t_dest="$(_claude_project_dir "$session_dir")/$transplant_uuid.jsonl"
        if _claude_transplant_place "$session_dir" "$transplant_file" "$transplant_uuid"; then
            _t_sum=$(cksum < "$_t_dest") || _t_sum=""
            if cs_binding_stage "$session_dir" claude "$claude_session_id" "$transplant_uuid" transplant "" \
                "$transplant_from:$transplant_id"; then
                printf "${DIM}Carrying over the %s conversation:${NC} %s ${DIM}(%s)${NC}\n" \
                    "$_t_label" "${transplant_id:0:8}" "$transplant_size"
                # The way back: an in-app /resume rebinds through SessionStart.
                [ -z "$claude_session_id" ] \
                    || printf "${DIM}The earlier Claude conversation stays. To return to it, in Claude:${NC} /resume %s\n" "$claude_session_id"
                export CS_CLAUDE_SESSION_ID="$transplant_uuid"
                local rc=0
                _claude_launch_args "$session_name" "$launch_prompt" --name "$claude_name" --resume "$transplant_uuid"
                # shellcheck disable=SC2086
                cs_run_child $CLAUDE_CODE_BIN "${_CS_CLAUDE_ARGS[@]}" || rc=$?
                if [ "$rc" -ne 0 ] && [ "$(cs_binding_read "$session_dir" claude 2>/dev/null)" != "$transplant_uuid" ]; then
                    # Claude failed before SessionStart bound it. Left as cs
                    # placed it, the conversion is removed, or the next open
                    # would name it as a newer conversation opened outside cs;
                    # one Claude wrote to holds the user's turns and stays.
                    if [ -n "$_t_sum" ] && [ "$(cksum 2>/dev/null < "$_t_dest")" = "$_t_sum" ]; then
                        rm -f "$_t_dest"
                    fi
                    if [ -e "$_t_dest" ]; then
                        printf 'Claude did not open the carried-over conversation; the binding is unchanged. To continue it: claude --resume %s\n' "$transplant_uuid" >&2
                    else
                        printf 'Claude did not open the carried-over conversation; the binding is unchanged. Reopen to be asked again.\n' >&2
                    fi
                fi
                return "$rc"
            fi
            rm -f "$_t_dest"
        fi
        if [ -n "$claude_session_id" ]; then
            printf 'cs: could not carry the %s conversation over; resuming the earlier Claude conversation.\n' "$_t_label" >&2
        else
            printf 'cs: could not carry the %s conversation over; starting a fresh conversation.\n' "$_t_label" >&2
        fi
        resume_id="$claude_session_id"
    fi
    [ -z "${transplant_file:-}" ] || rm -f "$transplant_file"

    if [ -n "$resume_id" ]; then
        # Resume errors keep the exact binding. Creating a replacement is
        # an explicit --fresh choice, independent of how quickly native exit occurs.
        local rc=0
        _claude_launch_args "$session_name" "$launch_prompt" --name "$claude_name" --resume "$resume_id"
        # shellcheck disable=SC2086
        cs_run_child $CLAUDE_CODE_BIN "${_CS_CLAUDE_ARGS[@]}" || rc=$?
        if [ "$rc" -ne 0 ]; then
            printf 'Could not resume the recorded Claude conversation; binding preserved. Retry or run: cs %s --engine claude --fresh\n' "$session_name" >&2
        fi
        return "$rc"
    else
        # Fresh-spawn path. Three sub-cases:
        #   - is_new=true: pass --session-id <pre-allocated-uuid> so claude
        #     adopts the UUID create_session_structure wrote into README.
        #   - is_new=false (an explicit --fresh, the user said n, or the session
        #     has no recorded conversation): stage a fresh UUID and pass it to
        #     native startup. SessionStart acknowledges and commits it.
        #   - is_new=true with no claude_session_id (create_session_structure
        #     always writes one; handled defensively): naked exec.
        if [ "$is_new" = "true" ] && [ -n "$claude_session_id" ]; then
            _claude_launch_args "$session_name" "$launch_prompt" --name "$claude_name" --session-id "$claude_session_id"
            # shellcheck disable=SC2086
            cs_run_child $CLAUDE_CODE_BIN "${_CS_CLAUDE_ARGS[@]}"
        elif [ "$is_new" = "false" ]; then
            _disarm_rotation_marker "$session_dir"
            # An explicit --fresh never asked anything, so it is not a decline.
            local _rebind_reason=declined-resume
            [ "$intent" = fresh ] && _rebind_reason=fresh
            [ -n "$claude_session_id" ] || _rebind_reason=fresh
            _exec_fresh_rebind "$session_name" "$session_dir" "$_rebind_reason" "" "$spawn_kick" "$merge_kick"
        else
            _claude_launch_args "$session_name" "$launch_prompt" --name "$claude_name"
            # shellcheck disable=SC2086
            cs_run_child $CLAUDE_CODE_BIN "${_CS_CLAUDE_ARGS[@]}"
        fi
    fi
}

# claude's arguments for one start, in _CS_CLAUDE_ARGS: the rails of the
# session's unattended run while it is going (_unattended_add_rails), then the
# site's own arguments, then the launch prompt when there is one, in claude's
# one positional slot. Every site that starts claude builds its command line
# here, so none can start a going run without its rails. A start of a going
# run, fresh or a resume, whose launch prompt is none, or only the /color
# re-apply, which runs no model turn, takes the run's prompt for its queue
# (_unattended_start_prompt) in its place, so the run works on with nobody
# there to type; the color is applied again at the first start once the
# run has ended. Claude Code may switch a fresh start in bypassPermissions
# to auto mode, and skips that switch when the start has a prompt or
# resumes (read from the 2.1.332 bundle). Once cs_run_child hands claude
# its start (_unattended_start_handed_over), a refusal is no longer the
# run's start: a run that open recorded running is going, and nobody is
# mailed or parked for a later refusal (_unattended_refused_start). In code-sessions the launch's own
# choices (_cs_native_launch_options, read from the caller's
# CS_NATIVE_LAUNCH_ARGS) come between the rails and the site's arguments:
# the model and effort always, the permission mode only outside a going run,
# whose rails set bypassPermissions and must not be overridden.
_CS_CLAUDE_ARGS=()
_claude_launch_args() {  # session_name, launch_prompt, site arguments...
    local name="$1" prompt="$2"
    shift 2
    _CS_CLAUDE_ARGS=()
    _unattended_add_rails "$name"
    # _cs_native_launch_options builds Claude's options as option-value
    # pairs, so they are walked pair by pair: a value that reads like an
    # option (a model named --permission-mode) is never taken for one.
    local -a native=(${CS_NATIVE_LAUNCH_ARGS[@]+"${CS_NATIVE_LAUNCH_ARGS[@]}"})
    local i=0
    while [ "$i" -lt "${#native[@]}" ]; do
        if [ "${native[$i]}" != --permission-mode ] || ! _unattended_rails_on "$name"; then
            _CS_CLAUDE_ARGS+=("${native[@]:$i:2}")
        fi
        i=$((i + 2))
    done
    _CS_CLAUDE_ARGS+=("$@")
    case "$prompt" in
        ''|'/color '*)
            if _unattended_rails_on "$name" \
                && { ! prompt=$(_unattended_start_prompt "$name") || [ -z "$prompt" ]; }; then
                error "$name: cs could not read the unattended run's queue in $SESSIONS_ROOT/$name/.cs, so it cannot give the start the prompt that sets the run working. Fix it, then reopen."
            fi
            ;;
    esac
    [ -z "$prompt" ] || _CS_CLAUDE_ARGS+=("$prompt")
    # code-sessions starts claude as its child, which can still fail before
    # claude starts (cs_run_child), so the start window ends there instead
    # (_unattended_start_handed_over), where hex ends it here and execs.
}

# Locate the bound conversation's transcript for the launch card and context
# prompt: first in the session's project dir, then in the parent repo's project
# dir after validating a relocated worktree transcript. Prints the path; fails
# when there is none. Native resumes remain supervised and do not require this
# lookup to succeed; migration's Phase 8 binding uses conversation discovery.
_conversation_transcript() {  # session_dir, conversation id
    local file
    file="$(_claude_project_dir "$1")/$2.jsonl"
    if [ -f "$file" ]; then
        printf '%s\n' "$file"
        return 0
    fi
    _relocated_worktree_transcript "$1" "$2"
}

# The transcript of a session's conversation once `claude --worktree` has
# exited: Claude Code moves it into the parent repo's project dir, and
# `claude --resume <id>` run from the worktree still finds it there (measured
# on 2.1.289). That dir also holds the parent's own conversations, so the file
# counts only when it began in this worktree, by the record and first-prompt
# checks of _discover_worktree_uuid_in, applied to that one file: the worktree
# can hold older conversations than its newest, and the parent's other files
# are never read. Discovery's bystander test is not applied: the id is the
# session's already, and that test reads the first prompt's whole line, so a
# prompt that only names the teammate frame would unbind it. The base dir is
# the session's own, which is where the claude cs launches for this session
# reads. Prints the path; fails when the session is no linked worktree or the
# conversation did not begin in it.
_relocated_worktree_transcript() {  # session_dir, conversation id
    local git_dir common parent proj
    git_dir=$(_git_path_abs "$1" --git-dir) || return 1
    common=$(_git_path_abs "$1" --git-common-dir) || return 1
    [ "$git_dir" -ef "$common" ] && return 1
    parent=$(cd -- "$common/.." 2>/dev/null && pwd -P) || return 1
    proj="$(dirname "$(_claude_project_dir "$1")")/$(_claude_encode_path "$parent")"
    [ -f "$proj/$2.jsonl" ] || return 1
    _is_worktree_started_transcript "$proj/$2.jsonl" "$(_worktree_json_path "$1")" || return 1
    printf '%s\n' "$proj/$2.jsonl"
}

# Follow a chain of symlinks to the file at its end, portably (BSD readlink
# has no -f before macOS 12.3). Prints the final path.
_resolve_symlink_file() {  # path
    local path="$1" target
    while [ -L "$path" ]; do
        target=$(readlink "$path") || break
        case "$target" in
            /*) path="$target" ;;
            *)  path="$(dirname "$path")/$target" ;;
        esac
    done
    printf '%s\n' "$path"
}

# Give a claude launched inside tmux under iTerm2 the tab it gets when iTerm2
# runs it directly: the progress loader along the top of the tab and the
# Claude icon beside its title. Neither reaches the tab on its own through tmux.
#
# Loader: Claude Code sends its progress escape (OSC 9;4, wrapped for tmux
# passthrough) only when TERM_PROGRAM names iTerm.app at 3.6.6 or later, and
# tmux replaces TERM_PROGRAM with its own name. iTerm2's real name and version
# are still in LC_TERMINAL and LC_TERMINAL_VERSION, so claude gets those.
# Claude Code also reads iTerm.app in TERM_PROGRAM with a TERM that is not
# screen* or tmux* as tmux -CC; that holds only when the attached client is in
# control mode, so in plain tmux with such a TERM claude keeps tmux's name.
#
# Icon: iTerm2 picks a tab's icon from the job's process name, and under tmux
# that name is the one tmux reports, the basename of the executable file. The
# native installer runs versions/<version> through a symlink, so the name is
# the version number. A hard link named claude to the same file carries the
# right name. It lives in a directory per version and goes when the installer
# removes that version; a launch that cannot make it runs claude as before.
# The command word of CLAUDE_CODE_BIN is linked only when it resolves to a
# versions/<version> file, the native installer's layout; the words after it
# stay as given. Any other binary or install is run as given.
_iterm_tab_through_tmux() {
    [ -n "${TMUX:-}" ] && [ "${LC_TERMINAL:-}" = iTerm2 ] && [ -z "${CS_NO_ITERM2:-}" ] || return 0

    if [ "${TERM_PROGRAM:-}" != iTerm.app ] && [ -n "${LC_TERMINAL_VERSION:-}" ]; then
        local control_mode
        control_mode=$(_tmux display-message -p '#{client_control_mode}' 2>/dev/null) || control_mode=""
        case "$control_mode:${TERM:-}" in
            1:*|*:screen*|*:tmux*)
                export TERM_PROGRAM=iTerm.app
                export TERM_PROGRAM_VERSION="$LC_TERMINAL_VERSION"
                ;;
        esac
    fi

    local word rest found real link version
    word=$(_claude_bin_word)
    [ -n "$word" ] || return 0
    rest="${CLAUDE_CODE_BIN#*"$word"}"
    found=$(command -v "$word" 2>/dev/null) || return 0
    real=$(_resolve_symlink_file "$found")
    # Only the native installer's versions/<version> file is self-contained;
    # an npm cli.js loads files beside it, which a hard link elsewhere loses.
    # The file must sit directly in a versions directory and be named by a
    # dotted version number alone.
    version="${real##*/}"
    [ "${real%/*}" != "$real" ] && [ "$(basename "${real%/*}")" = versions ] || return 0
    case "$version" in
        *[!0-9.]*|.*|*.|*..*) return 0 ;;
        *.*.*) ;;
        *) return 0 ;;
    esac
    # Every launch site expands CLAUDE_CODE_BIN unquoted, since a user value
    # may carry arguments, so a path with whitespace would split there.
    local links="${CS_DATA_DIR:-$HOME/.local/share/cs}/claude"
    case "$links" in *[[:space:]]*) return 0 ;; esac
    # One directory per version: a launch that resolved this version runs it
    # even if another launch links a newer one before this one execs.
    link="$links/$version/claude"
    if ! [ "$link" -ef "$real" ]; then
        mkdir -p "$(dirname "$link")" 2>/dev/null || return 0
        # Link beside the target name and rename over it, so a concurrent
        # launch never finds the name missing.
        ln -f "$real" "$link.$$" 2>/dev/null || return 0
        mv -f "$link.$$" "$link" 2>/dev/null || { rm -f "$link.$$"; return 0; }
    fi
    # A launch marks the directory it picked; another launch may still be
    # waiting to exec that link, at the resume prompt for one.
    touch "$(dirname "$link")" 2>/dev/null || true
    # A link keeps its file's data alive after the installer removes the
    # version; drop those nobody has picked for a day. A claude still running
    # from one keeps its copy. Two launches can prune the same directory, so
    # a removal that finds it gone is not an error.
    # Do not re-fix: a prune can still race a launch that picks the same
    # directory between find and rm, but only if the installer removes that
    # version's file in the same moment. It removes only versions that are
    # no longer current, and a launch only picks the current one (Codex
    # review round 3, accepted 2026-10-05).
    local old
    while IFS= read -r old; do
        [ -e "$(dirname "$real")/$(basename "$old")" ] && continue
        { rm -f "$old/claude"; rmdir "$old"; } 2>/dev/null || true
    done < <(find "$links" -mindepth 1 -maxdepth 1 -type d -mtime +1 2>/dev/null)
    CLAUDE_CODE_BIN="$link$rest"
}

# Run secrets subcommand
