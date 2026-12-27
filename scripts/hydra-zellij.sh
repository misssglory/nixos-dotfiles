#!/usr/bin/env bash
# Hydra services and configurable interactive shells in one Zellij pane stack.
set -euo pipefail

PROJECT="${HYDRA_PROJECT_DIR:-$HOME/gh/hydra-eth-bundle}"
TAB_NAME="${HYDRA_ZELLIJ_TAB_NAME:-Hydra}"
WAIT_SECONDS="${HYDRA_ZELLIJ_WAIT_SECONDS:-120}"
RUNV_SETTING="${HYDRA_ZELLIJ_RUNV:-0}"            # 0 = no runv pane (default)
SHELL_COUNT="${HYDRA_ZELLIJ_SHELLS:-1}"          # 1..12 interactive nix shells

usage() {
    cat <<'HELP'
Usage: hydra-zellij <command> [options]

Commands:
  start, reset, restart  Create tab if missing; otherwise restart its panes.
                         If pane configuration changed, recreate only the Hydra tab.
  stop, close           Interrupt panes, exit nix shells, wait, print exit codes,
                         then close the Hydra tab.
  status                Show actual pane names and states.
  focus                 Focus existing Hydra tab.
  help                  Show help.

Options for start/reset/restart:
  --runv                Include the runv viewer pane.
  --no-runv             Exclude runv (default).
  --shells N            Open N interactive 'nix develop' shells (1..12).

Environment defaults (can be set through Home Manager):
  HYDRA_ZELLIJ_RUNV=0         0/1, false/true, no/yes, off/on
  HYDRA_ZELLIJ_SHELLS=1       Number of nix shells (1..12)
  HYDRA_PROJECT_DIR           Default: ~/gh/hydra-eth-bundle
  HYDRA_ZELLIJ_WAIT_SECONDS   Shutdown timeout; default: 120
  HYDRA_ZELLIJ_TAB_NAME       Default: Hydra

Each tab contains one stack with hruns, hrunv, runs, optional runv,
and nix-shell, nix-shell-2, ... for multiple interactive shells.
All panes run in HYDRA_PROJECT_DIR.

Inside Zellij: target current session. Outside Zellij: target only the
existing session 'm' without creating or attaching to it.

Run start/reset/stop from another (unmanaged) pane or external terminal.
HELP
}

error() { printf 'hydra-zellij: ERROR: %s\n' "$*" >&2; exit 1; }
info()  { printf 'hydra-zellij: %s\n' "$*"; }

ACTION="${1:-help}"
case "$ACTION" in
    help|-h|--help) usage; exit 0 ;;
    start|reset|restart|stop|close|status|focus) ;;
    *) usage >&2; exit 2 ;;
esac
shift || true
while (($#)); do
    case "$1" in
        --runv) RUNV_SETTING=1 ;;
        --no-runv) RUNV_SETTING=0 ;;
        --shells)
            (($# >= 2)) || error '--shells needs an integer argument'
            SHELL_COUNT=$2
            shift
            ;;
        --shells=*) SHELL_COUNT=${1#--shells=} ;;
        *) error "unknown option: $1" ;;
    esac
    case "$ACTION" in
        start|reset|restart) ;;
        *) error "options are only allowed for start/reset/restart" ;;
    esac
    shift
done

case "${RUNV_SETTING,,}" in
    1|true|yes|on) RUNV=1 ;;
    0|false|no|off) RUNV=0 ;;
    *) error 'HYDRA_ZELLIJ_RUNV must be 0/1, true/false, yes/no or on/off' ;;
