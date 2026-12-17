# Reset Butterfly Network

## Summary

This runbook is intended for maintainers of the Lotus-Infra repo and provides instructions on how to reset the Butterfly network infrastructure. It assumes that properly configured branches or tags have been made with the correct network parameters in Lotus. This runbook does not cover how to configure the Butterfly network.

## General Information

- The hosts and their roles (all `<host>.butterfly.fildev.network`; the inventory is [`hosts.yml`](https://github.com/filecoin-project/lotus-infra/blob/main/ansible/inventories/butterfly.fildev.network/hosts.yml), sizes are in the Terraform deployment):

  | Host | Size | Role | Use for testing? |
  |---|---|---|---|
  | preminer-0, preminer-1, preminer-2 | m5a.4xlarge (16 vCPU, 64 GiB) | Genesis miners t01000 to t01002, each with a daemon; they hold all of the network's mining power | No |
  | bootstrap-0, bootstrap-1 | m5a.large (2 vCPU, 8 GiB) | Bootstrap peers behind `/dnsaddr/bootstrap.butterfly.fildev.network` | No |
  | toolshed-0 | m5a.large | Faucet (`lotus-fountain`) and the public RPC at `https://faucet.butterfly.fildev.network/rpc/v1` | No (use its RPC instead) |
  | scratch-0 | m5a.large | Spare host with a Lotus daemon; the default for test miners | Yes |
  | toolshed-1 | m5a.large | Spare host, nothing installed by ansible | Yes |
- The instances running the Butterfly network infrastructure are in the FilOz AWS account [filoz-main (941641221830)](https://github.com/FilOzone/infra/blob/main/docs/AWS_ACCOUNTS.md#filoz-main-941641221830), region us-east-1. That page (private to FilOz) covers how to get access; you sign in as your own IAM user with `aws login --profile <your filoz-main profile>`.
- Each upgrade's Butterfly runs are tracked in a lotus-infra issue (nv29: [#1654](https://github.com/filecoin-project/lotus-infra/issues/1654), nv30: [#1664](https://github.com/filecoin-project/lotus-infra/issues/1664)) with the current genesis, heights, Lotus commit and a checklist with owners. If you are taking over a run in progress, start there.
- The hosts are normally torn down after an upgrade's Butterfly testing is complete to save cost (see [Tearing down the Butterfly network](#tearing-down-the-butterfly-network)). Do not assume they exist; check first (see below).
- A reset on hosts that have been provisioned before takes about 30 minutes of workflow time, most of it building Lotus (29 minutes for nv30 run B, 2026-12-16).
- A reset on freshly created hosts takes longer, from about 40 minutes (nv30 run A, 2026-12-14) to two hours when the parameter download is slow. Each preminer downloads about 24 GB of proof parameters for 512MiB sectors (the SnapDeals `empty-sector-update` file alone is 21.7 GB). Where they come from is decided by [go-paramfetch](https://github.com/filecoin-project/go-paramfetch), which Lotus uses for `fetch-params`; the inventory's `lotus_ipfs_gateway` variable overrides its default. The parameters live in `/var/tmp/filecoin-proof-parameters` on each host and are lost when the hosts are destroyed, so this cost is paid once per teardown. The workflow job timeout is set with this in mind; a reset on fresh hosts used to be killed at the previous 60 minute limit before the download finished.
- Only preminers (the `lotus_miner` inventory group) get these params from ansible during a reset. If you stand up a miner anywhere else (for example for [manual upgrade testing](#manual-upgrade-testing) on scratch-0 or toolshed-1), copy the missing files from a preminer that already has them rather than re-downloading from the public gateway. It is a same-region, same-VPC transfer (150 to 250 MB/s between preminer-0 and scratch-0), while the gateway is slow enough that it drove the 180-minute `timeout-minutes` in `.github/workflows/lotus-ansible-reset.yaml`. `scripts/butterfly_manual_testing.bash fetch-params` does this: it adds a temporary key to the preminer that only allows read-only rsync of the params directory from the miner host, copies whatever is missing, and removes the key. It falls back to the public gateway if the preminer is unreachable.

## How Butterfly is built

1. **Hosts:** Terraform in [`terraform/testnets/deployments/butterfly_network`](terraform/testnets/deployments/butterfly_network) creates the EC2 instances and their DNS records in filoz-main.
2. **Reset:** the [Lotus Ansible Reset Careful](https://github.com/filecoin-project/lotus-infra/actions/workflows/lotus-ansible-reset.yaml) workflow ([`.github/actions/lotus-ansible-reset/action.yaml`](.github/actions/lotus-ansible-reset/action.yaml)) builds Lotus for butterflynet from the given ref, then runs [`ansible/setup_fildev_network.bash`](ansible/setup_fildev_network.bash). That script generates fresh keys into the inventory's `*.vault.yml` files, updates the bootstrap DNS record, runs `lotus_devnet_provision.yml` (base setup, firewall, and the Lotus roles for each host group), runs `lotus_devnet_prepare.yml` (each preminer downloads its presealed sectors from the `filoz-butterfly-network-sectors` S3 bucket), builds the genesis with `lotus-seed`, and runs `lotus_devnet_start.yml`.
3. **After the script:** the workflow sets up metrics and Promtail, reboots the hosts, and uploads the genesis and the changed files as the `reset-artifacts` artifact.
4. **On each host:** Lotus runs as systemd services under the `fc` user: `lotus-daemon` (`LOTUS_PATH=/var/lib/lotus`) everywhere, `lotus-miner` (`/var/lib/lotus-miner`) on preminers, `lotus-fountain` and nginx on toolshed-0.

### Logs and status

Lotus logs to files, not the journal: the daemon to `/var/log/lotus.log`, the miner to `/var/log/lotus-miner.log`, the faucet to `/var/log/lotus-fountain.log`, all JSON (`GOLOG_FILE` in each unit). A migration's result is the `COMPLETED migration` line in `lotus.log`, with its height, the state roots and its duration. [`scripts/butterfly_status.bash`](scripts/butterfly_status.bash) prints every node's version, genesis, network version, head and latest migration lines, and says whether they agree; [`scripts/butterfly_fund.bash`](scripts/butterfly_fund.bash) sends tFIL from the faucet wallet over SSH. Agents read logs over SSH with your access, the same way.

## Prerequisites

### Confirm the hosts exist, and recreate them if not

The EC2 hosts are managed by terraform in `terraform/testnets/deployments/butterfly_network`. If the hosts were destroyed after the previous upgrade, the reset workflow fails with every host `UNREACHABLE` (SSH connection timed out) and DNS still points at the old IPs.

To check, and to recreate them if needed:

```bash
cd terraform/testnets/deployments/butterfly_network
# Use the terraform version in .tool-versions (asdf, or install it directly).
# AWS access: sign in, then export the session as plain credentials. Terraform's AWS
# provider cannot read `aws login` sessions, so a bare AWS_PROFILE fails with
# "No valid credential sources found".
aws login --profile <your filoz-main profile>
eval "$(aws configure export-credentials --profile <your filoz-main profile> --format env)"
terraform init
terraform plan -out=butterfly.tfplan  # "0 to add" means the hosts exist; "16 to add" (8 instances, 8 A records) means they need creating
terraform apply butterfly.tfplan
```

Creating the hosts takes under a minute. DNS records under `butterfly.fildev.network` are updated by the same apply. The state lives in the `filoz-terraform-state` S3 bucket, so anyone with FilOz AWS credentials sees the same view.

`terraform plan` only tells you whether the instances exist in state, not whether they are running. An instance that was stopped from the AWS console still shows as "0 to add". So also confirm they are running and reachable:

```bash
aws ec2 describe-instances --region us-east-1 \
  --filters 'Name=tag:Name,Values=preminer-*,bootstrap-*,toolshed-*,scratch-*' \
  --query 'Reservations[].Instances[].[Tags[?Key==`Name`]|[0].Value,State.Name]' --output text

cd ansible
ansible -i inventories/butterfly.fildev.network/hosts.yml all -m ping   # needs your SSH key on the hosts
```

Start any stopped instances with `aws ec2 start-instances --instance-ids <id>`; their public IPs change on start, so run `terraform apply` afterwards to update DNS. If an instance is missing or broken, `terraform apply` replaces it.

When recreating, consider bumping the `ami` in `main.tf` to a current Ubuntu LTS image. The Lotus binaries are built inside the Lotus `Dockerfile` (currently a Debian trixie builder) and are dynamically linked against glibc, so the host needs a glibc that provides every versioned symbol the binaries reference. As of [lotus#13785](https://github.com/filecoin-project/lotus/pull/13785) the highest required symbol version is `GLIBC_2.39`, which Ubuntu 24.04 satisfies; Ubuntu 20.04 (glibc 2.31) does not. To check a freshly built binary: `objdump -T lotus | grep -o 'GLIBC_[0-9.]*' | sort -Vu | tail -1`.

### Pick a Lotus ref that builds

The workflow clones the given Lotus ref and builds it with the Lotus `Dockerfile` using `GOFLAGS=-tags=butterflynet`. If the ref is behind `master`, it may fail to build for reasons unrelated to the network (for example, a Docker base image whose apt repositories have gone end-of-life). Rebase or merge `master` into the branch first if the build step fails with apt or Docker errors.

For a network upgrade, the branch also needs the Butterfly upgrade height set to a positive epoch, otherwise the network never upgrades. Upgrade heights are compile-time constants in `build/buildconstants/params_butterfly.go`; there is no environment override.

### SSH access for yourself

The reset (and the `update_ssh_keys.yml` playbook) installs the public keys listed under `ssh_keys_access` in the inventory `hosts.yml`. To log in to the hosts yourself, add your public key as `ansible/roles/ssh_keys/files/public-keys/<your-github-handle>` and add the handle to `ssh_keys_access`. Log in as `ubuntu`.

The list is applied exclusively: each reset rewrites `authorized_keys` on every host from the lotus-infra ref the workflow runs (normally `main`) and drops any key not in it. So merge an access change to `main` before the next reset. To give someone access on the running network without a reset, run `update_ssh_keys.yml` from the merged branch, or append their key to `~ubuntu/.ssh/authorized_keys` on the hosts they need (lost at the next reset).

Hosts recreated with terraform come back with new SSH host keys, so expect a host key warning; remove the old entries with `ssh-keygen -R <host>.butterfly.fildev.network`.

## Resetting the Butterfly network

The workflow is [Lotus Ansible Reset Careful](https://github.com/filecoin-project/lotus-infra/actions/workflows/lotus-ansible-reset.yaml). Its inputs are:

- **Use workflow from**: the lotus-infra branch to run. Use `main` unless you have infra changes on a branch (for example, a new AMI or SSH key) that the reset needs.
- **Network**: `butterflynet`.
- **Lotus git ref**: the Lotus branch, tag, or commit to deploy.
- **Dry-run changes**: runs ansible in check mode. See the note below before relying on it.
- **Genesis timestamp** (optional, RFC 3339 UTC): pins the genesis time instead of "now + delay". Use it when the branch's upgrade height must land at a specific wall-clock time: height = (upgrade time - genesis time) / 30 s. A pinned time in the future just makes the network idle until then; a time in the past is caught up instantly with null rounds, but deadlines that fell in the gap leave the preminers with faults to recover, so keep the gap small.
- **Verbose ansible output**: optional.

### Dry-run Butterfly network reset

On hosts that have been provisioned before, it is recommended to do a dry run first to confirm the workflow completes end to end (Lotus build, SSH access, ansible):

1. Open the workflow, select **Run workflow**.
2. Fill in **Lotus git ref**.
3. Leave **Dry-run changes** checked and click **Run workflow**.

Note: a dry run does not work on freshly created hosts. Ansible check mode reports the `fc` group as created without creating it, so the next task fails on every host with `Group fc does not exist`. On fresh hosts, skip the dry run and go straight to the actual reset; there is nothing on the hosts to lose.

### Actual Butterfly network reset

1. Open the workflow, select **Run workflow**.
2. Fill in **Lotus git ref**.
3. Uncheck **Dry-run changes** and click **Run workflow**.

The real reset also sets up nginx for the faucet, Prometheus metrics, Promtail log forwarding, reboots the hosts, and captures the new genesis and a bundle of changed files as the `reset-artifacts` workflow artifact.

## Solstice contracts (only for branches whose butterfly genesis is nv28)

Check `GenesisNetworkVersion` and `UpgradeSolsticeHeight` in the branch's `build/buildconstants/params_butterfly.go` first:

- **Genesis at nv29 or later, Solstice at a negative height** (the case from `feat/nv30` on): skip this section. Since [lotus#13967](https://github.com/filecoin-project/lotus/pull/13967) Lotus can start a network at nv29, but its reward actor has no SWA, no SRA or SWA contracts, and a single consensus stream fixed at 100% weight, so there is no reward ramp-down like mainnet and calibration have. Anything that depends on the reward weights (for nv30, FIP-0122's fault penalty scaling) cannot be tested on such a network.
- **Genesis at nv28, Solstice at a positive height** (nv29-era branches): the nv29 (Solstice, FIP-0118) migration wires two contracts into the reward actor at addresses baked into `params_butterfly.go`. They do not survive a reset, and the migration fails at `UpgradeSolsticeHeight` if they are missing. After every such reset, and before the Solstice epoch, run:

```bash
LOTUS_SRC=<checkout of the Lotus branch you reset with> \
SOLSTICE_SRC=<checkout of filecoin-project/solstice with submodules> \
scripts/nv29_butterfly_deploy_solstice_contracts.bash
```

Prerequisites: SSH access as `ubuntu` to `toolshed-0.butterfly.fildev.network` (your key in `ssh_keys_access`), plus `forge`, `cast`, and `jq`. This is normally run from the ida `f3-devbox`, which has Foundry installed; log in with agent forwarding (`ssh -A`) so the tunnel and `remote_lotus` SSH calls the script makes from there authenticate with your own forwarded key rather than a key dropped on the devbox. The script funds the throwaway deployer from the faucet wallet, deploys through the faucet host's Eth RPC over an SSH tunnel, and refuses to run if the deployer's nonce is not 0 or fewer than 10 epochs remain before the upgrade. `CHECK_ONLY=1` runs the read-only checks first. The chain produces blocks from about epoch 2 after a reset on warm hosts, and a deploy takes about 10 epochs, so an upgrade height of 45 or more leaves comfortable room.

Expect a `FAILED pre-migration: Solstice bootstrap SWAActor ... is not on chain` error in the daemon logs at startup when the upgrade is fewer than 120 epochs away: the pre-migration fires before the contracts exist. It is harmless on butterfly; the real migration at the upgrade epoch does not depend on it.

## Backfilling changes

### Why this is needed

A Lotus binary built with `-tags=butterflynet` embeds `build/genesis/butterflynet.car.zst` (via `build/genesis.go`) and initialises its chain from it on first start. A reset creates a brand new genesis, so until the new file is committed to Lotus, anyone who builds Lotus for butterflynet gets the old genesis and ends up on a chain of their own, unable to sync with the network. Committing the genesis is what makes the reset usable by Forest, other implementers, and anyone not on the reset hosts.

The bootstrap peer list (`build/bootstrap/butterflynet.pi`) no longer needs updating. Since September 2024 it contains a single `/dnsaddr/bootstrap.butterfly.fildev.network` entry, and the reset script updates the `_dnsaddr` TXT record in Route53 with the new bootstrap peer IDs. The reset does overwrite the local `.pi` with explicit addresses (so it shows up as a changed file in the artifact); do not commit that version.

### Downloading Artifacts

1. Navigate to [Lotus Ansible Reset Careful](https://github.com/filecoin-project/lotus-infra/actions/workflows/lotus-ansible-reset.yaml) in GitHub Actions, and click into your completed workflow.

2. Download the `reset-artifacts` at the bottom of the page. It contains:
   - `genesis.car`: the new genesis, fetched from preminer-0. This is the file you need.
   - `lotus.tar`: tracked files in the Lotus checkout that the reset modified (currently just `butterflynet.pi`, which you should not commit; see above).
   - `lotus-infra.tar`: tracked files in this repo that the reset modified, if any.

### Committing Artifacts to Lotus

1. Checkout the branch that you used for deploying the Butterfly network.

2. Prepare the new `butterflynet.car.zst` from the artifact's `genesis.car`. Lotus assumes a CARv1 so be sure to not accidentally produce a CARv2 (many go-car commands default to v2). Install [go-car](https://github.com/ipld/go-car/) for the `car` command, then:
   ```bash
   car root genesis.car      # must equal `lotus chain list --height 0 --count 1` on any host
   car verify genesis.car    # must exit 0
   head -c 11 genesis.car | xxd -p          # must print 3ca265726f6f747381d82a (a CARv1 header)
   sha256sum genesis.car     # should match `sha256sum /var/lib/lotus/genesis.car` on preminer-0
   zstd -19 genesis.car -o butterflynet.car.zst
   ```
   The 16 `bafk2bz` blocks in the car are the builtin actors WASM for the genesis actors version. Lotus loads that bundle itself at startup, so they should be dropped to shrink the committed file from about 1.6 MB to about 0.5 MB: `car ls genesis.car | grep ^bafk2bz | car filter --inverse --version 1 genesis.car stripped.car` and compress `stripped.car` instead. Keep `--version 1`: without it `car filter` writes a CARv2 that Lotus won't load.

3. Replace `build/genesis/butterflynet.car.zst` in Lotus with the new file, then prove it before committing: build Lotus for butterflynet (`make butterflynet`, or `go build -tags=butterflynet`), start it on a fresh repo with no `--genesis` flag (`LOTUS_PATH=$(mktemp -d) ./lotus daemon`), and confirm the log reports the same genesis CID as `car root` and that the node syncs past the upgrade epoch. The `butterfly` node on the FilOz `ida` dev box does exactly this and is the easiest place to run the check, since a Lotus build needs more memory than most laptops spare: rebuild it from the commit with the new genesis following the "The butterfly node" section of `/usr/local/share/doc/lotus-nodes/README.md` on ida, then `lotusctl butterfly chain list --height 0 --count 1`. Then open a PR, together with the matching `UpgradeXxHeight` in `build/buildconstants/params_butterfly.go`, against the branch the network was reset from: for upgrade testing, the upgrade's feature branch (for nv30, `feat/nv30`), otherwise `master`, plus any release branch that will be built for butterflynet. The same PR can carry the height from the start, so the reset can deploy from its head commit; keep it a draft until the final height and genesis are in. Replacing the genesis breaks existing butterflynet nodes, so Lotus's AI title check expects a breaking-change title such as `feat(butterflynet)!: reset genesis and schedule nv30 at epoch 1200` ([lotus#14110](https://github.com/filecoin-project/lotus/pull/14110)).

👉 Example: [lotus#12966](https://github.com/filecoin-project/lotus/pull/12966) (March 2025) replaced `butterflynet.car.zst` and adjusted `params_butterfly.go` in the same PR. The older [lotus#12266](https://github.com/filecoin-project/lotus/pull/12266) predates zstd compression and dnsaddr, so its file list is no longer what to copy.

## Connecting to Butterfly

Share these with anyone joining a reset network (other implementers, FIP testers):

- **Public RPC (no setup):** `https://faucet.butterfly.fildev.network/rpc/v1`, served by the faucet host (toolshed-0) through nginx. It answers Lotus JSON-RPC and Eth RPC.
- **tFIL:** the faucet at https://faucet.butterfly.fildev.network.
- **Your own node:** build Lotus from the commit that carries the reset's genesis (see [Committing Artifacts to Lotus](#committing-artifacts-to-lotus)) with `make butterflynet`, and run `lotus daemon` on an empty repo. The genesis and the `/dnsaddr/bootstrap.butterfly.fildev.network` bootstrap address are compiled in, so no flags are needed. Until the genesis is committed, a butterflynet build joins the previous network instead.
- **SSH to the hosts:** see [SSH access for yourself](#ssh-access-for-yourself). Test miners go on scratch-0 or toolshed-1, never a preminer (see [Manual upgrade testing](#manual-upgrade-testing)).

Every reset is a new network: nodes, wallets, sectors and payment channels from the previous one do not carry over.

## Manual upgrade testing

After a reset, each upgrade's tracking doc has a "Generic Butterfly manual testing items" table (miner setup, sector pledge/terminate/extend/batch, actor withdraw/control-address changes) that's meant to be re-run every time, independent of what the specific upgrade changes. `scripts/butterfly_manual_testing.bash` automates that table against a throwaway miner and prints doc-ready command/output blocks for each item; see the comment at the top of the script for the subcommands.

Run the test miner on scratch-0 or toolshed-1, never on a preminer. The preminers hold the network's mining power and are producing blocks and WindowPoSts, so sealing load there can hurt chain liveness, and a disposable miner shouldn't share a preminer's repo or disk. The spare hosts can be shared with other testing too, so the script's subcommands that change a miner or send funds require `MINER_ADDR` and refuse to act on any other miner.

Mind the host size. scratch-0 and toolshed-1 are `m5a.large` (2 vCPU, 8 GiB, of which the OS sees about 7 GiB), much smaller than the preminers (`m5a.4xlarge`, 16 vCPU, 64 GiB, about 61 GiB usable). Sealing 512MiB sectors there is slow (expect a few hours for ten sectors) but works, with one catch: Lotus's default Commit2 resource requirement for 512MiB sectors is 11GB of physical RAM, and when it doesn't fit, Commit2 never gets scheduled and the sector sits in `Committing` with no error. The script's `ensure-running` step works around this by lowering `C2_512M_BASE_MIN_MEMORY`. If you run the miner some other way, on a smaller host, or with a different sector size, set the equivalent override yourself, and before assuming a stuck sector is just slow, check `lotus-miner sealing jobs` for a task with no worker running it and grep `/tmp/lotus-miner.log` for `not enough physical memory`.

## Tearing down the Butterfly network

When Butterfly testing for an upgrade is finished, destroy the hosts with terraform rather than from the AWS console, so the terraform state stays accurate:

```bash
cd terraform/testnets/deployments/butterfly_network
terraform destroy \
  -target=module.butterflynet.module.preminers.aws_instance.node \
  -target=module.butterflynet.module.preminers.aws_route53_record.node \
  -target=module.butterflynet.module.bootstrappers.aws_instance.node \
  -target=module.butterflynet.module.bootstrappers.aws_route53_record.node \
  -target=module.butterflynet.module.toolshed.aws_instance.node \
  -target=module.butterflynet.module.toolshed.aws_route53_record.node \
  -target=module.butterflynet.module.scratch.aws_instance.node \
  -target=module.butterflynet.module.scratch.aws_route53_record.node
```

Target the instances and their per-host A records only. Removing the A records too means the hostnames stop resolving to released IPs that AWS may hand to someone else. Destroying all of `module.butterflynet` would also remove the Butterfly DNS zone and security groups. This leaves the VPC, DNS zone, S3 bucket, and IAM roles in place for the next reset. If the hosts were terminated some other way, run `terraform plan` and let the next `terraform apply` reconcile the state. Then stop the `butterfly` node on ida, which has nothing left to follow: `sudo systemctl disable --now lotus-butterfly-daemon` (the next reset rebuilds and restarts it; see the on-box README). Record the teardown in the network upgrade tracking doc and the upgrade's tracking issue so the next upgrade knows to recreate the hosts.
