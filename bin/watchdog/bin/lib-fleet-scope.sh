# lib-fleet-scope.sh — name processes in a fleet's alerts without revealing other projects.
#
# A watchdog samples the whole machine, but its alerts go to ONE fleet's staging
# agent. A machine can also host other projects, some of them private, and an
# alert must not tell this fleet about them: no paths, no binary names from their
# trees, no scratchpad directories. So every process an alert names passes through
# wd_proc_label, which shows:
#
#   - the full executable path, when the executable is inside this fleet;
#   - "<name> [this fleet]", when a system binary (java, node, ghc, ...) runs
#     with its working directory inside this fleet;
#   - the bare name of a system binary (/usr, /opt, /Applications, ...) that is
#     not this fleet's, which names a tool but no project;
#   - "(process outside this fleet)" for anything else, e.g. a binary under
#     another project's checkout or scratchpad.
#
# It fails closed: with WATCHDOG_FLEET_PATHS unset, nothing is attributed to the
# fleet and every non-system process is hidden.
#
# Configuration (environment):
#   WATCHDOG_FLEET_PATHS   colon-separated absolute path prefixes this fleet owns,
#                          normally the project's root (the dir holding its bare
#                          repo and worktrees). Claude Code's per-project
#                          scratchpad and transcript directories, which encode a
#                          project path with '-' for '/', match too.
#
# Portable to bash 3.2 and BSD userland (macOS) as well as Linux.

# _wd_under_fleet PATH — true when PATH lies inside one of WATCHDOG_FLEET_PATHS.
_wd_under_fleet() {
    local p="$1" pre enc old_ifs="$IFS"
    [ -n "$p" ] || return 1
    IFS=:
    for pre in ${WATCHDOG_FLEET_PATHS:-}; do
        IFS="$old_ifs"
        pre="${pre%/}"
        [ -n "$pre" ] || continue
        case "$p" in "$pre"|"$pre"/*) return 0 ;; esac
        # Claude Code's encoded form: /a/b.c -> -a-b-c (scratchpads, transcripts).
        # Note: the encoding is lossy, so a sibling directory that merely starts
        # with this one's name (e.g. <root>-other) also matches. Keep fleet roots
        # distinctive.
        enc="$(printf '%s' "$pre" | tr '/.' '--')"
        case "$p" in *"/$enc"|*"/$enc"/*|*"/$enc"-*) return 0 ;; esac
    done
    IFS="$old_ifs"
    return 1
}

# _wd_proc_cwd PID — the process's working directory, or empty if unreadable.
_wd_proc_cwd() {
    if [ -e "/proc/$1/cwd" ]; then
        readlink "/proc/$1/cwd" 2>/dev/null
    elif command -v lsof >/dev/null 2>&1; then
        lsof -a -p "$1" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1
    fi
}

# _wd_proc_exe PID NAME — the executable's absolute path if known, else NAME.
_wd_proc_exe() {
    case "$2" in
        /*) printf '%s' "$2" ;;
        *)  readlink "/proc/$1/exe" 2>/dev/null || printf '%s' "$2" ;;
    esac
}

# wd_proc_label PID NAME — the label to print for this process in an alert.
# NAME is what ps reported (a full path on macOS, a short comm on Linux).
wd_proc_label() {
    local pid="$1" exe base
    exe="$(_wd_proc_exe "$pid" "$2")"
    base="${exe##*/}"
    if _wd_under_fleet "$exe"; then
        printf '%s' "$exe"
    elif _wd_under_fleet "$(_wd_proc_cwd "$pid")"; then
        printf '%s [this fleet]' "$base"
    else
        case "$exe" in
            /System/*|/usr/*|/bin/*|/sbin/*|/opt/*|/nix/*|/snap/*|/Applications/*|/Library/*)
                printf '%s' "$base" ;;
            *)  printf '(process outside this fleet)' ;;
        esac
    fi
}
