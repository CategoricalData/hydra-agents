#!/usr/bin/env bash
# test-waits.sh: self-test of bin/waits (the wait registry and its evaluator).
# Builds a throwaway project (an upstream repo plus a coordinator worktree cloned
# from it, with its own hydra-agents.json) and a stub gh, then checks that a met
# on-main trigger is SATISFIED, an unmet one reports nothing, an old wait is STALE,
# and check changes nothing. Nothing outside a temporary directory is read or
# written. Exit 0 iff all pass.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fails=0
ok()   { echo "ok   $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
has()  { if printf '%s\n' "$2" | grep -qE "$3"; then ok "$1"; else fail "$1: no /$3/ in: $2"; fi; }
hasnt() { if printf '%s\n' "$2" | grep -qE "$3"; then fail "$1: unexpected /$3/ in: $2"; else ok "$1"; fi; }
ago() {  # ago HOURS: that many hours before now, in the registry's format (GNU or BSD date)
    local e=$(( $(date -u +%s) - $1 * 3600 ))
    date -u -d "@$e" +%Y-%m-%dT%H:%MZ 2>/dev/null || date -u -r "$e" +%Y-%m-%dT%H:%MZ
}

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
unset HYDRA_AGENTS_WAITS_FILE CLAUDE_PROJECT_DIR

# Upstream with a main branch; the coordinator worktree is a clone of it.
UP="$TMP/upstream"
git init -q -b main "$UP"
git -C "$UP" commit -q --allow-empty -m "First commit"
git -C "$UP" commit -q --allow-empty -m "Land the widget. Resolves #5"
FIRST="$(git -C "$UP" rev-parse --short=10 HEAD~1)"
WT="$TMP/worktrees/staging"
git clone -q "$UP" "$WT"
printf '%s\n' '{"issueUrlBase": "https://example.invalid/issues/", "issueRepo": "example/repo", "visibility": "public"}' \
    > "$WT/hydra-agents.json"
# Lands after the clone: only a fetch can see it.
git -C "$UP" commit -q --allow-empty -m "Late landing"

# A stub gh: issue 7 is closed, every other issue is open.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "issue view" ] || exit 1
[ "$3" = 7 ] && echo CLOSED || echo OPEN
EOF
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH"

w() { (cd "$WT" && "$HERE/waits" "$@"); }

out="$(w path)"
[ "$out" = "$TMP/worktrees/staging/agent-waits.tsv" ] && ok "default registry is <worktrees>/staging/agent-waits.tsv" \
    || fail "default registry path: $out"

w add met_main on-main "Land the widget" "rebase onto it" >/dev/null
w add unmet_main on-main "Never landed" >/dev/null
w add late_main on-main "Late landing" >/dev/null
w add by_commit on-main "$FIRST" >/dev/null
w add --paused closed_issue issue-closed "#7" >/dev/null
w add open_issue issue-closed 8 >/dev/null
w add --since "$(ago 25)" old_manual manual "the coordinator judges" >/dev/null
w add fresh_decision decision some-question >/dev/null
w add --since "$(ago 30)" old_slot slot "" "empty argument kept" >/dev/null
w add met_main on-main "Land the widget" >/dev/null 2>&1 && fail "duplicate add refused" || ok "duplicate add refused"
w add bad trigger-x y >/dev/null 2>&1 && fail "unknown trigger refused" || ok "unknown trigger refused"

before="$(cksum < "$(w path)")"
out="$(w check)"
after="$(cksum < "$(w path)")"
[ "$before" = "$after" ] && ok "check leaves the registry unchanged" || fail "check changed the registry"
has   "met on-main trigger is SATISFIED"          "$out" '^SATISFIED  met_main \(live, 0h\): on origin/main: [0-9a-f]+ Land the widget\. Resolves #5 -- rebase onto it$'
hasnt "unmet on-main trigger reports nothing"     "$out" 'unmet_main'
has   "on-main sees a commit that needs a fetch"  "$out" '^SATISFIED  late_main '
has   "on-main by commit hash"                    "$out" "^SATISFIED  by_commit \\(live, 0h\\): commit $FIRST is on origin/main"
has   "closed issue is SATISFIED"                 "$out" '^SATISFIED  closed_issue \(paused, 0h\): issue #7 closed$'
hasnt "open issue reports nothing"                "$out" 'open_issue'
has   "25-hour-old wait is STALE"                 "$out" '^STALE      old_manual \(live, 25h\): manual the coordinator judges$'
hasnt "fresh decision reports nothing"            "$out" 'fresh_decision'
has   "empty argument keeps the note in place"    "$out" '^STALE      old_slot \(live, 30h\): slot -- empty argument kept$'
has   "summary line"                              "$out" '^waits: 6 wait\(s\) need attention \(9 registered\)$'

out="$(w check --no-fetch)"
has "a later --no-fetch check still sees the fetched commit" "$out" '^SATISFIED  late_main '

w state unmet_main paused >/dev/null
has "state marks a wait paused" "$(w list)" 'unmet_main +paused'
w remove met_main >/dev/null
hasnt "remove drops the wait" "$(w list)" '^met_main '
w remove nobody >/dev/null 2>&1 && fail "remove of an unknown worktree fails" || ok "remove of an unknown worktree fails"

export HYDRA_AGENTS_WAITS_FILE="$TMP/elsewhere/w.tsv"
[ "$(w path)" = "$TMP/elsewhere/w.tsv" ] && ok "HYDRA_AGENTS_WAITS_FILE overrides" || fail "env override"

echo
[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" -eq 0 ]
