#!/usr/bin/env bash
# Unhomed-issue scan: list open GitHub issues that have neither a milestone nor
# a parent issue, and are not release roots. Read-only — it never files,
# closes, assigns a milestone to, or re-parents anything.
#
# This is the backstop for the filing rule (see docs/agent-hierarchy.md): every
# issue should get a milestone for its target release when filed (a parent
# link is optional, for genuine decomposition or dependency), but humans
# occasionally file one without, and an agent might slip. Run this
# periodically as a staging non-issue duty (docs/branch-flow.md § Staging's
# non-issue duties), then surface the results to the user for a milestone (or
# parent) assignment — draft-and-show; NEVER assign one without explicit
# approval. (The script keeps its historical "orphan" name; other docs link it.)
#
# The target repo comes from the project's hydra-agents.json (issueRepo), or the
# HYDRA_REPO env var as an override.
#
# Usage:
#   bin/scan-orphan-issues.sh
#
# A "release root" (a release tracking issue) is legitimately unhomed. Because
# `gh issue list` does not expose the issue-type field uniformly, this treats an
# issue as a release root if EITHER its title matches RELEASE_RE OR it carries
# the RELEASE_LABEL label.
# Adjust RELEASE_RE / RELEASE_LABEL below if your project's convention differs.

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/lib-config.sh"

# Repo: env override wins; otherwise from hydra-agents.json (issueRepo).
if [ -n "${HYDRA_REPO:-}" ]; then
    REPO="$HYDRA_REPO"
else
    ha_load_config   # errors out with guidance if no hydra-agents.json
    REPO="$HA_ISSUE_REPO"
fi

# Project-specific release-root heuristic. Override per project as needed.
RELEASE_RE="${RELEASE_RE:-^Hydra [0-9]+\.[0-9]+ release$}"
RELEASE_LABEL="${RELEASE_LABEL:-release}"

echo "Scanning open issues in $REPO with no milestone and no parent (release roots excluded)..."
echo ""

# Fetch the issue list up front so a fetch failure is caught explicitly, rather
# than feeding an empty stream into the loop and printing a false "none found".
# Fields: number, has-milestone flag (y/n), ",labels," (never empty), title. Tab
# is an IFS whitespace character, so `read` would collapse an empty field; every
# field before the title is therefore non-empty, and the title comes last.
if ! ISSUES=$(gh issue list --repo "$REPO" --state open --limit 300 \
        --json number,title,labels,milestone \
        --jq '.[] | "\(.number)\t\(if .milestone then "y" else "n" end)\t" +
              ",\([.labels[].name] | join(",")),\t\(.title)"'); then
    echo "error: 'gh issue list' failed for $REPO — cannot scan for unhomed issues." >&2
    echo "       Check 'gh auth status' and network; not reporting a result." >&2
    exit 1
fi

unhomed=0
while IFS=$'\t' read -r num has_milestone labels title; do
    [ -n "$num" ] || continue

    # An issue with a milestone is homed; no need to ask for its parent.
    if [ "$has_milestone" = "y" ]; then
        continue
    fi

    # Release roots are legitimately unhomed — skip by title OR by label.
    if printf '%s' "$title" | grep -Eq "$RELEASE_RE"; then
        continue
    fi
    if printf '%s' "$labels" | grep -qF ",$RELEASE_LABEL,"; then
        continue
    fi

    # A 404 from the parent endpoint means no parent is set. On 404 `gh api`
    # prints the error JSON to *stdout* (and exits non-zero), so key on a
    # successfully-parsed numeric parent, not on empty stdout.
    parent=$(gh api "repos/$REPO/issues/$num/parent" --jq '.number' 2>/dev/null || true)
    if ! printf '%s' "$parent" | grep -Eq '^[0-9]+$'; then
        printf '  #%-5s %s\n' "$num" "$title"
        unhomed=$((unhomed + 1))
    fi
done <<< "$ISSUES"

echo ""
if [ "$unhomed" -eq 0 ]; then
    echo "No open issues without a milestone and a parent (release roots excluded)."
else
    echo "$unhomed issue(s) above have no milestone and no parent."
    echo "Surface these to the user for a milestone (or parent) assignment — do NOT"
    echo "assign one without explicit approval (see docs/agent-hierarchy.md)."
fi
