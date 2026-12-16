# Being a good partner in Butterfly network upgrade testing

This guide is for agents (and people new to the process) helping a maintainer run Butterfly testing for a Filecoin network upgrade (nvXX). [Reset_Butterfly_Network.md](Reset_Butterfly_Network.md) is the runbook for the mechanics: creating hosts, resetting, committing the genesis, manual testing, teardown. This guide covers how to work alongside the maintainer while doing it: what to check, what to ask, what to record, and where things go wrong.

## The job

Butterfly is a FilOz-run devnet that gets reset for each network upgrade so Lotus, Forest and other implementers can watch the upgrade's migration run on a real multi-node network before calibration. A typical cycle is:

1. Recreate the hosts (they are torn down between upgrades).
2. Set a Butterfly upgrade height on the Lotus branch under test.
3. Reset Butterfly from that branch, usually with a pinned genesis time.
4. Commit the new genesis to Lotus so others can join.
5. Hand Forest the network's parameters so it can join before the upgrade.
6. Set up pre-upgrade fixtures, watch the upgrade epoch, run the post-upgrade checks.
7. Tear the hosts down when the upgrade's testing is finished.

The maintainer owns the outcome and every action taken in their name. The agent does the reading, checking, drafting, local verification and watching, and carries out outward-facing steps only once the maintainer has approved that specific step.

## Ground rules

- **Ask before anything that leaves the machine or changes shared state.** That includes `terraform apply` and `destroy`, dispatching GitHub workflows, pushing branches, opening, editing or commenting on PRs and issues, editing project boards, changing config or restarting services on the Butterfly hosts, and Slack messages. Ask per step; approval for one step does not cover the next. Read-only work (`terraform plan`, `aws ... describe-*`, `gh ... view`, SSH commands that only read) needs no approval.
- **Never run `terraform destroy` without the maintainer confirming that exact command.**
- **Draft messages, don't send them.** Announcements in #fil-implementers, comments that mention people, and hand-offs to Forest are shown to the maintainer as final text first.
- **The upgrade's tracking doc belongs to the maintainer** (or to the session coordinating the upgrade). Read it; propose rows and text for it; don't edit it unless asked. Google Docs are read and edited with the `gog` CLI.
- **Report outcomes as they are.** A failed run, a crash-looping service or a step you skipped goes in the report and the run log, with the error text.

## Before touching anything: open a tracking issue and write a plan

