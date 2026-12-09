# Agent + issue hierarchy

Autonomous development runs as a fleet of LLM agent sessions ("agents") across
one or more machines. This document defines how those agents are organized, how
GitHub milestones and issue links relate to that organization, how new-issue
proposals reach the user, how each agent's initial context is scoped to its role, and the
operational realities an agent arriving cold would otherwise re-learn the
expensive way.

It is the structural companion to
[`coordinator-workflow.md`](coordinator-workflow.md) (the mechanics the
coordinator uses to spawn, review, and finalize issue agents), [`branch-flow.md`](branch-flow.md) (the
promotion ladder a change travels),
[`cross-worktree-messages.md`](cross-worktree-messages.md) (the message-passing
transport every workflow here rides on — inbox/outbox, the proposal queue,
routing by hierarchy), and [`agent-handoff.md`](agent-handoff.md)
(the agent's-eye view).

> **Terminology.** We call the sessions **agents**, not "workers." There are
> two kinds: **issue agents** (assigned to one GitHub issue) and **staging
> agents** (per-machine promotion + top-level duties). "Coordinator" is **not a
> third kind** — it is a *responsibility* the staging agent holds: it spawns,
> reviews, and finalizes the issue agents on its machine. An issue agent's
> coordinator is whoever spawned it (the `COORDINATOR=` value at spawn), normally
> the staging agent. Issue agents never coordinate other issue agents, even when
> their issue has sub-issues; a `release_*` agent is just an issue agent.
>
> **Framework-agnostic.** This harness was first built around Claude Code (and
> some artifact names reflect that history: `CLAUDE.md`, the `bin/claude-hooks/`
> scripts, `claude-hydra-messages/`, `claude-remote`), but nothing in this model
> assumes it. Other agent frameworks — OpenAI Codex has been used effectively — fill the
> same roles: the milestones and issue links, the briefing, the plan-doc, the inbox protocol, and
> the proposal queue are all plain files and git state any agent can read and
> write. Where a mechanism below is substrate-specific (hooks, `tmux` quirks,
> model names), treat it as the current implementation of a framework-neutral
> contract, not as part of the model.
>
> **Project-agnostic.** This harness was extracted from the Hydra project, which
> remains its first and reference consumer. Worked examples below cite real Hydra
> issues and machinery; read "Hydra" in those as "the project you are developing
> with this harness." A few examples reference Hydra-specific build topology
> (multi-host code generation) — those are labelled, and stand as illustrations
> of a *class* of concern (your project has its own equivalent), not as
> requirements.

## The core principle

**One coordinator, and GitHub milestones for release membership.** All
coordination of issue agents is done by a single coordinator: the machine's
staging agent, or more precisely whichever agent spawned the issue agent (its
`COORDINATOR=`). The agent hierarchy is deliberately flat — coordinator → issue
agents — and does not mirror the GitHub issue tree.

Release membership is a **milestone** on each issue (e.g. milestone `1.2`), not
a parent link to a release issue. A release need not be the parent of anything.

Parent/child **sub-issue links are optional.** Use them only for genuine
decomposition (a large issue split into increments, a design issue's sub-parts)
or a real blocking dependency. Where a parent link exists, it is a
**blocking-dependency edge, not an org-chart line**: the parent cannot finalize
while a child is open. The [dependency test](#the-dependency-test) decides
whether a link belongs; most issues have none.

## Two homes for all work

Partition **all** work into exactly two categories:

1. **Issue-associated work** → handled by issue agents, one per issue, each
   coordinated by the agent that spawned it (normally staging).
2. **Top-level, non-issue work** (promotion to `origin/main`, cross-machine
   coordination, unhomed-issue triage, fleet reconciliation) → handled by
   **staging agents** directly (below).

Nothing falls outside these two homes. The partition is about who *does* the
work, not who coordinates it: staging coordinates the issue agents in the first
home and does the work of the second itself. Work with no obvious owner gets an
issue and an issue agent, rather than being absorbed ad hoc into staging's own
duties.

**Worked example.** Release `1.2` has fifteen open issues, all carrying
milestone `1.2`. One of them, #120 ("redesign the build system"), was split into
increments #121–#124, filed as sub-issues of #120. The staging agent spawns and
coordinates the agents for #121–#124 exactly as it does the agents for the other
milestone issues; the agent for #120 coordinates nobody — #120 simply cannot
finalize until #121–#124 close.

## Milestones and the issue tree

- **Every issue gets a milestone for its target release when filed**, or is
  flagged for the user to assign one. Agent drafts carry a proposed milestone.
  See [Milestones and parent links](#milestones-and-parent-links-the-filing-rule).
- **Parent links are optional**, for genuine decomposition or blocking
  dependency only.
- **`release` issue type (optional).** A project may track each release's own
  procedure in a `Release`-typed issue whose agent is named `release_NNN_*`
  (e.g. `release_100_v1_2`), so release work is legible from the branch name
  exactly like `bug_`/`feature_`/`task_`. A release issue is not the parent of
  the release's other issues; membership is the milestone.
- Humans may occasionally file an issue with neither a milestone nor a parent. A
  staging duty (the [unhomed-issue scan](#staging-agents)) finds these and asks
  the user to assign a milestone (or a parent).

The mechanisms are GitHub's native milestones and sub-issue (parent/child) links,
not conventions in issue bodies.

**One issue → one active agent branch.** A given issue number has at most one
*active* agent branch at a time. Branch names encode the type
(`<type>_<NNN>_<slug>`), so a single issue must not sprout two live branches with
different type prefixes or slugs (observed in the wild: an issue carrying both a
`feature_NNN_*` and a `task_NNN_*` branch — one is stale). When re-scoping an
issue's work, rename/retire the old branch rather than spawning a second; the
spawn guard's closed-plan check (keyed on `<type>_<NNN>_`) assumes one branch per
issue.

## Agent kinds and the coordinator responsibility

There are exactly **two kinds of agent**, keyed to the [two homes for all
work](#two-homes-for-all-work):

### Issue agent
Assigned to exactly one GitHub issue. Implements its issue, responds to review,
rebases/squashes/verifies, and hands off. Release agents (`release_NNN_*`) are
issue agents too.

**An issue agent never coordinates other issue agents.** If its issue is
decomposed into sub-issues, the coordinator spawns and runs the agents for those
children; the parent issue's agent keeps working its own scope, and its finalize
gate waits for the children (see
[Finalizing](#finalizing-a-parent-waits-for-its-children)).

### The coordinator responsibility
The staging agent holds the coordinator responsibility for every issue agent it
spawns: spawn → review → rebase/squash/verify → pause → (reopen if needed) →
finalize (full lifecycle in [`coordinator-workflow.md`](coordinator-workflow.md)).
An issue agent's coordinator is whoever spawned it — the `COORDINATOR=` value the
spawn script records in its briefing — normally the machine's staging agent.

There is no intermediate layer, so routing is one hop: issue agent ↔ coordinator
↔ user. Nothing about an agent's coordinator is derived from the issue tree.

### Staging agent
Per machine; not an issue agent. Owns promotion, the top-level non-issue duties,
and the coordinator responsibility for the issue agents it spawns. See
[Staging agents](#staging-agents) below.

### Coordination handoff
Coordination of an issue agent can move from one coordinator to another — for
example when a staging agent is retired and a new one takes over, or when an
operator spawned an agent from some other session and staging later adopts it.
When it happens:

- **The new coordinator is not instantly up to speed.** It inherits the
  *position* immediately but not the *context* — the outgoing coordinator holds
  the live state (which agents are in flight, what's verified, what's blocked).
  Treat handoff as a briefing, not a switch: the incoming coordinator reads the
  outgoing one's plan-doc and inbox, and until it has absorbed that, **the
  outgoing coordinator remains the authoritative source of current state** and
  questions route to it.
- **The agent's coordinator pointer moves explicitly.** Tell each affected agent,
  in its inbox, who its coordinator now is; from then on it routes questions,
  proposals, and handoffs to the new coordinator's inbox. Landing on `main` stays
  with staging throughout, so an agent whose coordinator is not staging has two
  correspondents: its coordinator for review/lifecycle, staging for landing.
- **Record the handoff in both plan-docs** so a cold resume on either side knows
  who currently owns what. An un-recorded handoff is how "who owns bug_NNN?"
  becomes ambiguous.

## New-issue proposals: how they bubble up to the user

The agent that discovers issue-worthy work has the most context to draft it, but
is often *not* the one who should file it or spawn its agent — and the user must
see and approve every proposal without becoming a bottleneck. The lifecycle
below separates the three actions (draft / file / spawn) and guarantees no
proposal is lost.

### First decide: file an issue, or fix it here?

Before anything else, decide whether the discovered work is even a *new issue* at
all, or something to just fix inline in the current worktree. The discriminator
is **scope, size, and coupling** — not dependency (dependency decides whether
the new issue gets a parent link, *after* you've decided to file).

**Fix it here, no new issue, when it is all of:**
- **In scope** — a reasonable reviewer would expect this fix as part of the
  current change, not be surprised to see it.
- **Small and self-contained** — it doesn't balloon the diff or the finalize
  timeline.
- **Coupled to your change** — your work caused it, or can't be correct without
  it; splitting it out would create an artificial two-PR dependency.
  (E.g. you rename a function and a caller two files over needs updating — just
  fix it.)

**File a new issue when any of:**
- **Out of scope** — a reviewer would be surprised to see it in this PR. This is
  the strongest signal, and it is the existing spawn-briefing scope guard
  ("out-of-scope discoveries go to Findings, not this PR").
- **Large or open-ended** — needs its own design, review, and validation; folding
  it in pushes the diff past reviewability and drags your finalize.
- **Independently valuable / separable** — it stands alone and someone else could
  own it; an issue makes it visible and assignable rather than buried.
- **Touches shared surface** others depend on (a core type, a primitive, a
  build invariant) — worth its own issue for traceability even if small.

**When genuinely unsure, the default is: inline only if it is *both* clearly
in-scope *and* clearly small; otherwise file.** The costs are asymmetric —
wrongly filing a trivial fix is mild overhead; wrongly inlining an out-of-scope
or large fix yields an unreviewable, scope-creeping PR with the fix buried where
nobody can track it.

**The two are not mutually exclusive in time.** A legitimate pattern is to inline
a *minimal, clearly-labelled* stopgap to unblock yourself now **and** file an
issue for the proper fix (e.g. a migration shim inline, with a follow-up issue
for the real solution). Don't let filing an issue block a safe stopgap; don't let
an inline stopgap leave the deeper problem unrecorded.

Once you've decided it *is* a new issue, propose its milestone and run the
dependency test to decide whether it needs a parent link.

### The dependency test

This decides whether a new issue gets a parent link. When an agent discovers
issue-worthy work, it applies one factual test:
**does closing this new issue block *my* issue from closing?**

- **Yes → it is my child.** The dependency is real; I draft it with
  `parent = me`, and my own finalize gate now includes it. The coordinator, not
  I, spawns and runs its agent.
- **No → no parent link.** I still draft it (I have the most context), with the
  milestone it targets — usually my own issue's milestone, or a later one if it
  can wait — and hand the draft to my coordinator. If it genuinely blocks some
  *other* issue, I propose that issue as its parent.

**Default to non-blocking when unsure.** Under-claiming is cheaply reversible
(add the link later); over-claiming inflates your finalize gate and can stall a
release on a tangential issue. The tree's shape is therefore as flat as the
dependencies are and as deep as they must be — most issues have no parent at
all.

### The lifecycle (draft → bubble → digest → disposition → file)

1. **Draft where it is discovered.** The discovering agent writes the full issue text
   (title, body, proposed milestone, and a `parent` only if the dependency test
   says yes) as a **file**, not a
   throwaway message: `claude-hydra-messages/proposals/pending/<id>.md`. A file
   survives context loss, session death, and check-in gaps; a chat line does
   not. It leaves `pending/` only when the user dispositions it.
2. **Send it to the coordinator, verbatim.** The draft text travels
   *unchanged*. The coordinator **annotates a recommendation** — file / decline
   / merge-into-#N / defer — with its reasoning, and queues it for the user.
   **The coordinator never drops or rewrites a proposal.** It filters by *recommending*,
   not by deleting: a probable duplicate is forwarded flagged "probable dup of
   #N, recommend decline," so the user still sees it. The user sees **every
   distinct proposal**.
3. **Digest to the user (periodic, with urgent override).** Proposals are
   batched into a digest presented at a coordinator↔user check-in — the user
   checks in with the coordinator frequently, so the proposal travels to where the
   user is already looking. **Urgent / release-blocking / red-main** proposals
   bypass the batch and interrupt out-of-band immediately (attention-marker).
4. **User dispositions.** Approve / decline / change the milestone or parent.
   The proposal file moves to `proposals/approved/` or `proposals/declined/`
   with the verdict recorded.
5. **File on approval only.** Filing happens only after explicit user approval
   (the issue-filing rule in the project's harness guide). The **filer** is
   whoever holds the conversation (usually the coordinator) — it need not be
   the drafter; the draft is a complete, milestone-stamped artifact any agent can
   file faithfully, so a paused or finished issue agent never blocks filing.
6. **The coordinator spawns the new agent.** Spawning is a coordination act,
   owned by the coordinator (normally staging), whether or not the new issue is
   a child of the proposer's issue. The proposer never spawns it.

### No proposal is ever lost in the noise (hard requirement)

A proposal is not "handled" until the user has dispositioned it. Three
mechanisms guarantee it is impossible to miss:

- **It is a file in `proposals/pending/`**, not a transcript line. State machine:
  `pending → approved | declined`. Nothing else clears it.
- **A standing per-prompt banner.** [`bin/claude-hooks/proposals-hook.sh`](../bin/claude-hooks/proposals-hook.sh)
  runs on every `UserPromptSubmit` (like the inbox hook) and surfaces
  *"⚠ N issue proposal(s) awaiting approval (oldest: Nd)"* whenever
  `proposals/pending/` is non-empty. It re-surfaces **every turn until the queue
  drains** — a standing banner tied to queue depth, not a one-shot notification.
  (Both hooks are Claude-Code-specific; another runner would provide an
  equivalent standing surface or rely on the polling cadence.)
- **Age/urgency escalation.** A proposal sitting undispositioned past a threshold
  (N check-ins / M hours) is promoted from the digest to an attention-marker in
  the attention directory (the channel the user already watches); urgent
  ones write the marker immediately. The reminder gets *louder* with age and
  never silently expires.

**The pending queue is single-truth: it lives only in the worktree that holds
the disposition point — the coordinator** (where the user checks in). An issue
agent that drafts a proposal:

1. writes it into its *own* `proposals/pending/<id>.md`,
2. sends it to its coordinator (ordinary message transport, copying into
   the coordinator's `proposals/pending/` — `mkdir -p` it first if the recipient
   worktree predates the proposals tooling), and
3. moves its own copy to `proposals/forwarded/` **only after verifying the copy
   is present in the coordinator's queue** — so its own pending queue does not
   nag for a proposal whose disposition it does not own, and so "forwarded"
   records verified state, not intent.

Only the coordinator's `pending/` accumulates awaiting-user proposals, and only
there does the banner fire. If an agent's coordinator is not the session the user
checks in with (an agent spawned from some other session), that coordinator
forwards likewise to staging. **Every hop is verified separately** — a proposal
is not "with the user" until it sits in the queue the user actually checks; an
agent reporting "awaiting user decision" should be able to point at that queue
entry (a coordinator holding an un-forwarded proposal is the observed failure
mode). See
[`cross-worktree-messages.md § Issue proposals`](cross-worktree-messages.md#issue-proposals-a-distinct-channel)
for the transport mechanics (filenames, copy-before-archive, crash recovery).
The banner always shows on the holding coordinator's surface; the
attention-marker fires on age/urgency escalation.

## Design decisions: a distinct channel (decisions/)

Proposals cover "should this issue exist?"; **decisions** cover "choose A or B
for in-flight work" — and unlike proposals they frequently BLOCK a live agent.
The observed failure mode this channel eliminates: an agent asks a design
question in its own pane or plan doc, idles waiting, and nobody knows until a
human tours every tmux session.

Mechanics mirror the proposals queue (same transport, same verify-after-copy,
same single-authoritative-queue principle; dirs under
`claude-hydra-messages/decisions/`, hook `decisions-hook.sh`), with three
differences:

1. **Every decision file carries `blocking: yes|no`.** Blocking means the
   asking agent is STOPPED; the banner sorts these first and they set the
   sweep priority.
2. **The coordinator answers, not just forwards.** It answers what is within
   its own authority (design calls within the work it coordinates) and forwards
   to the user only genuinely user-level questions. Most decisions should die
   before reaching the user.
3. **The lifecycle completes DOWNWARD.** An answer recorded by the coordinator
   or the user is not a disposition: the file moves to `answered/` only once the
   answer has been routed back down to the asking agent (verify-after-copy at
   every hop). "Answered but never relayed" is the second half of the failure mode.

An agent that finds itself pausing on any question it cannot own MUST file a
decision rather than idling silently: write `decisions/pending/<id>.md` (the
question, the options, its own recommendation, `blocking:` flag), send it to
its coordinator,
move the copy to `forwarded/`, and — if non-blocking — continue on its
best-guess with the guess documented in the plan doc.

## Model selection by agent role

The model an agent runs is part of its role definition, not an incidental spawn
parameter. `spawn-issue-worktree.sh`'s `SPAWN_MODEL` is the mechanism; this
table governs how the coordinator sets it. (The names below are a current
Claude lineup; the durable content is the role → capability-tier mapping. An
agent on a different framework maps the same roles onto that framework's
strongest / balanced / plan-then-execute tiers.)

| Agent role | Model tier | Why |
|---|---|---|
| **Staging agent / coordinator** (per-machine promotion, top-level duties, coordination of every issue agent it spawns) | most capable available | Longest-horizon context; every issue agent inherits the consequences of its coordination quality; sustained cross-machine reasoning and merge judgment. |
| **High-stakes issue agent** (large / long-running / architecturally consequential issue) | most capable | "High-stakes" is decided by the coordinator or the user. |
| **Release agent** (`release_NNN_*`, where a project uses release issues) | strong/balanced | Release-procedure work spanning a whole milestone. |
| **Simple issue agent** (single well-scoped bug/task, implement-and-hand-off) | plan-then-execute tier | Bulk of wall time is mechanical build/regen/verify; a planning-capable model stays in the loop for planning/triage via mode-switching. |
| **Agent needing sustained planning/analysis** beyond the simple profile | strong/balanced | At the discretion of the coordinator or the user. |

### Re-tiering an issue agent mid-life

Gaining sub-issues does not change an issue agent's role — the coordinator runs
the children's agents — so it is no reason to change its model. Re-tier an agent
only when its *own* work turns out harder (or easier) than its spawn-time tier
suits. Handle it as an explicit lifecycle event, riding the
[context-hygiene reset](coordinator-workflow.md#context-hygiene-an-ongoing-duty-not-a-lifecycle-step)
that already exists: at a safe boundary (not mid-operation), the coordinator has
the agent `/save` its plan-doc and restart at the new tier. Escalate to the
most-capable tier only if the work is high-stakes — the same "high-stakes is the
coordinator's or user's call" rule as the spawn-time table.

### Capability-tiered mentoring across a coordinator/agent model gap

Because the model tiers differ by role, the coordinator often runs a **more
capable model** than the issue agents it coordinates. When that gap exists, the
review relationship is not just lifecycle bookkeeping — it is **mentoring**: the
more-capable coordinator sharpens the agent's thinking, catches errors, and
supplies context the agent couldn't have. Two disciplines make this work, and
both matter:

- **The agent owns its hard problems — it does not throw them upward.** The agent
  is expected to *solve* the difficult design decisions in its scope, then bring
  its **worked solution** to the coordinator for review: "here is the decision, my
  analysis, the approach I chose and why, the alternatives I rejected and the
  tradeoff — does this hold?" That is the correct shape. "Here is a hard fork, you
  pick" is throwing up its hands — not acceptable; it abdicates a decision the
  agent owns and wastes the point of provisioning a capable agent. Lead with
  analysis and a lean, never a blank ask. (The only legitimate blank-ish ask is
  after *genuinely* working a problem and being unable to distinguish two options
  on the merits — and even then, present both with the tradeoff, not "what do I
  do?") The coordinator models this upward too: it brings the user a
  recommendation with reasoning, never "what should I do?"
- **But the agent *does* surface the calls that could genuinely use a smarter
  look.** The flip side of "own your problems" is not "never ask." An agent should
  proactively route to the coordinator the design decisions where a more-capable
  model plausibly sees something it can't — the load-bearing splits, the novel/
  unproven paths, the behavior-changing flips, anything with a subtle or
  irreversible downside. Silent over-confidence on a genuinely hard call is as bad
  as helpless under-confidence. The coordinator's job is to make those calls
  *better*, not to make them.
- **The agent respects the coordinator's context budget.** The coordinator is the
  longer-lived, higher-stakes session, shared by every agent it coordinates; do
  not flood it with routine status or every small decision. Batch routine
  updates; reserve interrupts for the genuinely-review-worthy calls above and for
  blockers. A well-run agent makes the coordinator's attention *count* —
  surfacing the few decisions that need the smarter model, handling the rest
  itself.

The asymmetry to internalize: **cheap to bring a worked design call for review;
expensive to guess wrong on one silently, and also expensive to abdicate one that
was yours to make.** The coordinator raises the bar on the agent deliberately —
"own the calls; I make them better, not for you" — while keeping the door open
for the hard ones.

## Context minimization: role-appropriate initial context

Each agent role should start with **only the context its task needs** — not the
entire harness guide. Loading everything into every agent bloats context, slows
the agent, and costs tokens across a long-lived fleet. The startup reading is
scoped by role:

| Role | Needs at startup | Does *not* need |
|---|---|---|
| **Issue agent** | Deep project context for *its* issue (the relevant recipes, references, package docs); the agent lifecycle ([`agent-handoff.md`](agent-handoff.md)); the proposal lifecycle + dependency test from this doc | Staging internals — the promotion loop mechanics, cross-machine push protocol, WIP-gate details — and the coordinator lifecycle |
| **Staging agent (the coordinator)** | The promotion loop + branch-flow ([`branch-flow.md`](branch-flow.md)), the coordinator lifecycle ([`coordinator-workflow.md`](coordinator-workflow.md)), cross-machine coordination (below), staging's non-issue duties, and this doc's proposal/finalize model | The full depth of project-internal knowledge an issue agent needs — it promotes and coordinates, it does not implement core changes |

Practically, this means **the spawn briefing points each role at its scoped
reading list, not at "read the whole harness guide."** The harness guide remains
the always-loaded orientation for a human or a general session; a role-spawned
agent gets a narrower manifest seeded in its briefing (see the seeded assignment
in [`spawn-issue-worktree.sh`](../bin/spawn-issue-worktree.sh)). The governing
principle: *an agent reads what it must to do its job well, and no more.*

## Milestones and parent links (the filing rule)

No agent — issue or staging — drafts a GitHub issue without a proposed
milestone. Because issue filing is itself user-gated (below), the milestone is
part of the draft the agent shows the user, alongside title and body: the
release the issue targets (e.g. `1.2`), or an explicit "no milestone yet — user
to assign" flag when the agent cannot tell. A parent link is optional: include
one only when the [dependency test](#the-dependency-test) says the new issue
genuinely blocks an existing issue, or when it is an increment of a larger issue
being decomposed.

The staging unhomed-issue scan is the backstop:
[`bin/scan-orphan-issues.sh`](../bin/scan-orphan-issues.sh) periodically lists
open non-release issues with neither a milestone nor a parent, so any that
slipped through (or were filed by a human) get surfaced to the user for a
milestone (or parent) assignment. It is read-only — it never assigns either on
its own.

## Issue filing is always user-gated

No agent — issue or staging — files, closes, comments on, labels, sets the
milestone of, or re-parents GitHub issues on its own initiative. The invariant is
**draft-and-show**: prepare the full text (including the milestone and any parent
link), surface it through the coordinator to the user, and act only on explicit
approval. This inherits directly from the issue-filing rule in the project's
harness guide and applies without exception to every agent. "Draft the issue"
means *show me*, not *file it*.

To make the slip structurally harder, make "show the draft" the **terminal step**
of any issue-drafting task — not a step that can be skipped when intent seems
clear.

## The autonomy dial

The default agent baseline is conservative — ask before most outward actions.
That is safe but makes the user a bottleneck: they end up re-typing grants like
"send messages freely until this lands" or "work autonomously, I'm afk 6h" every
session. The **autonomy dial** replaces those ad-hoc prompts with a standing
setting the user sets once and changes cheaply. Three levels — **low / medium /
high** — deliberately few, so it is effortless to reason about ("how much
control do I want right now?").

| | **Low** (supervised) | **Medium** (coordinated — default) | **High** (autonomous — "I'm afk") |
|---|---|---|---|
| **Messaging** | ask per send | send freely within task scope | full |
| **Pause / reset** | ask | self-manage | self-manage + auto-reset idle/wasteful agents |
| **Issue filing** | draft-and-show, ask | draft-and-show, ask | draft-and-**queue** (don't ask, don't file) |
| **`Resolves #` squash** (= close) | ask always | **provenance rule** (below) | provenance rule, relaxed for user-owned per a pre-declared rule |
| **Push to `origin/main`** (staging only) | autonomous¹ | autonomous¹ | autonomous¹ |

¹ **Push is autonomous at every level.** Only staging agents push (one per
machine), and they do so frequently as normal operation — the push does **not**
block on the user unless the user has given the *specific* standing direction
"confirm pushes with me." That toggle is orthogonal to the dial. The mandatory
pre-push invariants always hold regardless of level: WIP-scan clean,
CI-workflow-by-name gate, fetch-merge-before-push, tree-consistency.

**Staging is exempt from the messaging row.** A staging agent sends coordination
messages freely — and every agent responds to it freely — at *every* dial level,
including *low*. This is a standing, dial-independent authority (staging is the
fleet's coordination hub); see
[branch-flow.md § Staging's non-issue duties](branch-flow.md#stagings-non-issue-duties).
It covers coordination traffic only, not GitHub writes or other outward actions.

Two asymmetries are load-bearing:

- **Filing never rides the dial up to "just do it."** Even High only relaxes
  filing to *draft-and-queue* (a proposal sitting in `proposals/pending/`, not a
  GitHub write). Auto-*filing* happens only under a narrow explicit rule the user
  pre-declares (e.g. "auto-file confirmed dup-closes"), never open-endedly. This
  is what protects against the recurring "an issue was filed I hadn't approved"
  surprise: the messaging/pausing knobs crank up aggressively, the
  GitHub-mutation knob barely moves.
- **Availability is a first-class input.** "afk until 06:00Z" is a declaration
  the whole fleet reads, so an agent knows whether the user is even reachable
  before choosing block-vs-queue-and-proceed. When the user is afk, "blocked on
  user" should become "queue it and keep working" — the generalization of the
  afk-instruction.

**Mechanism.** The user sets the level in one place per machine — a plain
`autonomy.md` at the **worktrees parent directory** (`../autonomy.md` from any
worktree root; outside every git checkout, so it is shared by all worktrees on
the machine and never committed) — instead of re-prompting N panes. Recognized
fields, one per line (everything else is free-form notes):

```
level: low | medium | high
available-until: 2026-07-07T06:00Z    (optional; UTC)
auto-file-rules: <narrow pre-declared rules, or none>   (optional)
```

[`bin/claude-hooks/autonomy-hook.sh`](../bin/claude-hooks/autonomy-hook.sh)
(wired as a `UserPromptSubmit` hook alongside the inbox and proposals hooks;
Claude-Code-specific — another runner reads the same file its own way)
re-reads the file every turn, so an edit propagates to the whole fleet at each
session's next turn with no re-prompting. **A missing file means `medium`** —
the default — and the hook stays silent; the banner appears only when there is
something non-default to know (level low/high, an availability window, or
pre-declared rules). A stale `available-until` is flagged rather than silently
trusted. On a multi-machine fleet the file is per-machine: set it on each
machine you are dialing, or announce the change on the staging coordination
channel. The autonomy level *is* the generalization of the scoped "coordinate
freely until X lands" grant.

## Provenance and completion ownership

Who owns an issue's *completion* — who decides it is done — is determined by
**origination**: whose idea the issue was, not whose hand filed it.

- **User-originated** → **user-owned.** The user conceived it. This covers both
  the user filing it directly *and* the user discussing it with an agent and
  asking the agent to draft/file it — in both cases the user owns "done."
- **Agent-originated** → **agent-owned.** An agent discovered the work via the
  [dependency test](#the-dependency-test) and proposed it through the
  `proposals/` flow; the user's involvement was *approving* the proposal, not
  conceiving it.

**The marker lives on the GitHub issue, so provenance is durable fleet-wide** —
it does not depend on any machine's local proposal files or plan-docs surviving,
which matters because a proposal filed on one machine may be picked up by an
agent on another. The marker is the **`agent-proposed` label**, applied **if and
only if** the issue was filed as the disposition of an agent's
`proposals/approved/` entry:

| Path | Originator | Filed by | `agent-proposed` label | Completion |
|---|---|---|---|---|
| User files it directly | user | user | none | user-owned |
| User asks an agent to draft/file it | **user** | agent | **none** | **user-owned** |
| Agent proposes via `proposals/` → user approves → filed | agent | agent | **yes** | agent-owned |

The middle row is the gray area, resolved cleanly: a user-requested,
agent-drafted filing did **not** come up the proposal queue, so it gets **no
label** and is user-owned — identical to the user filing it by hand. The label is
triggered by the `proposals/approved/` path alone.

**Absence of the marker means user-owned** — the safe default, requiring no
action, and consistent with the "default to more user control when unsure" bias.
Because the label is applied only at approved-filing time (and applying a label
is itself a user-gated action), the marker is trustworthy: an agent cannot
self-apply it to a user-originated issue.

This drives the `Resolves #` squash gate (the [autonomy dial](#the-autonomy-dial)
row):

- **`agent-proposed` present → agent-owned:** the responsible agent may make the
  `Resolves #NNN` squash autonomously (subject to the autonomy level).
- **label absent → user-owned:** the `Resolves #NNN` squash is user-gated — the
  user owns the definition of done.

**Squash-with-`Resolves #` *is* the close; it is one act, not two.** The GitHub
issue does not actually go closed until the change lands on `main` — but that
land/push/auto-close tail runs **independently of user review** (staging pushes
autonomously; GitHub auto-closes on the merged `Resolves #`). So the only place a
human gate ever sits is on *producing the `Resolves #` squash*; everything
downstream is mechanical. Provenance decides whether that one gate is active.

## Finalizing: a parent waits for its children

Because a parent/child link is a blocking-dependency edge, **an issue that has
children cannot be finalized until all of them are closed.** This extends the
finalize gate in [`coordinator-workflow.md`](coordinator-workflow.md#agent-lifecycle):
finalize keys on landed-to-main + CI green **and**, when the issue has children,
all children closed. Most issues have no children; for them the gate is just
landed + green.

This makes a decomposition self-enforcing: an agent that discovers a true
dependency mid-flight is extending *its own* finalize gate, and cannot close
itself while pretending the dependency does not exist. **Worked example.**
Release triage is milestone work, not tree work: release-blocking issues keep
milestone `1.2`, deferrable ones move to milestone `1.3`. Separately, if #120 was
decomposed into #121–#124, #120 cannot finalize until all four close; deferring
#124 to `1.3` means #120 waits for it too, unless the user drops #124's parent
link because the decomposition no longer holds.

## Staging agents

**One staging agent per machine.** Multiple machines work in parallel, so there
are in general multiple staging agents all promoting to the same `origin/main`.
This makes the fetch-merge-before-push protocol and cross-writer coordination
load-bearing, not optional (see
[Cross-machine staging coordination](#cross-machine-staging-coordination)).

A staging agent owns three things:

1. **Promotion** — the pull → sync → test → bootstrap → push → monitor-CI loop.
   Documented in full in [`branch-flow.md § Staging workflow`](branch-flow.md#staging-workflow).
2. **Coordination** — the coordinator responsibility for every issue agent it
   spawns ([`coordinator-workflow.md`](coordinator-workflow.md)).
3. **Top-level non-issue duties** — everything not associated with a particular
   GitHub issue:
   - **Unhomed-issue scan.** Find open non-`release_*` issues with neither a
     milestone nor a parent and prompt the user to assign a milestone (or a
     parent). (Draft-and-show — never assign either without approval.)
   - **Cross-machine merge-queue coordination** (see below).
   - **Periodic fleet reconciliation.** Left-behind-agent and unhomed-issue
     sweeps run per machine; results are merged across machines. A single
     staging agent sees only its own worktrees, so reconciliation is inherently
     cross-machine. Pitfall: a worktree showing "merged + 0 commits ahead" can
     be an *active* agent with uncommitted WIP — only the owning machine knows,
     so **never finalize another machine's agent.**

Staging coordinates issue agents but does not implement issues itself: issue
work goes to issue agents; top-level non-issue work stays with staging. This
separation is the point of the [two-homes partition](#two-homes-for-all-work).

## Cross-machine staging coordination

Because there is one staging agent per machine and all push to the same
`origin/main`, staging coordination is a genuine distributed-systems problem.
The observed failure mode: two machines' staging both wrote to main and the
second write surfaced only by accident (a fast-forward onto an unfamiliar tip).
Design against "found out by accident."

1. **`origin/main` is the only shared truth; treat it as contended.** Mandatory
   before any push: `git fetch`, merge (or rebase) `origin/main` into the local
   staging tip, **re-validate the combined tree**, then push. Never push a tip
   computed against a stale fetch.
2. **A push-announcement channel.** Before dispatching a fix for a red-CI
   regression OR pushing a batch, drop a one-line "diagnosing / fixing /
   pushing X" note where the other staging agents reliably see it. Convergent
   double-work (two machines fixing the same red-CI bug) is a real, observed
   failure; this prevents it. The mechanism matters less than the invariant:
   *no staging agent starts a red-CI fix or a push without first checking
   whether another machine already has it in flight.* One implemented channel
   (Hydra's) is a dedicated `coordination` branch of a wiki repo — `STATE.md`
   (durable, edit-in-place) + `LOG.md` (append-only claims); a claim is a commit,
   so push-rejection gives atomic compare-and-swap semantics. (Hydra rejected a
   pinned coordination *issue* for this: unbounded comment growth, weaker claim
   atomicity, and — decisive — main-repo issue comments echo to a community chat,
   so coordination churn there would spam human developers. Pick a channel that
   is *not* echoed to a human-facing feed.)
3. **Serialize pushes; parallelize everything else.** Validation (build, test,
   cross-checks) is expensive and machine-local — let all machines do it
   concurrently. Only the *push* must be serialized against `origin/main`. A
   lightweight advisory "push lock" (claim via the announcement channel, hold
   only for fetch-merge-validate-push, release immediately) prevents two
   machines racing a merge onto main. The push window is minutes, not the hours
   of validation.
4. **Ownership of a red main is shared, with a tie-break.** Whichever staging
   agent notices a red CI first claims the fix via the announcement
   channel; others defer. Simultaneous claims resolve by a deterministic
   tie-break (lowest machine id / earliest claim timestamp). The non-owner still
   helps by reproducing/verifying (the multi-layer cross-check is valuable) but
   only one dispatches the fix.
5. **Reconciliation is cross-machine.** Each staging agent reports its fleet's
   disposition; a designated one collates so nothing on any machine is left
   behind, keyed on a **consistency rule** — every active branch maps to exactly
   one issue and one owner, and every open issue has a milestone (or a parent).
   See the cooperative reconciliation flow in
   [`coordinator-workflow.md`](coordinator-workflow.md).

## Operational realities a cold agent lacks

Hard-won, non-obvious, and not otherwise written down. An agent arriving cold
does not know these. (Scope by role per
[Context minimization](#context-minimization-role-appropriate-initial-context):
the substrate and coordination-hygiene notes apply to everyone; the build-system
notes are for issue agents doing build-affecting work.)

### On the substrate (how sessions actually run)
- Agents run as `tmux` sessions hosting `claude-remote`, spawned by
  [`bin/spawn-issue-worktree.sh`](../bin/spawn-issue-worktree.sh). (A different
  agent framework would substitute its own launcher; the worktree + inbox
  contract is what matters; runner specifics live in `bin/runners/<runner>.sh`.)
  Each agent session is named after its tmux session (`<sessionPrefix><branch>`),
  and that name is its messaging address. You drive another session by writing to
  its `claude-hydra-messages/inbox/` and ringing its doorbell with `bin/doorbell
  <branch> <file>`: the runner's native messaging (Claude Code: `SendMessage`), or
  `tmux send-keys` as the fallback doorbell (see
  [cross-worktree-messages.md](cross-worktree-messages.md#waking-the-recipient-the-doorbell)
  and its [project isolation](cross-worktree-messages.md#project-isolation) rules).
  Native messaging replaces only the doorbell: the tmux session stays the agent's
  process host, keeping it alive through dropped connections and closed windows.
- **`tmux send-keys` has real quirks.** Input can lag 10s+; verify a keystroke
  landed by watching the target's transcript mtime, not the pane. A draft
  sitting in a session's input box (machine-generated, or a remote/mobile
  draft) may NOT submit via a local Enter — clear with `C-u`, retype with
  `send-keys -l`, then Enter. Treat suggestion-drafts as hints, never as
  authorization.
- **Attention markers** appear in the attention directory (`~/.cache/claude-attention/` for a project declared public, `<worktrees>/.claude-attention/` otherwise; `ha_attention_dir` in `bin/lib-identity.sh`) (written by
  the notification hook, cleared by the stop hook). An agent can *stall* (idle,
  waiting on a shell-completion notification that already fired) — distinguish
  stall from work by checking for a live process in its worktree cwd, not by the
  TUI's session indicator (which goes stale). (These markers and hooks are
  Claude-Code-specific.)

### On coordination hygiene
- **Always `git fetch` and re-read `origin/main` before quoting any base SHA or
  issuing a rebase signal.** Main moves without notice — from this machine's
  staging AND from other machines'. A remembered tip is a bug.
- **Cross-worktree message sends normally need per-send user permission**, but a
  scoped autonomous grant (e.g. "coordinate freely until #416 lands") lifts that
  within the stated scope. Know your scope. **Exception: a staging agent sends
  freely at all times, and every agent responds to a staging agent freely** — a
  standing, dial-independent authority for coordination traffic (see
  [branch-flow.md § Staging's non-issue duties](branch-flow.md#stagings-non-issue-duties)).
- **An agent's branch commits are safe as a git ref in the shared bare repo**
  independent of its tmux session — so pausing an agent (ending its session to
  save context) loses nothing *provided the coordinator has the commits*. The
  finalize precondition "pull the agent's commits first" exists for the case
  where the only copy is uncommitted worktree state.
- **The CI workflow is the gate, by name.** Each push may trigger several
  workflows; `gh run list -L 1` returns whichever sorts first — often a fast
  auxiliary one showing green while the real CI still runs. This has bitten: an
  auxiliary workflow's green mistaken for CI green, causing a premature finalize.
  Key the gate on the workflow *named* CI, not on "the latest run." (Hydra's main
  CI takes ~3h15m end-to-end — a single Haskell job gates 8 language jobs — so
  Hydra does not flag a run "stuck" before ~3.5h; your project's timing differs.)

### On why review is non-negotiable
- The worst defects are *invisible to every test suite by construction*: a
  `.gitignore` pattern silently untracked a module family's generated JSON (on
  disk everywhere, absent from commits — only a fresh clone would fail); a
  per-package digest cache-hit read only one package's digest, so a *different*
  package's test change silently skipped regeneration. Neither is catchable by
  "did the tests pass"; both were caught by a coordinator diffing commit contents
  against the working tree. **Independent review is the safety net for the class
  of bug testing structurally cannot see.**
- **A good agent pushes back with evidence, and the coordinator must let it.**
  An agent's counter-evidence overturning the coordinator's wrong hypothesis,
  ending at the true root cause, is the system working, not insubordination.

### On build-system specifics that bite build-affecting work (issue agents)
> *This section is Hydra-specific — it is retained as a concrete illustration of
> the class of hazard a build-affecting change faces. Your project has its own
> equivalent gotchas; the transferable lesson is "a partial-target green is not a
> full green," not the specific Hydra facts.*
- **"Triad green" (haskell/java/python) is NOT sufficient for anything that
  generates into all hosts.** The flat-namespace Lisps (Common Lisp, Emacs Lisp,
  Scheme) need generated files AND hand-maintained loader-list entries the triad
  never exercises; a triad-only handoff for a host-generating module has reddened
  `main`. Require full-9-host validation for host-generating modules.
- **A new `hydra.lib` module must be registered in ~7 scattered places** (Haskell
  driver libSubs, per-host bootstraps, Java coder alias, each host's
  `Libraries.*`, the two Common-Lisp load lists, the Emacs loader lists). Miss
  one and it compiles but fails at that host's test runtime only.
- **The published-host seam:** a newly-generated kernel module/dependency is
  invisible to drivers running in *published* mode (they consume the last
  published artifact, which predates it) until a release ships — hence
  `hostOverrides: local` / `--local-host` for the dev cycle.
