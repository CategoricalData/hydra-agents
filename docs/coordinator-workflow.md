# Coordinator workflow

A coordinating agent spawns issue agents, reviews their work, shepherds it
through the staging cycle to `main`, and finalizes each agent once its
change is fully landed. This is the coordinator-side companion to
[`agent-handoff.md`](agent-handoff.md) (the *assigned agent's* view of
the same lifecycle) and [`branch-flow.md`](branch-flow.md) (the promotion
ladder a change travels: feature → staging → main).

"Coordinator" is a *responsibility*, not a separate kind of agent: all
coordination is done by a single coordinator, normally the machine's staging
agent. An issue agent's coordinator is whoever spawned it (the `COORDINATOR=`
value); issue agents never coordinate other issue agents, even when their issue
has sub-issues. For the full model — the two agent kinds (issue vs. staging),
the two homes for all work, milestones and optional parent links, the new-issue
proposal lifecycle, role-scoped context, model-selection, and cross-machine
staging coordination — see [`agent-hierarchy.md`](agent-hierarchy.md). This doc
is the mechanics the coordinator uses to run each issue agent's lifecycle.

## Spawning an agent

Spawn via
`COORDINATOR=<coord-worktree> bin/spawn-issue-worktree.sh <issue-number> <slug>`.
`PARENT=<issue>` is optional for every type: pass it when the issue is part of a
larger issue's decomposition, and the briefing records it for context.
`MILESTONE=<name>` is optional too; without it the script reads the issue's
milestone with `gh` and records it when one is set.
The `COORDINATOR` env var is required and names the worktree the new agent
addresses for ready-to-stage handoffs and coordination questions; it varies
per machine and per epoch (the coordinator role shifts as sessions come and
go), so there is no sensible hardcoded default — the operator sets it at
spawn time. The script creates a worktree, seeds `.claude/`, opens a
detached `tmux` session, and starts the agent session inside it (currently
Claude Code via `claude-remote`; the lifecycle below is framework-neutral).
The runner adapter (`bin/runners/<runner>.sh`) names the agent session after the
tmux session (`<sessionPrefix><branch>`), so you and its siblings reach it at a
computed name with `bin/doorbell`. The script prints the name, warns if the runner
is too old for native messaging, writes the worktree's isolation settings, and
seeds the briefing with the doorbell and project-isolation rules
([cross-worktree-messages.md](cross-worktree-messages.md#waking-the-recipient-the-doorbell)).

Seed the assignment (via the agent's `claude-hydra-messages/inbox/`) with
the issue, the authoring pattern to follow, the standing rules, and any
sibling-collision / moving-`main` notes relevant to the current fleet.

### Model selection

The **per-role model policy is authoritative in
[`agent-hierarchy.md § Model selection`](agent-hierarchy.md#model-selection-by-agent-role)**
— the staging agent (the coordinator) and high-stakes issue agents run the most
capable tier, release agents a strong/balanced tier, simple issue agents the
plan-then-execute tier, and an agent whose own work proves harder than expected
may be re-tiered. Consult that table when
choosing; don't duplicate the policy here.

Mechanically: `claude-remote` takes `-m <model>` / `--model <model>` and
defaults to `opus`; `spawn-issue-worktree.sh`'s `SPAWN_MODEL` (default
`opusplan`) is how the coordinator applies the policy. Override at spawn,
e.g. `SPAWN_MODEL=opus bin/spawn-issue-worktree.sh …` for an architecture-level
issue. Manual spawns follow the same table:
`claude-remote <type>_NNN_slug -m <model>`. (Model names are the current Claude
lineup; on another framework, map to its equivalent tiers.)

## Agent lifecycle

Spawning is step 1 of a lifecycle the coordinator owns end to end.

1. **Spawn** — above.
2. **Implement + review** — the agent builds; the coordinator reviews the
   diff *independently* (do not rubber-stamp a self-report) and returns a
   verdict, iterating until correct. When the coordinator runs a more capable
   model than the agent, this review is also **mentoring**: the agent owns and
   *solves* its hard design calls and brings worked solutions (with reasoning
   and rejected alternatives) for review — never a blank "which way?" — while
   still surfacing the calls that genuinely benefit from the smarter look, and
   respecting the coordinator's context budget. See
   [capability-tiered mentoring](agent-hierarchy.md#capability-tiered-mentoring-across-a-coordinatoragent-model-gap).
3. **Rebase + squash + verify** — on the coordinator's signal the agent
   rebases onto the current `main` tip (`git fetch` first; `main` moves
   without notice), squashes to clean topic commits (no `WIP:` prefix; the
   issue-closing commit ends `Resolves #<issue>`, others `For #<issue>`),
   and re-validates. **Validate every build target the change affects, not
   just a convenient subset** — a partial-target green is not a full green, and
   a subset-only handoff for a broadly-generated change has reddened `main`
   after landing. (In Hydra specifically this means all nine host languages,
   not just the haskell/java/python triad; your project has its own full set.)
4. **Pause to save context (terminate the process, keep the worktree)** —
   once the change is rebased, squashed, verified, and the issue is *closed
   via a `Resolves #` commit*, ask the agent to `/save` its branch plan, then
   **terminate the agent's process** so it stops consuming context and
   polling while it waits on the staging cycle (which the coordinator, not the
   issue agent, drives). Terminating the process is a distinct, earlier act
   from *finalizing the worktree* (step 6): **terminate the process here;
   never touch the worktree, tmux session, issue, or branch — those persist**
   so the agent can be restarted in place if staging surfaces a bug (step 5).
   Two preconditions for terminating the process: (a) the agent has `/save`d,
   and (b) the issue is `Resolves`-closed. Do this **only after the coordinator
   has pulled the agent's commits into the coordinating worktree** — never
   terminate a session whose only copy of the work is its own worktree state.
   A paused agent is idle, not gone; its worktree is untouched until finalize. `bin/pause` does this safely; see
   [Pausing and resuming waiting agents](#pausing-and-resuming-waiting-agents).
5. **Reopen if bugs surface** — if a defect appears (e.g. a red CI job
   traced to the change), start a **new** session for that agent and give
   it instructions. Then re-pause or finalize as appropriate.
6. **Finalize the worktree** — the end-of-life step, distinct from
   terminating the process (step 4, which typically already happened). This is
   what waits for the appropriate time: once the staging cycle completes, the
   change lands on `main`, **the resolving commit is covered by a green CI
   run**, **and, if the issue has children, every child issue is closed**. The
   gates:
   - **Landed + green.** Not merely "pushed" — a push with red CI is not
     finalized. Key the CI check on the workflow *named* CI, not "the latest
     run": a fast auxiliary workflow can show green while CI still runs, and
     mistaking it for CI green has caused a premature finalize.
     - **Check green by ancestry, not by the landing-tip run.** On a busy
       `main`, staging keeps pushing, so the CI run on the change's *own*
       landing-tip commit is often superseded and cancelled — it may **never**
       conclude, and waiting for it stalls the finalize forever. The change is
       validated the moment **any** green CI run exists on a commit at or
       after the resolving commit. Test it:
       `git merge-base --is-ancestor <resolving-commit> <green-CI-commit>` — YES
       means the green run's tree contains the change, so it's covered. Find the
       resolving commit with `git log --oneline origin/main | grep 'Resolves
       #<n>'` (or `For #<n>`), and the green commits with `gh run list --branch
       main --workflow CI --json headSha,conclusion` filtered to
       `conclusion == success`. A change that landed *after* the latest green run
       is simply not-yet-covered — the next green `main` run covers it (it's an
       ancestor of `main`); do not read "not-yet-covered" as "failed."
   - **All children closed (only if the issue has children).** A parent/child
     link is a blocking dependency
     (see [`agent-hierarchy.md`](agent-hierarchy.md#finalizing-a-parent-waits-for-its-children)):
     a parent issue cannot finalize while any child issue is open. An issue
     that gained children mid-flight extended its own finalize gate by exactly
     that much. Most issues have no children, and this gate does not apply.

   Then: `/save` the branch plan again if it changed since the pause (restart
   the process briefly if it was already terminated in step 4 and the plan
   needs updating), ensure the agent's process is terminated, and copy
   the branch plan to `worktrees/closed/<branch>-plan.md` (the archive
   `spawn-issue-worktree.sh` checks to avoid re-spawning a closed issue).
   Archive the plan **before** `git worktree remove` (removing first loses the
   plan). Only now — after landed + green — may the worktree be removed. Do
   **not** finalize the worktree on a red or in-progress CI run, or with an
   open child — reopen (step 5) instead.

## Waiting agents

Agents stop to wait: for another branch to land, an issue to close, a decision, a build slot. A wait recorded only
in the agent's own context relies on the coordinator remembering to ring it, and a missed ring is noticed by nobody:
an idle session never wakes to re-check, and a stall sweep looks for errors and prompts, not for waits that are
already over. So every wait is registered as a checkable trigger, evaluated on every check-in, and reviewed daily
(the harness rule in the [README's session procedures](../README.md#during-the-session)).

### The wait registry

One file, owned by the coordinator, holds every wait. Agents never write outside their own worktree, so an agent
that stops to wait sends its coordinator the wait (worktree, trigger, argument, note) in an ordinary inbox message,
and the coordinator records it with `bin/waits add`. The file is `waitsFile` in `hydra-agents.json` (relative to
the worktrees directory; default `<first standardizedBranches entry>/agent-waits.tsv`, i.e. in the coordinator's own
worktree, where the project should gitignore it); `bin/waits path` prints it.

The format: one tab-separated line per wait, `#` comment lines allowed:

```
worktree	since (UTC)	state	trigger	argument	note
```

- **worktree:** the waiting agent's worktree folder name.
- **since:** when it started waiting, `YYYY-MM-DDTHH:MMZ` (`add` fills in now; `--since` sets it).
- **state:** `live` (the session is running) or `paused` (ended by `bin/pause`; `pause` and `resume` keep it current).
- **trigger** and **argument**, one of:

  | Trigger | Argument | Holds when | Evaluated by |
  |---|---|---|---|
  | `on-main` | a commit, or a fixed-string `git log --grep` pattern | the commit is on `<mainRemote>/<mainBranch>` (default `origin/main`), or a commit there matches | `waits check` |
  | `issue-closed` | an issue number | the issue is closed in `issueRepo` (through `gh`) | `waits check` |
  | `decision` | the question's id | the human has answered it | the coordinator |
  | `agent` | the other agent's worktree | that agent reports done | the coordinator |
  | `slot` | which slot (optional) | a build slot is free | the coordinator |
  | `manual` | what to judge | the coordinator judges it met | the coordinator |

- **note:** free text: what to do when the trigger fires ("rebase, then one validation run").

A worktree waiting on several things gets one line per wait; each is reported on its own. Use a distinctive
`on-main` pattern (the commit's subject, or `Resolves #N`), or a commit hash once one exists.

```sh
bin/waits add task_42_parser on-main "Resolves #40" "rebase onto it, rerun the parser tests"
bin/waits add --paused task_43_docs issue-closed 41
bin/waits list
bin/waits remove task_42_parser            # the agent was rung, or the wait is moot
```

### The evaluator in the check-in

`bin/waits check` is the evaluator. Run it on every check-in tick
([branch-flow.md § Proactive coordination](branch-flow.md#proactive-coordination--staging-drives-it-does-not-wait)).
It fetches the main branch, evaluates `on-main` and `issue-closed` triggers, age-checks the rest, and prints one line
per wait that needs attention:

```
SATISFIED  task_42_parser (paused, 3h): on origin/main: 1a2b3c4 Fix the lexer. Resolves #40 -- rebase onto it
STALE      task_43_docs (live, 26h): decision docs-layout
waits: 2 wait(s) need attention (9 registered)
```

- **SATISFIED:** the trigger holds now. Ring the agent (or `bin/resume` it, if paused) with what changed, then
  `bin/waits remove` the line.
- **STALE:** waiting longer than `waitStaleHours` (default 24), whatever the trigger. Check whether a `decision`,
  `agent`, `slot` or `manual` trigger is in fact met, and whether the wait is still the right one.

It is read-only: it changes nothing in the registry or any worktree (`--no-fetch` skips the fetch too). Acting on
its report is the coordinator's job. Its self-test is `bin/test-waits.sh`.

### Pausing and resuming waiting agents

A waiting agent costs memory while it does nothing, so **pause any agent whose wait is expected to last hours**.
First the agent confirms that it saved its plan, committed its work and has no background job running. Then
`bin/pause <session-or-worktree>` ends its session through the runner adapter. It refuses a busy (mid-turn) session
and a worktree with uncommitted changes to tracked files, never kills the agent, and keeps the worktree and the tmux
session. When the trigger fires, `bin/resume <worktree>` restarts the session in place: same session name (so the
same messaging address), the prior conversation resumed, the model it last ran, and a prompt that quotes its waits
and asks it to re-check them. Both keep the registry's `state` column current. `resume` shares its start path with
`bin/recover-agents.sh` (`bin/lib-session.sh`). This pause is the same act as lifecycle step 4 above: terminate the
process, keep the worktree.

### Coordination items

Work that several agents depend on, such as a shared validation run or a combined landing of several branches, is
never left as a shared assumption: nobody owns it, and every dependent agent waits for it forever. Record it in the
coordinator's plan as an explicit item with an **owner** and a **next step** (and the waits that hang on it, as
`manual` or `on-main` triggers naming it). An item with no owner is assigned one, or done by the coordinator, at the
next check-in.

### Daily review

Once a day, review the registry and the coordination items together. For each wait: is the trigger still the
right one, and is it met? Anything `STALE` gets a decision: ring, resume, re-register with a better trigger, or
escalate. Should a `live` agent with a long wait be paused? For each coordination item: is the owner working on it,
and is the next step current?

## Context hygiene (an ongoing duty, not a lifecycle step)

The lifecycle above deals with an agent whose *work* is done (pause/finalize).
Context hygiene is different: it applies to an agent whose *work continues*
but whose **context window has grown disproportionate to the value of what it
is still doing**. An agent dragged through several rebases, multiple
validation rounds, a crash recovery, or a re-engagement can accumulate a huge
transcript while its *remaining* task is small — burning tokens (and slowing
itself) far out of proportion. Left unattended this is a silent, steady cost
across a long-lived fleet.

**Make it a periodic sweep.** On a regular cadence (e.g. whenever you survey
the fleet, or when a milestone lands), check each live agent's context size —
the TUI status bar shows a `save NNNk tokens` hint, and the session transcript
size is a proxy. Flag any agent whose context is large (rule of thumb:
hundreds of k tokens) **relative to the work it has left**. A big context on an
agent about to finish is fine — let it finish; a big context on an agent with
hours of work ahead is worth resetting.

**The intervention is a well-timed reset, not a pause.** For a flagged
still-active agent:

1. **Wait for a safe boundary.** Never reset mid-operation (mid-build, mid-
   rebase, mid-test-run). Reset only at a natural seam: after a commit,
   between validation rounds, after a delivery. The agent's uncommitted /
   in-flight state must be durable first — a commit, or captured in the branch
   plan — because a reset re-reads from disk, not from the lost context.
2. **`/save` with compaction.** Have the agent `/save` its branch plan, and
   as part of that **prune no-longer-relevant material** — superseded
   approaches, resolved dead-ends, stale intermediate SHAs, verbose logs from
   earlier rounds. The plan should end up as a tight, current
   resume-from-cold brief: what shipped, what's verified, what's left, and any
   live constraints — not a running diary. A bloated plan defeats the reset.
3. **`/compact` or restart.** Then either `/compact` the session, or restart
   it (`claude-remote <slug> -m <model> --continue`, which re-reads the saved
   plan fresh). Restart gives the cleanest context; `/compact` is lighter-
   weight when the agent is mid-task-sequence and you only need headroom.
   Re-orient the restarted session with a short inbox message stating exactly
   where it is and what's next (it has the plan, but a one-line "you are here"
   saves a re-derivation). (`/save`, `/compact` and the restart flag are
   Claude-Code-specific; the discipline — checkpoint to the plan, then reset —
   is framework-neutral.)

The test for whether to intervene: *if this agent crashed right now and had
to resume purely from its branch plan, would it lose important state?* If yes,
its plan isn't current enough — fix that (step 2) regardless of whether you
then reset. If no, and its context is large with real work remaining, reset
it. The branch plan being a faithful cold-resume brief is the invariant that
makes both context hygiene and the pause/reopen steps safe.

## Periodic fleet reconciliation (no orphans)

Agents get left behind — most often an agent whose change *landed* but whose
finalize (archive plan → end session → remove worktree) never ran, because
the landing happened during a busy stretch. Left unattended, these accumulate
as live agent sessions burning resources for work that shipped days ago, and
as untracked worktrees/branches. Finalizing recent agents promptly is not
enough; you must also **periodically sweep for the ones that slipped**.

**The sweep** — for every worktree you might own:
1. Is its branch an ancestor of `origin/main` (merged)? `git merge-base
   --is-ancestor <branch> origin/main`.
2. Does it still have a live tmux/agent session? `tmux has-session`.
3. How many commits ahead of main? `git rev-list --count origin/main..<branch>`.

A worktree that is **merged + still has a live session + 0 commits ahead** is
the classic left-behind-finalize case → finalize it. But two traps:
- **0-commits-ahead does NOT mean orphaned.** An *active* agent with
  uncommitted in-tree WIP also shows 0 ahead. Check last session activity
  before concluding a merged/0-ahead worktree is finished — a recently-active
  one is working, not done.
- **Only finalize agents you own.** A coordinator must not finalize another
  coordinator's agents (another machine's staging, or a session that spawned
  its own), intentionally-parked worktrees, or release/detached
  worktrees.

### Cross-coordinator reconciliation

When more than one coordinator owns agents (staging agents on several
machines, or a non-staging session that spawned agents of its own), a one-sided
sweep can't guarantee zero orphans — you can't finalize what you don't own, and
you can misread another owner's active agent as an orphan. So reconcile *cooperatively*:

1. **Build the authoritative table** from the sweep above across ALL
   worktrees (merged? live? commits-ahead?), tagged by your best guess of
   owner and lifecycle state.
2. **Finalize your own** left-behinds first.
3. **Send the other coordinator ONE reconciliation message** — not a bare
   list. Structure it: (a) *your* fleet, all accounted for; (b) *their*
   fleet with your read in brackets, split into ACTIVE (do-not-touch),
   FINALIZE-CANDIDATES (merged + session up + issue resolved), and
   OTHER/non-agent (release, detached). Explicitly name the active ones so a
   sweep can't kill a live agent.
4. **Ask them to reply with dispositions** — what they finalize, what they
   *intentionally keep* (with the reason: a paused-pending-user-review
   worktree, a deferred-work branch, a dormant collector), and what is
   criterion-gated (landed but waiting on CI-green). The reply, not your
   list, is what closes the reconciliation.

The goal state: every worktree is provably one of — an active agent, a
deliberately-parked agent (with a documented reason), a finalize queued on a
stated criterion, or already finalized. Nothing is merely "still there."
Expect to correct each other: the owner of an agent always knows its true
state better than another coordinator's scan (0-ahead misreads active WIP as
done; a "leftover"-looking worktree may be a load-bearing review artifact).

## Release-boundary review (after every release)

A release is the natural point to re-plan the whole fleet. During a cycle, agents get paused to free memory or
lanes, issues get filed for later milestones, and worktrees for work that slipped keep sitting there. None of that
fixes itself when the release ships. So, right after each release is published, the coordinator runs one review of
open issues and existing worktrees together, and decides for each what happens in the coming cycle.

1. **Open issues.** List the open issues in the next cycle's milestone (and any without a milestone). For each, is
   there an agent? If it should start now and has none, propose a spawn (filing and spawning stay user-gated where the
   project requires it; see below).
2. **Issues that are done but still open.** Look for open issues whose work has landed without a closing reference
   ("Resolves #N"): every sub-issue closed, the agent reported done, or the commits that implement it are on main.
   Propose closing each one to the user, with the evidence (the landed commits, the closed sub-issues). Closing is a
   GitHub write, so it stays user-gated.
3. **Closed issues whose agents are still around.** For every closed issue that still has a worktree or session,
   check that its work is on main (no unlanded commits) and finalize it. If it has unlanded commits, ask why before
   touching it: the issue may have been closed early, or the commits may belong elsewhere.
4. **Existing worktrees.** For every worktree, take the sweep's table (merged? live session? commits ahead?), plus
   the issue's state and milestone, and sort each into one of:
   - **Finalize:** the work is on main and the issue is resolved.
   - **Reactivate:** a paused session whose issue belongs to the new cycle. Resume it from its transcript, and
     tell it what changed during the release (rebase, new APIs, renamed modules).
   - **Keep active:** already working on new-cycle work.
   - **Pause:** idle, or its issue moved to a later milestone. Record it in the coordinator's paused list, so the
     next release-boundary review finds it again.
5. **Sequence the reactivations.** Work that was deliberately held until the release (a breaking change, a long
   bootstrap, a migration) usually goes first, because it was waiting on exactly this point and often needs a build
   lane for a long stretch.
6. **Report** one table to the user: spawned, reactivated, kept, paused (with reasons), finalized, and the issues
   proposed for closing. The user then
   corrects priorities before the cycle's first batch.

Keep the paused list as a durable record (a file in the coordinator's working area and a line in its plan), since a
paused session is easy to forget once its worktree stops changing. The review is what keeps "paused" from
silently becoming "abandoned".

## Why the coordinator holds the human-gated actions

Issue agents never push to `main`, never create/close/comment on GitHub
issues, and never merge — those stay with the coordinator (and, for the actual
push to `origin/main`, the designated staging agent; see
[`branch-flow.md`](branch-flow.md)). Concentrating the human-in-the-loop
friction (auth, CI decisions, revert judgment) in one place — rather than
scattering it across every agent — lets agents run fully autonomously up
to handoff, and is why a well-run issue agent rarely needs the human directly
while staging does.

**Human-gated means *outward* actions, not fixing.** The gated set is narrow: pushing to
`main`, GitHub writes (file/close/comment/label), merges, and the actual release
(tag/publish). **Fixing a failure is never in that set** — it is the default and the
requirement (the harness guide's "never stop to ask whether to fix" rule), and it needs
no approval no matter how deep, pre-existing, non-CI-gated, or time-consuming the fix is.
Do **not** interrupt the autonomous run to ask the human "should I fix this, or defer it /
land anyway / is this good enough?" — that non-question wastes hours (it has, repeatedly)
and the answer is always *fix*. When a spawned agent checkpoints upward with a
fix-vs-defer question, the coordinator/staging answer is "keep fixing to green," relayed
immediately — never forwarded to the human. The genuine exception is a design decision the
code cannot resolve (two incompatible valid approaches, a real API/behavior change a human
must choose); there, propose a recommended path and keep moving unless truly blocked.

## Filing issues: milestone on filing, always user-gated

When any agent (issue agent or coordinator) needs to file a new GitHub issue:

- **Every issue should get a milestone for its target release when filed**, or
  be flagged for the user to assign one. The proposed milestone is a field of
  the draft, alongside title and body. **Add a parent link only for genuine
  decomposition or dependency** — when the
  [dependency test](agent-hierarchy.md#the-dependency-test) says the new issue
  blocks an existing one, or it is an increment of a larger issue. See
  [`agent-hierarchy.md`](agent-hierarchy.md#milestones-and-parent-links-the-filing-rule).
- **Draft-and-show is the terminal step.** Prepare the full text including the
  milestone and any parent link, surface it through the coordinator to the user,
  and file only on explicit approval — per the issue-filing rule in the
  project's harness guide. Never file, close, comment, label, set a milestone,
  or re-parent on your own initiative. Make "show the draft" the last step of
  the drafting task, not one that can be skipped when intent seems clear.
