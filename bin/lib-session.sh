#!/usr/bin/env bash
# lib-session.sh — find and start an agent's session in an existing worktree.
#
# Shared by bin/recover-agents.sh (relaunch after a crash) and bin/resume (restart a
# paused agent), so both start a session the same way: the runner adapter writes the
# worktree's isolation settings, the tmux session is named by ha_session_name_for
# (the agent keeps its messaging address), and the agent resumes its prior
# conversation. Spawning a NEW worktree stays in bin/spawn-issue-worktree.sh.
#
# Usage (after ha_load_config and ha_load_runner):
#   . "$(dirname "$0")/lib-session.sh"
#   ha_agent_pids_in <dir>            runner processes whose cwd is <dir>
#   ha_agent_pids_under <pid>         runner processes descended from <pid>
#   ha_start_session <worktree-path> <session> <model> <title> [<prompt>]
#
# Runner processes are those named HA_RUNNER_PROCESS (the adapter's; e.g. claude).

# ha_agent_pids_in <dir>: PIDs of the runner's processes whose working directory is
# <dir>, space-separated. A live one means the worktree already has an agent, maybe
# under a session name the caller doesn't know: starting another would give two
# agents one worktree. Linux reads /proc; elsewhere lsof, if present.
ha_agent_pids_in() {
    local dir pid
    dir="$(cd "$1" && pwd -P)" || return 0
    if [ -d /proc/self ]; then
        for pid in $(pgrep -x "${HA_RUNNER_PROCESS:-claude}" 2>/dev/null); do
            [ "$(readlink "/proc/$pid/cwd" 2>/dev/null)" = "$dir" ] && printf '%s ' "$pid"
        done
    elif command -v lsof >/dev/null 2>&1; then
        for pid in $(pgrep -x "${HA_RUNNER_PROCESS:-claude}" 2>/dev/null); do
            lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | grep -qx "n$dir" && printf '%s ' "$pid"
        done
    fi
    return 0
}

# ha_agent_pids_under <pid>: PIDs of the runner's processes in <pid>'s process tree,
# <pid> included (e.g. a tmux pane's process and everything under it), space-separated.
ha_agent_pids_under() {
    local p name
    for p in $(_ha_process_tree "$1"); do
        name="$(ps -o comm= -p "$p" 2>/dev/null)"
        [ "${name##*/}" = "${HA_RUNNER_PROCESS:-claude}" ] && printf '%s ' "$p"
    done
    return 0
}

# _ha_process_tree <pid>: <pid> and its descendants, one per line.
_ha_process_tree() {
    local c
    echo "$1"
    for c in $(pgrep -P "$1" 2>/dev/null); do _ha_process_tree "$c"; done
}

# ha_start_session <worktree-path> <session> <model> <title> [<prompt>]: start the
# agent in its worktree, resuming its prior conversation, in tmux session <session>.
# Reuses an existing session of that name whose pane runs no agent (bin/pause keeps
# the session); refuses one that does. The caller loads the worktree's config first
# (CLAUDE_PROJECT_DIR=<worktree> ha_load_config) and checks for a live agent.
# Returns 0 started, 3 the isolation settings could not be written (nothing
# started), 1 any other refusal.
ha_start_session() {
    local wt="$1" session="$2" model="$3" title="$4" prompt="${5:-}" pane_pid
    if ! ha_runner_prepare_worktree "$wt" "$(git -C "$wt" branch --show-current 2>/dev/null || basename "$wt")"; then
        return 3
    fi
    # `=` forces exact-name matching (tmux otherwise prefix-matches — hydra-agents#1).
    if tmux has-session -t "=$session" 2>/dev/null; then
        pane_pid="$(tmux list-panes -t "=$session:" -F '#{pane_pid}' 2>/dev/null | head -1)"
        if [ -n "$pane_pid" ] && [ -n "$(ha_agent_pids_under "$pane_pid")" ]; then
            echo "error: tmux session $session already runs an agent" >&2
            return 1
        fi
        tmux send-keys -t "=$session:" "cd $(printf '%q' "$wt")" Enter
    else
        tmux new-session -d -s "$session" -c "$wt" || return 1
        tmux set-window-option -t "=$session:" automatic-rename off 2>/dev/null || true
    fi
    tmux rename-window -t "=$session:" "$title" 2>/dev/null || true
    # The runner adapter names the session after its tmux session, so the agent
    # keeps its messaging address, and resumes its prior conversation.
    tmux send-keys -t "=$session:" "$(ha_runner_launch_cmd "$session" "$model" --resume)" Enter
    if [ -n "$prompt" ]; then
        sleep 10   # let the TUI come up; the first launch after a CLI update is slower
        # Text and Enter separately, then an insurance Enter: the TUI's paste
        # detection often swallows the first Enter, leaving the prompt unsent.
        tmux send-keys -t "=$session:" "$prompt"; sleep 1
        tmux send-keys -t "=$session:" Enter; sleep 2
        tmux send-keys -t "=$session:" Enter
    else
        sleep 2
    fi
    return 0
}
