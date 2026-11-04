#!/usr/bin/env bash
# Control five panes in one stacked Zellij tab, without replacing session UI.
set -euo pipefail

PROJECT="${HYDRA_PROJECT_DIR:-$HOME/gh/hydra-eth-bundle}"
TAB_NAME="${HYDRA_ZELLIJ_TAB_NAME:-Hydra}"
WAIT_SECONDS="${HYDRA_ZELLIJ_WAIT_SECONDS:-120}"
NAMES=(hruns hrunv runs runv nix-shell)

usage() {
    cat <<'HELP'
Usage: hydra-zellij <command>

  start     Create the Hydra tab if absent; otherwise restart all five panes
  reset     Same as start: create if absent, otherwise restart all five panes
  restart   Alias for start/reset
  stop      Stop all five, wait for exit statuses, then close the tab
  status    Show the state of all five panes
  focus     Switch to the existing Hydra tab
  close     Alias for stop
  help      Show this help

Panes (all under $HOME/gh/hydra-eth-bundle by default):
  hruns      nix develop -c bash -ic hruns
  hrunv      nix develop -c bash -ic hrunv
  runs       nix develop -c bash -ic runs
  runv       nix develop -c bash -ic runv
  nix-shell  nix develop  (interactive)

Configuration:
  HYDRA_PROJECT_DIR          override project directory
  HYDRA_ZELLIJ_WAIT_SECONDS  stop timeout (default: 120)
  HYDRA_ZELLIJ_TAB_NAME      tab name (default: Hydra)

Inside Zellij: commands target the current session.
Outside Zellij: commands target only the existing session named "m";
                this script never creates that session.

Run start/reset/stop/close from an UNMANAGED Zellij pane or tab (or outside
Zellij); do not restart the pane in which this controller itself is running.
HELP
}

error() { printf 'hydra-zellij: %s\n' "$*" >&2; exit 1; }
info()  { printf 'hydra-zellij: %s\n' "$*"; }

case "${1:-help}" in
    help|-h|--help) usage; exit 0 ;;
    start|reset|restart|stop|status|focus|close) ACTION=$1 ;;
    *) usage >&2; exit 2 ;;
