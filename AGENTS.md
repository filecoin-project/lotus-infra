# Agent instructions for lotus-infra

This repo holds the infrastructure for Filecoin devnets run by FilOz, mainly the Butterfly network: Terraform for the hosts, Ansible for Lotus, and GitHub workflows that reset or upgrade the network.

- [Reset_Butterfly_Network.md](Reset_Butterfly_Network.md) is the runbook for creating hosts, resetting Butterfly, committing its genesis to Lotus, manual testing and teardown.
- [Butterfly_Upgrade_Testing_Partner.md](Butterfly_Upgrade_Testing_Partner.md) describes how to help a maintainer run Butterfly testing for a network upgrade: planning, approvals, scheduling the upgrade, checks, PRs, the upgrade's project board, Forest hand-off and reporting. Read it before doing any Butterfly work.
- Never print, paste or commit Butterfly key material. The reset keeps keys out of its public log; to find a running network's keys or debug a failed key task, follow "Secrets, and debugging a reset without them in the log" in [Reset_Butterfly_Network.md](Reset_Butterfly_Network.md).
- Anything that changes shared infrastructure or is visible to others (Terraform apply or destroy, workflow dispatches, changes on the Butterfly hosts, pushes, PRs, comments, project boards, messages) needs the maintainer's go-ahead for that specific step.