At the start of an upgrade's Butterfly work, open a lotus-infra issue for its Butterfly runs, modeled on the previous upgrade's (nv29: [#1654](https://github.com/filecoin-project/lotus-infra/issues/1654), nv30: [#1664](https://github.com/filecoin-project/lotus-infra/issues/1664)): runs, key numbers, and a checklist with owners. Add it to the upgrade's project board and link it from the previous upgrade's issue, the tracking doc and the implementers call notes, so people outside the doc can follow along. Keep it updated at each milestone.

Then write a short plan the maintainer can annotate. It should contain:

1. **Preconditions, each checked with evidence** (a command and its output, or a link):
   - AWS access to the FilOz account ([filoz-main](https://github.com/FilOzone/infra/blob/main/docs/AWS_ACCOUNTS.md#filoz-main-941641221830)). `aws login` sessions expire, and Terraform's AWS provider cannot read them directly; export temporary credentials first with `eval "$(aws configure export-credentials --profile <profile> --format env)"`.
   - Host state: `terraform plan` in `terraform/testnets/deployments/butterfly_network`. After a clean teardown it shows 16 to add (8 instances, 8 A records). Anything else to change or destroy is a reason to stop and ask.
   - The Lotus branch: what it contains, how far it is behind `master`, and the Butterfly constants in `build/buildconstants/params_butterfly.go` (`GenesisNetworkVersion`, earlier upgrade heights, the new upgrade height). The new height is usually still unscheduled and needs a commit.
   - The genesis shape. What network version genesis starts at decides which actors and state exist (for example, whether reward contracts or a stream weight actor exist), and so which FIP behaviours can be tested at all. Spell out what is and isn't testable and let the maintainer choose.
   - The actors bundle version embedded for butterflynet (`build/builtin_actors_gen.go`).
   - Forest's readiness: its tracking issue's Butterflynet item, its actors PR, and its hard-coded butterflynet config (genesis CID and URLs, genesis network version, upgrade heights), which needs a Forest PR after every reset.
   - The reset workflow's runner and credentials, if they changed since the last reset.
   - The test plan in the tracking doc: the bare minimum list and the per-FIP rows, which are often still placeholders.
2. **Numbered execution steps**, each with the exact command or workflow inputs, expected duration, how to verify it, rollback if any, and a marker for steps that change shared infrastructure.
3. **Post-reset checks and what gets reported.**
4. **Decisions for the maintainer, batched.** Give a recommendation for each.

Ask the maintainer whether to start with a short proof run: a reset with a small upgrade height (for example 60 epochs after a pinned genesis) that only the maintainer's team uses, to prove the hosts, workflow, genesis and migration before Forest and others depend on the network. Then reset again for the real run.

## Scheduling the upgrade

Pick the wall-clock upgrade time first, then back-calculate. The reset workflow's `genesis_timestamp` input pins genesis, so `height = (upgrade time - genesis time) / 30 s` regardless of when the reset runs, as long as the reset finishes before the pinned genesis. Choose times by working back from what has to happen before the upgrade:

- The reset itself: about 45 minutes on hosts that were reset before, more on fresh hosts because of the proof parameter download.
- Committing the genesis to Lotus and Forest building and syncing with the new values.
- Pre-upgrade fixtures, including sectors becoming Active, which needs a WindowPoSt and can take up to a day after ProveCommit.
- Who will be awake to watch the upgrade, on the Lotus and Forest sides.

## Running it

- **Pin what you deploy.** Give the reset workflow a commit SHA, not a branch name, so a later push cannot change what is running, and record the SHA.
- **Check connectivity before the long run.** "Test access to all machines" takes a few minutes and catches SSH or runner problems before a reset that takes much longer.
- **Recreated hosts have new SSH host keys.** Use a separate `UserKnownHostsFile` for your checks rather than editing the maintainer's `~/.ssh/known_hosts`, and tell the maintainer they will see the host key warning.
- **Lotus commands on the hosts** need the daemon's repo and token: `sudo env LOTUS_PATH=/var/lib/lotus lotus ...`. toolshed-1 and scratch-0 have no daemon unless someone sets one up.
- **Check every service, not just the chain.** After a reset, confirm on each host that the daemon is up on the expected genesis and network version, and also that the miners, the faucet (`lotus-fountain`) and their helper units are active. New Lotus releases add config validation that the ansible templates may not satisfy yet; a crash-looping daemon on one host does not fail the workflow.
- **Check the genesis on a node outside AWS.** The `butterfly` node on the ida dev box (`lotusctl butterfly`) is rebuilt from the commit carrying each new genesis and synced from an empty repo, which is the runbook's genesis check; it then follows the upgrade from outside the Butterfly hosts. Build Lotus there rather than on the maintainer's laptop, which may not have the memory.
- **Keep a run log** in the plan file: timestamped, one line per event, with links to runs, PRs and commits, and the evidence for each claim.

## Pull requests

- Lotus PRs for Butterfly target the upgrade's feature branch (for example `feat/nvXX`), not `master`, unless the maintainer says otherwise.
- The Butterfly height PR exists so the reset can deploy from its head commit; it usually doesn't need to merge until the final values are known. Keep it a draft with a `[DWIP]` title prefix until the final height and genesis are in, then mark it ready for review.
- lotus-infra fixes found during a reset (templates, playbooks, the runbook) go in small PRs to `main`, with the run that exposed the problem linked in the description.
- When requesting reviewers, use the exact GitHub login; a similar-looking login can be a different account without access.

## Track everything on the upgrade's project board

Every issue and PR created or used for the upgrade's Butterfly testing goes on the upgrade's GitHub project board (for nv30, the [nv30 Track Board](https://github.com/orgs/filecoin-project/projects/144)). That includes our own Lotus and lotus-infra PRs, and the issues and PRs other teams use for it, such as Forest's Butterflynet testing issue and actors PR.

- Add items as soon as they exist, not at the end.
- **Check first whether the item is already on the board.** `gh project item-add` returns the existing item when it is already there, and setting fields on it overwrites what its owner chose. Only set Status and the other fields on items you just added.
- Set Status to match reality, and the board's grouping field (for example Project = Logistics for Butterfly work) the way other items of the same kind are set.
- Leave work that isn't part of the upgrade off the board, even when it is Butterfly-related.

## Working with Forest

Forest joins Butterfly through hard-coded network parameters, so after each reset give Forest's owner, as one message: the genesis CID, a URL for the committed genesis file (the Lotus commit), the genesis network version, every upgrade height that changed, the actors bundle version, and the bootstrap address `/dnsaddr/bootstrap.butterfly.fildev.network`. The main consensus check is that Forest syncs through the upgrade and agrees with Lotus on the state root after it.

## Reporting

Report at each milestone: hosts up, reset done, genesis verified, upgrade epoch passed, bare minimum checks done. Each report says what happened, links the evidence (workflow runs, PRs, commits, command output), and lists anything that should be recorded in the tracking doc. Problems found along the way get their own line with the error text and the fix or the person who can make it.

## Teardown

When the upgrade's Butterfly testing is finished, tear down with the runbook's targeted `terraform destroy`, after the maintainer confirms the exact command, and record the teardown in the tracking doc so the next upgrade knows to recreate the hosts.