esac
[[ $# == 1 ]] || { usage >&2; exit 2; }

# Keep the caller's current session when inside Zellij. Otherwise direct all
# actions to the fixed, already-running "m" session, without attaching or
# creating a session. This applies to every action, including JSON queries.
TARGET_SESSION="${ZELLIJ_SESSION_NAME:-m}"
ZELLIJ_TARGET_ARGS=()
if [[ -z "${ZELLIJ_SESSION_NAME:-}" ]]; then
    ZELLIJ_TARGET_ARGS=(--session "$TARGET_SESSION")
fi

zellij_action() {
    command zellij "${ZELLIJ_TARGET_ARGS[@]}" action "$@"
}

for cmd in zellij jq sha256sum flock; do
    command -v "$cmd" >/dev/null || error "missing command: $cmd"
done
[[ "$WAIT_SECONDS" =~ ^[0-9]+$ ]] && ((WAIT_SECONDS > 0)) || error 'HYDRA_ZELLIJ_WAIT_SECONDS must be a positive integer'

# Read-only probe: don't silently start another Zellij session.
if ((${#ZELLIJ_TARGET_ARGS[@]})); then
    zellij_action list-tabs --json >/dev/null 2>&1 ||
        error "existing Zellij session '$TARGET_SESSION' is not reachable; start it separately (this command will not create it)"
fi

# Persist pane IDs per session, and serialize changes to avoid overlapping resets.
RUNTIME="${XDG_RUNTIME_DIR:-/tmp}/hydra-zellij-$(id -u)"
mkdir -p -m 700 -- "$RUNTIME"
SESSION_KEY=$(printf '%s' "$TARGET_SESSION" | sha256sum | cut -c1-16)
STATE="$RUNTIME/$SESSION_KEY.state"
exec 9>"$RUNTIME/$SESSION_KEY.lock"
flock -x 9

TAB_ID=''
PANE_IDS=()
EXIT_SNAPSHOT=''

load_state() {
    [[ -f "$STATE" ]] || return 1
    local -a saved
    mapfile -t saved < "$STATE"
    ((${#saved[@]} == 6)) || error "invalid state file: $STATE (expected tab ID + 5 pane IDs)"
    TAB_ID=${saved[0]}
    PANE_IDS=("${saved[@]:1}")
    [[ $TAB_ID =~ ^[0-9]+$ ]] || error "invalid tab ID in $STATE"
    local pane
    for pane in "${PANE_IDS[@]}"; do
        [[ $pane =~ ^terminal_[0-9]+$ ]] || error "invalid pane ID: $pane"
    done
}

tab_exists() {
    zellij_action list-tabs --json |
        jq -e --argjson t "$1" --arg n "$TAB_NAME" 'any(.[]; .tab_id == $t and .name == $n)' >/dev/null
}

pane_state() {
    local json=$1 pane=$2 id=${2#terminal_}
    jq -r --argjson id "$id" --argjson tab "$TAB_ID" '
      [.[] | select(.tab_id == $tab and .is_plugin == false and .id == $id) | .exited] |
      if length == 0 then "missing" elif .[0] == true then "exited" else "running" end
    ' <<< "$json"
}

# Refuse to kill the calling pane; that would interrupt this script mid-reset.
ensure_external_caller() {
    local current=${ZELLIJ_PANE_ID:-}
    local pane
    for pane in "${PANE_IDS[@]}"; do
        if [[ "$current" == "${pane#terminal_}" || "$current" == "$pane" ]]; then
            error 'run this operation from another (unmanaged) Zellij pane/tab'
        fi
    done
}

validate_panes() {
    local snapshot pane state
    tab_exists "$TAB_ID" || error "managed tab $TAB_ID no longer exists; run 'hydra-zellij start'"
    snapshot=$(zellij_action list-panes --json)
    for pane in "${PANE_IDS[@]}"; do
        state=$(pane_state "$snapshot" "$pane")
        [[ $state != missing ]] || error "managed pane $pane is missing; not touching other panes"
    done
}

persist_state() {
    local tmp
    tmp=$(mktemp "$STATE.XXXXXXXX")
    printf '%s\n' "$TAB_ID" "${PANE_IDS[@]}" > "$tmp"
    mv -f -- "$tmp" "$STATE"
}

# Recover after a lost state file, but only when the tab is unambiguous and
# contains exactly the five named panes created by this controller.
recover_named_tab() {
    local candidate snapshot n pane_id pane_count
    candidate=$(zellij_action list-tabs --json | jq -r --arg n "$TAB_NAME" '
        [.[] | select(.name == $n) | .tab_id] |
        if length == 0 then "absent"
        elif length == 1 then (.[0] | tostring)
        else "multiple" end
    ')
    [[ $candidate != absent ]] || return 1
    [[ $candidate != multiple ]] || error "more than one tab named '$TAB_NAME'; cannot identify managed panes"
    [[ $candidate =~ ^[0-9]+$ ]] || error "unexpected tab ID: $candidate"
    TAB_ID=$candidate

    snapshot=$(zellij_action list-panes --json)
    pane_count=$(jq --argjson t "$TAB_ID" '[.[] | select(.tab_id == $t and .is_plugin == false)] | length' <<< "$snapshot")
    ((pane_count == ${#NAMES[@]})) || error "tab '$TAB_NAME' exists but has $pane_count terminal panes, not five; refusing to manage unknown tab"

    PANE_IDS=()
    for n in "${NAMES[@]}"; do
        pane_id=$(jq -r --argjson t "$TAB_ID" --arg n "$n" '
            [.[] | select(.tab_id == $t and .is_plugin == false and .title == $n) | .id] |
            if length == 1 then "terminal_\(.[0])" else "" end
        ' <<< "$snapshot")
        [[ $pane_id =~ ^terminal_[0-9]+$ ]] || error "cannot safely recover tab '$TAB_NAME': expected one pane titled '$n'"
        PANE_IDS+=("$pane_id")
    done
    persist_state
    info "recovered existing Hydra tab $TAB_ID and all five named panes"
    return 0
}

# Returns success only when an identifiable managed tab exists. State files
# are only hints; tab and pane IDs are checked against the live session.
managed_tab_exists() {
    if load_state; then
        if tab_exists "$TAB_ID"; then
            validate_panes
            return 0
        fi
        rm -f -- "$STATE"
        TAB_ID=''
        PANE_IDS=()
    fi
    recover_named_tab
}

create_new_tab() {
    [[ -f "$PROJECT/flake.nix" ]] || error "no flake.nix found in $PROJECT"

    info "creating five-pane Hydra tab in $PROJECT"
    # Do NOT supply --layout: preserve the user's existing tab/status bars.
    TAB_ID=$(zellij_action new-tab --name "$TAB_NAME" --cwd "$PROJECT" \
        -- bash -lc 'exec nix develop -c bash -ic hruns')
    [[ "$TAB_ID" =~ ^[0-9]+$ ]] || error "new-tab did not return a numeric tab ID: $TAB_ID"

    # Newly-created first pane is discovered via the tab ID.
    local snapshot first=''
    local attempt
    for ((attempt=0; attempt<40; attempt++)); do
        snapshot=$(zellij_action list-panes --json)
        first=$(jq -r --argjson tab "$TAB_ID" '
            [.[] | select(.tab_id == $tab and .is_plugin == false) | .id] |
            if length > 0 then "terminal_\(.[0])" else "" end
        ' <<< "$snapshot")
        [[ -n "$first" ]] && break
        sleep 0.1
    done
    [[ -n "$first" ]] || error 'new tab created, but its initial pane was not found'
    PANE_IDS=("$first")

    # The first pane exists already. Append the other four to the same tab.
    local name pane
    for name in hrunv runs runv; do
        pane=$(zellij_action new-pane --tab-id "$TAB_ID" --stacked \
            --name "$name" --cwd "$PROJECT" \
            -- bash -lc "exec nix develop -c bash -ic $name")
        [[ "$pane" =~ ^terminal_[0-9]+$ ]] || error "unexpected $name pane ID: $pane"
        PANE_IDS+=("$pane")
    done
    pane=$(zellij_action new-pane --tab-id "$TAB_ID" --stacked \
        --name nix-shell --cwd "$PROJECT" -- nix develop)
    [[ "$pane" =~ ^terminal_[0-9]+$ ]] || error "unexpected nix-shell pane ID: $pane"
    PANE_IDS+=("$pane")
    zellij_action rename-pane --pane-id "$first" hruns

    # Explicitly guarantee one stack containing all five pane IDs.
    zellij_action stack-panes -- "${PANE_IDS[@]}"

    # Write state only when all panes are created and grouped successfully.
    persist_state
    info "ready (tab $TAB_ID): ${NAMES[*]}"
}

status() {
    if ! managed_tab_exists; then
        info 'no managed Hydra tab; run hydra-zellij start'
        return 0
    fi
    local snapshot i
    snapshot=$(zellij_action list-panes --json)
    printf 'Tab: %s | project: %s\n' "$TAB_ID" "$PROJECT"
    for i in "${!PANE_IDS[@]}"; do
        printf '%-10s %-14s %s\n' "${NAMES[$i]}" "${PANE_IDS[$i]}" \
            "$(pane_state "$snapshot" "${PANE_IDS[$i]}")"
    done
}

focus_tab() {
    managed_tab_exists || error 'no managed tab; run hydra-zellij start'
    zellij_action go-to-tab-by-id "$TAB_ID"
}

# Query the shell's state after interrupts, then explicitly exit the interactive
# `nix develop` shell. Ctrl+C alone does NOT exit an interactive shell.
leave_devshell() {
    local shell_pane=${PANE_IDS[4]} snapshot s
    snapshot=$(zellij_action list-panes --json)
    s=$(pane_state "$snapshot" "$shell_pane")
    [[ $s != running ]] && return 0
    zellij_action send-keys --pane-id "$shell_pane" 'Ctrl c'
    sleep 0.4
    snapshot=$(zellij_action list-panes --json)
    s=$(pane_state "$snapshot" "$shell_pane")
    [[ $s != running ]] && return 0
    zellij_action send-keys --pane-id "$shell_pane" 'Ctrl d'

    local until=$((SECONDS + 2))
    while ((SECONDS < until)); do
        snapshot=$(zellij_action list-panes --json)
        s=$(pane_state "$snapshot" "$shell_pane")
        [[ $s != running ]] && return 0
        sleep 0.2
    done

    # Fallback for interactive shells that ignore Ctrl+D.
    snapshot=$(zellij_action list-panes --json)
    s=$(pane_state "$snapshot" "$shell_pane")
    if [[ $s == running ]]; then
        zellij_action write-chars --pane-id "$shell_pane" 'exit'
        zellij_action send-keys --pane-id "$shell_pane" Enter
    fi
}

wait_for_all_exited() {
    local deadline=$((SECONDS + WAIT_SECONDS))
    local json pane s all
    while :; do
        json=$(zellij_action list-panes --json)
        all=true
        for pane in "${PANE_IDS[@]}"; do
            s=$(pane_state "$json" "$pane")
            [[ $s != missing ]] || error "pane $pane disappeared during shutdown"
            [[ $s == exited ]] || all=false
        done
        if [[ "$all" == true ]]; then
            EXIT_SNAPSHOT=$json
            return 0
        fi
        ((SECONDS < deadline)) || error "shutdown timed out (${WAIT_SECONDS}s); not restarting"
        sleep 0.25
    done
}

# After every command pane has exited, show the actual exit codes reported
# by Zellij. SIGINT commonly produces a nonzero status; stop still succeeds
# as long as every pane terminated and the tab was closed.
report_exit_codes() {
    local i pane id code
    info 'all five panes exited; final exit codes:'
    for i in "${!PANE_IDS[@]}"; do
        pane=${PANE_IDS[$i]}
        id=${pane#terminal_}
        code=$(jq -r --argjson tab "$TAB_ID" --argjson id "$id" '
            [.[] | select(.tab_id == $tab and .is_plugin == false and .id == $id) | .exit_status] |
            if length == 0 or .[0] == null then "unavailable" else (.[0] | tostring) end
        ' <<< "$EXIT_SNAPSHOT")
        printf '  %-10s %-14s exit=%s\n' "${NAMES[$i]}" "$pane" "$code"
    done
}

# Only call this with a validated managed tab and from an unmanaged pane.
stop_and_wait() {
    local snapshot pane s i
    info 'sending Ctrl+C to running service panes...'
    snapshot=$(zellij_action list-panes --json)
    # Stop viewers first, then backends; do not rely on the focused pane.
    for i in 3 1 2 0; do
        pane=${PANE_IDS[$i]}
        s=$(pane_state "$snapshot" "$pane")
        if [[ $s == running ]]; then
            zellij_action send-keys --pane-id "$pane" 'Ctrl c'
        fi
    done
    info 'leaving the interactive nix develop shell...'
    leave_devshell
    info "waiting up to ${WAIT_SECONDS}s for all five to exit..."
    wait_for_all_exited
    report_exit_codes
}

# Both start and reset are deliberately identical:
# create the tab if absent, otherwise stop/wait/rerun all five panes.
ensure_running() {
    if ! managed_tab_exists; then
        create_new_tab
        return 0
    fi

    ensure_external_caller
    info "Hydra tab $TAB_ID already exists; restarting all five panes"
    stop_and_wait
    info 'rerunning all five pane commands...'
    local pane
    for pane in "${PANE_IDS[@]}"; do
        zellij_action send-keys --pane-id "$pane" Enter
    done
    info "restart requested for tab $TAB_ID"
}

# Unlike old 'stop', this always closes the managed tab once every process
# has exited. Missing tab is already stopped, so stop is idempotent.
stop_and_close() {
    if ! managed_tab_exists; then
        info 'Hydra tab is already stopped (no managed tab found)'
        return 0
    fi

    ensure_external_caller
    stop_and_wait
    zellij_action close-tab-by-id "$TAB_ID"
    rm -f -- "$STATE"
    TAB_ID=''
    PANE_IDS=()
    info 'managed Hydra tab closed'
}

case "$ACTION" in
    start|reset|restart) ensure_running ;;
    stop|close)         stop_and_close ;;
    status)             status ;;
    focus)              focus_tab ;;
esac
