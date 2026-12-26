#!/usr/bin/env bash
# lib-runner.sh — load the agent-runner adapter named by the config's `runner`.
#
# hydra-agents must not be tied to one agent runner (hydra-agents#7; README §
# Design principles). The runner-neutral core is the file protocol and the
# worktree/tmux layout (every agent runs in its own detached tmux session, whatever
# the runner and whatever the doorbell); anything that depends on the runner (how to launch an
# agent, which settings isolate it, how to check its version, which doorbells it
# supports) is an adapter in bin/runners/<runner>.sh. Adding a runner means adding
# one file that defines:
#
#   ha_runner_check_version                    warn (stderr) if too old; return 0
#   ha_runner_prepare_worktree <wt> <branch>   enforce the isolation contract in
#                                              this worktree (docs/cross-worktree-
#                                              messages.md § Project isolation);
#                                              non-zero means "do not launch"
#   ha_runner_write_project_guard <root>       write a private repo's checked-in
#                                              guard (the caller commits it)
#   ha_runner_check_project_guard <root>       verify it; print problems, non-zero
#                                              if any
#   ha_runner_launch_cmd <session> <model> [--resume]
#                                              print the command that starts the
#                                              agent in its tmux pane, named <session>
#   HA_RUNNER_DOORBELLS                        doorbell backends, best first
#                                              (bin/lib-doorbell.sh)
#   HA_RUNNER_GUARDED_DOORBELLS                backends for guarded sessions (the
#                                              same list when the guard gates only
#                                              outgoing sends; scripted ones only if
#                                              guarded sessions can't take native)
#   HA_RUNNER_PROCESS                          the agent's process name, used to
#                                              detect a live agent in a worktree
#
# Optional (bin/pause, bin/resume, bin/recover-agents.sh); lib-runner.sh supplies a
# safe default for each one an adapter leaves out:
#
#   ha_runner_session_busy <tmux-target>       true if the agent in that pane is
#                                              mid-turn. Default: true (unknown is
#                                              busy), so pause refuses
#   ha_runner_request_exit <tmux-target>       ask the idle agent to end its session
#                                              (it saves nothing itself). Default:
#                                              fail, so pause leaves the agent alone
#   ha_runner_last_model <worktree>            the model the worktree.s agent last
#                                              ran, as a launch alias. Default: none
#
# Usage (after ha_load_config):
#   . "$(dirname "$0")/lib-runner.sh"
#   ha_load_runner || exit 1

ha_load_runner() {
    local dir f fn
    dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    f="$dir/runners/${HA_RUNNER:-claude-code}.sh"
    if [ ! -r "$f" ]; then
        echo "error: no adapter for runner '${HA_RUNNER:-claude-code}' (expected $f)." >&2
        echo "       Set \"runner\" in hydra-agents.json to one of: $(cd "$dir/runners" && ls *.sh | sed 's/\.sh$//' | tr '\n' ' ')" >&2
        return 1
    fi
    # shellcheck disable=SC1090
    . "$f"
    for fn in ha_runner_check_version ha_runner_prepare_worktree ha_runner_launch_cmd \
              ha_runner_write_project_guard ha_runner_check_project_guard; do
        if ! declare -F "$fn" >/dev/null; then
            echo "error: runner adapter $f does not define $fn." >&2
            return 1
        fi
    done
    # Safe defaults for the optional functions (see the header).
    if ! declare -F ha_runner_session_busy >/dev/null; then
        ha_runner_session_busy() {
            echo "note: runner '${HA_RUNNER:-?}' cannot tell whether a session is busy; treating it as busy." >&2
            return 0
        }
    fi
    if ! declare -F ha_runner_request_exit >/dev/null; then
        ha_runner_request_exit() {
            echo "note: runner '${HA_RUNNER:-?}' has no way to ask a session to exit; end it by hand." >&2
            return 1
        }
    fi
    if ! declare -F ha_runner_last_model >/dev/null; then
        ha_runner_last_model() { return 0; }
    fi
    return 0
}