esac
[[ "$SHELL_COUNT" =~ ^[0-9]+$ ]] || error 'HYDRA_ZELLIJ_SHELLS must be an integer'
((10#$SHELL_COUNT >= 1 && 10#$SHELL_COUNT <= 12)) || error 'HYDRA_ZELLIJ_SHELLS must be in 1..12'
SHELL_COUNT=$((10#$SHELL_COUNT))
[[ "$WAIT_SECONDS" =~ ^[0-9]+$ ]] || error 'HYDRA_ZELLIJ_WAIT_SECONDS must be an integer'
((10#$WAIT_SECONDS > 0)) || error 'HYDRA_ZELLIJ_WAIT_SECONDS must be positive'
WAIT_SECONDS=$((10#$WAIT_SECONDS))

DESIRED_NAMES=(hruns hrunv runs)
((RUNV == 0)) || DESIRED_NAMES+=(runv)
for ((i=1; i<=SHELL_COUNT; i++)); do
    if ((i == 1)); then DESIRED_NAMES+=(nix-shell)
    else DESIRED_NAMES+=("nix-shell-$i")
    fi
done

TARGET_SESSION="${ZELLIJ_SESSION_NAME:-m}"
ZELLIJ_TARGET_ARGS=()
if [[ -z "${ZELLIJ_SESSION_NAME:-}" ]]; then
    ZELLIJ_TARGET_ARGS=(--session "$TARGET_SESSION")
fi
zellij_action() { command zellij "${ZELLIJ_TARGET_ARGS[@]}" action "$@"; }

for cmd in zellij jq sha256sum flock; do
    command -v "$cmd" >/dev/null 2>&1 || error "missing executable: $cmd"
done
if ((${#ZELLIJ_TARGET_ARGS[@]})); then
    zellij_action list-tabs --json >/dev/null 2>&1 ||
        error "existing Zellij session '$TARGET_SESSION' is unavailable"
fi

RUNTIME="${XDG_RUNTIME_DIR:-/tmp}/hydra-zellij-$(id -u)"
mkdir -p -m 700 -- "$RUNTIME"
SESSION_KEY=$(printf '%s' "$TARGET_SESSION" | sha256sum | cut -c1-16)
STATE="$RUNTIME/$SESSION_KEY.state"
exec 9>"$RUNTIME/$SESSION_KEY.lock"
flock -x 9

TAB_ID=''
PANE_NAMES=()
PANE_IDS=()
EXIT_SNAPSHOT=''

# State format v2: header, tab ID, then tab-separated pane name and ID.
# Old state (tab ID + five pane IDs) is read automatically for migration.
load_state() {
    [[ -f "$STATE" ]] || return 1
    local -a lines=()
    mapfile -t lines < "$STATE"
    local j name pane
    local -a names=() ids=()
    local tab=''
    if [[ ${lines[0]:-} == 'v2' ]]; then
        ((${#lines[@]} >= 5)) || return 1
        tab=${lines[1]}
        for ((j=2; j<${#lines[@]}; j++)); do
            IFS=$'\t' read -r name pane <<< "${lines[$j]}"
            [[ -n "$name" && "$pane" =~ ^terminal_[0-9]+$ ]] || return 1
            names+=("$name")
            ids+=("$pane")
        done
    elif ((${#lines[@]} == 6)); then
        # Legacy fixed five-pane layout in the prior controller.
        tab=${lines[0]}
        names=(hruns hrunv runs runv nix-shell)
        ids=("${lines[@]:1}")
        for pane in "${ids[@]}"; do
            [[ "$pane" =~ ^terminal_[0-9]+$ ]] || return 1
        done
    else
        return 1
    fi
    [[ "$tab" =~ ^[0-9]+$ ]] || return 1
    TAB_ID=$tab
    PANE_NAMES=("${names[@]}")
    PANE_IDS=("${ids[@]}")
}

persist_state() {
    local tmp j
    tmp=$(mktemp "$STATE.XXXXXXXX")
    {
        printf 'v2\n%s\n' "$TAB_ID"
        for j in "${!PANE_IDS[@]}"; do
            printf '%s\t%s\n' "${PANE_NAMES[$j]}" "${PANE_IDS[$j]}"
        done
    } > "$tmp"
    mv -f -- "$tmp" "$STATE"
}

tab_exists() {
    zellij_action list-tabs --json | jq -e --argjson tab "$1" --arg name "$TAB_NAME" \
        'any(.[]; .tab_id == $tab and .name == $name)' >/dev/null
}

pane_state() {
    local snapshot=$1 id=${2#terminal_}
    jq -r --argjson tab "$TAB_ID" --argjson id "$id" '
        [.[] | select(.tab_id == $tab and .is_plugin == false and .id == $id) | .exited]
        | if length == 0 then "missing"
          elif .[0] == true then "exited"
          else "running" end
    ' <<< "$snapshot"
}

# Validate identity before sending Ctrl+C or closing a tab.
validate_panes() {
    local snapshot j count valid
    snapshot=$(zellij_action list-panes --json)
    count=$(jq --argjson tab "$TAB_ID" \
        '[.[] | select(.tab_id == $tab and .is_plugin == false)] | length' <<< "$snapshot")
    ((${#PANE_IDS[@]} == count)) || error "tab $TAB_ID has $count terminal panes, expected ${#PANE_IDS[@]}; refusing to touch it"
    for j in "${!PANE_IDS[@]}"; do
        valid=$(jq -r --argjson tab "$TAB_ID" --argjson id "${PANE_IDS[$j]#terminal_}" --arg name "${PANE_NAMES[$j]}" '
            any(.[]; .tab_id == $tab and .is_plugin == false and .id == $id and .title == $name)
        ' <<< "$snapshot")
        [[ "$valid" == true ]] || error "pane ${PANE_IDS[$j]} (${PANE_NAMES[$j]}) is missing or renamed; refusing to touch tab"
    done
}

# Recover an existing tab without relying on state; recognize both old 5-pane
# layout and newly configured variable layouts (including many nix shells).
recover_named_tab() {
    local candidate snapshot record name id j count
    candidate=$(zellij_action list-tabs --json | jq -r --arg name "$TAB_NAME" '
        [.[] | select(.name == $name) | .tab_id]
        | if length == 0 then "absent" elif length == 1 then (.[0] | tostring) else "multiple" end
    ')
    [[ "$candidate" != absent ]] || return 1
    [[ "$candidate" != multiple ]] || error "multiple tabs named '$TAB_NAME'; refusing ambiguous recovery"
    [[ "$candidate" =~ ^[0-9]+$ ]] || error "unexpected tab ID: $candidate"
    TAB_ID=$candidate
    snapshot=$(zellij_action list-panes --json)
    local -A by_name=()
    local -a live=() ordered=()
    mapfile -t live < <(jq -r --argjson tab "$TAB_ID" '
        .[] | select(.tab_id == $tab and .is_plugin == false) | [.title, ("terminal_" + (.id|tostring))] | @tsv
    ' <<< "$snapshot")
    ((${#live[@]} >= 4)) || error "tab '$TAB_NAME' has too few panes to recognize"
    for record in "${live[@]}"; do
        IFS=$'\t' read -r name id <<< "$record"
        [[ "$id" =~ ^terminal_[0-9]+$ && -n "$name" ]] || error 'invalid pane record'
        [[ ! -v 'by_name[$name]' ]] || error "duplicate managed pane name: $name"
        by_name["$name"]=$id
    done
    # Recognize exactly hruns, hrunv, runs, optional runv, and numbered shells.
    ordered=(hruns hrunv runs)
    for name in "${ordered[@]}"; do
        [[ -v 'by_name[$name]' ]] || error "tab '$TAB_NAME' is missing pane $name"
    done
    if [[ -v 'by_name[runv]' ]]; then ordered+=(runv); fi
    [[ -v 'by_name[nix-shell]' ]] || error "tab '$TAB_NAME' has no nix-shell pane"
    ordered+=(nix-shell)
    for ((j=2; j<=12; j++)); do
        name="nix-shell-$j"
        if [[ -v 'by_name[$name]' ]]; then ordered+=("$name")
        else break
        fi
    done
    ((${#ordered[@]} == ${#live[@]})) ||
        error "tab '$TAB_NAME' contains unknown panes or nonconsecutive shell names; refusing to manage"
    PANE_NAMES=("${ordered[@]}")
    PANE_IDS=()
    for name in "${PANE_NAMES[@]}"; do PANE_IDS+=("${by_name[$name]}"); done
    persist_state
    info "recovered tab $TAB_ID with ${#PANE_IDS[@]} panes"
}

managed_tab_exists() {
    if load_state; then
        if tab_exists "$TAB_ID"; then
            validate_panes
            return 0
        fi
        rm -f -- "$STATE"
        TAB_ID=''
        PANE_NAMES=()
        PANE_IDS=()
    fi
    recover_named_tab
}

ensure_unmanaged_caller() {
    local current=${ZELLIJ_PANE_ID:-} pane
    for pane in "${PANE_IDS[@]}"; do
        [[ "$current" != "$pane" && "$current" != "${pane#terminal_}" ]] ||
            error 'run start/reset/stop from a different pane or outside Zellij'
    done
}

same_layout() {
    local j
    ((${#PANE_NAMES[@]} == ${#DESIRED_NAMES[@]})) || return 1
    for j in "${!DESIRED_NAMES[@]}"; do
        [[ "${PANE_NAMES[$j]}" == "${DESIRED_NAMES[$j]}" ]] || return 1
    done
}

create_new_tab() {
    [[ -f "$PROJECT/flake.nix" ]] || error "no flake.nix in $PROJECT"
    PANE_NAMES=("${DESIRED_NAMES[@]}")
    PANE_IDS=()
    info "creating '$TAB_NAME' with ${#PANE_NAMES[@]} stacked panes in $PROJECT"
    # Use the session's default tab layout to preserve the UI bars.
    TAB_ID=$(zellij_action new-tab --name "$TAB_NAME" --cwd "$PROJECT" -- \
        bash -lc 'exec nix develop -c bash -ic hruns')
    [[ "$TAB_ID" =~ ^[0-9]+$ ]] || error "new-tab returned unexpected tab ID: $TAB_ID"

    local snapshot first='' attempt name pane
    for ((attempt=0; attempt<50; attempt++)); do
        snapshot=$(zellij_action list-panes --json)
        first=$(jq -r --argjson tab "$TAB_ID" '
            [.[] | select(.tab_id == $tab and .is_plugin == false) | .id]
            | if length == 1 then "terminal_\(.[0])" else "" end
        ' <<< "$snapshot")
        [[ -n "$first" ]] && break
        sleep 0.1
    done
    [[ -n "$first" ]] || error "could not identify first pane in tab $TAB_ID"
    PANE_IDS+=("$first")
    zellij_action rename-pane --pane-id "$first" hruns

    for name in "${PANE_NAMES[@]:1}"; do
        if [[ "$name" == nix-shell* ]]; then
            pane=$(zellij_action new-pane --tab-id "$TAB_ID" --stacked --name "$name" \
                --cwd "$PROJECT" -- nix develop)
        else
            pane=$(zellij_action new-pane --tab-id "$TAB_ID" --stacked --name "$name" \
                --cwd "$PROJECT" -- bash -lc "exec nix develop -c bash -ic $name")
        fi
        [[ "$pane" =~ ^terminal_[0-9]+$ ]] || error "invalid pane ID for $name: $pane"
        PANE_IDS+=("$pane")
    done
    zellij_action stack-panes -- "${PANE_IDS[@]}"
    persist_state
    info "ready: tab $TAB_ID: ${PANE_NAMES[*]}"
}

status() {
    if ! managed_tab_exists; then
        info "tab '$TAB_NAME' is not running"
        return 0
    fi
    local snapshot j
    snapshot=$(zellij_action list-panes --json)
    printf 'Tab %s | session %s | project %s\n' "$TAB_ID" "$TARGET_SESSION" "$PROJECT"
    for j in "${!PANE_IDS[@]}"; do
        printf '  %-13s %-14s %s\n' "${PANE_NAMES[$j]}" "${PANE_IDS[$j]}" \
            "$(pane_state "$snapshot" "${PANE_IDS[$j]}")"
    done
}

focus_tab() {
    managed_tab_exists || error "tab '$TAB_NAME' does not exist"
    zellij_action go-to-tab-by-id "$TAB_ID"
}

leave_devshell() {
    local pane=$1 snapshot state until
    snapshot=$(zellij_action list-panes --json)
    state=$(pane_state "$snapshot" "$pane")
    [[ "$state" == running ]] || return 0
    zellij_action send-keys --pane-id "$pane" 'Ctrl c'
    sleep 0.25
    snapshot=$(zellij_action list-panes --json)
    state=$(pane_state "$snapshot" "$pane")
    [[ "$state" == running ]] || return 0
    zellij_action send-keys --pane-id "$pane" 'Ctrl d'
    until=$((SECONDS + 2))
    while ((SECONDS < until)); do
        snapshot=$(zellij_action list-panes --json)
        state=$(pane_state "$snapshot" "$pane")
        [[ "$state" == running ]] || return 0
        sleep 0.2
    done
    snapshot=$(zellij_action list-panes --json)
    state=$(pane_state "$snapshot" "$pane")
    if [[ "$state" == running ]]; then
        zellij_action paste --pane-id "$pane" exit
        zellij_action send-keys --pane-id "$pane" Enter
    fi
}

wait_for_all_exited() {
    local deadline=$((SECONDS + WAIT_SECONDS)) snapshot pane s all
    while :; do
        snapshot=$(zellij_action list-panes --json)
        all=true
        for pane in "${PANE_IDS[@]}"; do
            s=$(pane_state "$snapshot" "$pane")
            [[ "$s" != missing ]] || error "pane $pane disappeared while stopping"
            [[ "$s" == exited ]] || all=false
        done
        if [[ "$all" == true ]]; then EXIT_SNAPSHOT=$snapshot; return 0; fi
        ((SECONDS < deadline)) || error "shutdown timed out after ${WAIT_SECONDS}s; tab left open"
        sleep 0.25
    done
}

report_exit_codes() {
    local j pane code
    info 'pane exit codes:'
    for j in "${!PANE_IDS[@]}"; do
        pane=${PANE_IDS[$j]}
        code=$(jq -r --argjson tab "$TAB_ID" --argjson id "${pane#terminal_}" '
            [.[] | select(.tab_id == $tab and .is_plugin == false and .id == $id) | .exit_status]
            | if length == 0 or .[0] == null then "unavailable" else (.[0] | tostring) end
        ' <<< "$EXIT_SNAPSHOT")
        printf '  %-13s %s\n' "${PANE_NAMES[$j]}" "$code"
    done
}

stop_and_wait() {
    local snapshot j pane state
    snapshot=$(zellij_action list-panes --json)
    # Stop service processes in reverse order, then exit each interactive shell.
    for ((j=${#PANE_IDS[@]}-1; j>=0; j--)); do
        [[ "${PANE_NAMES[$j]}" == nix-shell* ]] && continue
        pane=${PANE_IDS[$j]}
        state=$(pane_state "$snapshot" "$pane")
        if [[ "$state" == running ]]; then
            zellij_action send-keys --pane-id "$pane" 'Ctrl c'
        fi
    done
    for j in "${!PANE_IDS[@]}"; do
        [[ "${PANE_NAMES[$j]}" == nix-shell* ]] || continue
        leave_devshell "${PANE_IDS[$j]}"
    done
    info "waiting up to ${WAIT_SECONDS}s for ${#PANE_IDS[@]} panes to exit..."
    wait_for_all_exited
    report_exit_codes
}

ensure_running() {
    if ! managed_tab_exists; then
        create_new_tab
        return 0
    fi
    ensure_unmanaged_caller
    info "stopping existing tab $TAB_ID (${PANE_NAMES[*]})"
    local changed=0 pane
    if ! same_layout; then changed=1; fi
    stop_and_wait
    if ((changed)); then
        info "layout changed; rebuilding tab with: ${DESIRED_NAMES[*]}"
        zellij_action close-tab-by-id "$TAB_ID"
        rm -f -- "$STATE"
        create_new_tab
    else
        info "layout unchanged; restarting all ${#PANE_IDS[@]} panes"
        for pane in "${PANE_IDS[@]}"; do
            zellij_action send-keys --pane-id "$pane" Enter
        done
    fi
}

stop_and_close() {
    if ! managed_tab_exists; then
        info "tab '$TAB_NAME' is already stopped"
        return 0
    fi
    ensure_unmanaged_caller
    stop_and_wait
    zellij_action close-tab-by-id "$TAB_ID"
    rm -f -- "$STATE"
    info "closed tab $TAB_ID"
}

case "$ACTION" in
    start|reset|restart) ensure_running ;;
    stop|close)         stop_and_close ;;
    status)             status ;;
    focus)              focus_tab ;;
esac
