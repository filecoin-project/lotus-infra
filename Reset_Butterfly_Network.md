# Reset Butterfly Network

## Summary

This runbook is intended for maintainers of the Lotus-Infra repo and provides instructions on how to reset the Butterfly network infrastructure. It assumes that properly configured branches or tags have been made with the correct network parameters in Lotus. This runbook does not cover how to configure the Butterfly network.

## General Information

- A list of hosts for the Butterfly network infrastructure and their roles can be found [here](https://github.com/filecoin-project/lotus-infra/blob/main/ansible/inventories/butterfly.fildev.network/hosts.yml).
- The instances running the Butterfly network infrastructure are in the FilOz AWS account (us-east-1). FilOz members can get credentials to log in and confirm that these are running in their 1Password account.
- The hosts are normally torn down after an upgrade's Butterfly testing is complete to save cost (see [Tearing down the Butterfly network](#tearing-down-the-butterfly-network)). Do not assume they exist; check first (see below).
- A reset on hosts that have been provisioned before takes roughly 45 minutes of workflow time, most of it building Lotus.
- A reset on freshly created hosts takes closer to two hours. Each preminer downloads about 24 GB of proof parameters for 512MiB sectors (the SnapDeals `empty-sector-update` file alone is 21.7 GB). Where they come from is decided by [go-paramfetch](https://github.com/filecoin-project/go-paramfetch), which Lotus uses for `fetch-params`; the inventory's `lotus_ipfs_gateway` variable overrides its default. The parameters live in `/var/tmp/filecoin-proof-parameters` on each host and are lost when the hosts are destroyed, so this cost is paid once per teardown. The workflow job timeout is set with this in mind; a reset on fresh hosts used to be killed at the previous 60 minute limit before the download finished.
- Only preminers (the `lotus_miner` inventory group) get these params from ansible during a reset. If you stand up a miner anywhere else (for example for [manual upgrade testing](#manual-upgrade-testing) on scratch-0 or toolshed-1), copy the missing files from a preminer that already has them rather than re-downloading from the public gateway. It is a same-region, same-VPC transfer (150 to 250 MB/s between preminer-0 and scratch-0), while the gateway is slow enough that it drove the 180-minute `timeout-minutes` in `.github/workflows/lotus-ansible-reset.yaml`. `scripts/butterfly_manual_testing.bash fetch-params` does this: it adds a temporary key to the preminer that only allows read-only rsync of the params directory from the miner host, copies whatever is missing, and removes the key. It falls back to the public gateway if the preminer is unreachable.

## Prerequisites

### Confirm the hosts exist, and recreate them if not

The EC2 hosts are managed by terraform in `terraform/testnets/deployments/butterfly_network`. If the hosts were destroyed after the previous upgrade, the reset workflow fails with every host `UNREACHABLE` (SSH connection timed out) and DNS still points at the old IPs.

To check, and to recreate them if needed:

```bash
cd terraform/testnets/deployments/butterfly_network
# Use the terraform version in .tool-versions (asdf, or install it directly).
# Use AWS credentials for the FilOz account (e.g. AWS_PROFILE=filoz).
terraform init
terraform plan     # "0 to add" means the hosts exist; "8 to add" means they need creating
terraform apply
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

### Secrets, and debugging a reset without them in the log

The reset generates new keys every time: each host's libp2p key and API JWT secret and token, the preminers' BLS wallets, and the faucet and pcr wallets. The reset workflow's log is public, so neither the reset script nor the Ansible tasks that handle these keys print them: tracing is off while `ansible/setup_fildev_network.bash` generates keys, and those tasks run with `no_log`. When one of them fails, Ansible shows only "the output has been hidden due to the fact that 'no_log: true' was specified".

Where to find the secrets of the running network:

- **In the reset's `reset-artifacts` artifact:** `lotus-infra.tar` holds every generated `*.vault.yml` file (under `ansible/inventories/butterfly.fildev.network/host_vars/` and `group_vars/`), encrypted with Ansible Vault. Decrypt one with `ansible-vault view <file> --vault-password-file <file holding the password>`. The password is in 1Password (Eng Infra vault, item "lotus-infra ansible vault"); the workflows get the same value from the repo's [`ANSIBLE_VAULT_PASSWORD`](https://github.com/filecoin-project/lotus-infra/settings/secrets/actions) Actions secret, which can't be read back, so change both together. The artifact is uploaded only when a real (not dry-run) reset succeeds, and it expires after the repo's artifact retention period. A failed reset uploads nothing, and the keys it generated existed only on its runner and on the hosts it reached; an earlier run's artifact holds different keys.
- **On the hosts** (SSH as `ubuntu`, see [SSH access for yourself](#ssh-access-for-yourself)): each daemon's keystore is `/var/lib/lotus/keystore` and its API token `/var/lib/lotus/token`, owned by the `fc` user; the miners' repos are under `/var/lib/lotus-miner`. With the daemon running, `sudo env LOTUS_PATH=/var/lib/lotus lotus wallet list` and `lotus net id` show what was imported, and `lotus wallet export <address>` prints a wallet's key.

To debug a failed key task, note the host and task from the log and SSH to the host. Provisioning stops the daemon before importing keys, so after a failed reset start with the files: list `/var/lib/lotus/keystore` and check owners and permissions, then use the daemon commands above only if it is running.

- **Wallet or libp2p key** ("Ensure wallet imported", "Ensure peerkey exists"): with the daemon stopped (the importer needs the repo lock), re-run the import by hand with the key from the decrypted vault file, `sudo -u fc env LOTUS_PATH=/var/lib/lotus lotus-shed keyinfo import < key.keyinfo`, which prints its own error.
- **JWT** ("Ensure jwt exists", "Ensure token exists"): `keyinfo import` does not handle JWT keys. Repeat what `ansible/roles/lotus_fullnode/tasks/import_jwt.yml` does: decode the vault's `lotus_jwt_keyinfo` with `lotus-shed base16 -decode` into `/var/lib/lotus/keystore/<lotus_jwt_keyname>`, write the matching `lotus_jwt_token` to `/var/lib/lotus/token`, both owned by `fc` with mode `0600`.

Do this privately on a trusted machine or the host, with tracing off. Never paste key material into an issue, PR, or a workflow log.

## Solstice (nv29 and later): deploy the contracts after the reset

The nv29 (Solstice, FIP-0118) migration wires two contracts into the reward actor at addresses baked into Lotus' `params_butterfly.go`. They do not survive a reset, and the migration fails at `UpgradeSolsticeHeight` if they are missing. Lotus cannot yet bootstrap Solstice at genesis: a network whose genesis network version is 29 or later comes up with a reward actor that has no SWA and no contracts, and no upgrade runs to fix that. So until that changes, butterfly genesis stays at nv28 with Solstice scheduled a few dozen epochs in, even when the branch under test targets a later upgrade. After every such reset, and before the Solstice epoch, run:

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

3. Replace `build/genesis/butterflynet.car.zst` in Lotus with the new file, then prove it before committing: build Lotus for butterflynet (`make butterflynet`, or `go build -tags=butterflynet`), start it on a fresh repo with no `--genesis` flag (`LOTUS_PATH=$(mktemp -d) ./lotus daemon`), and confirm the log reports the same genesis CID as `car root` and that the node syncs past the upgrade epoch. Then open a PR against `master` (and against any release branch that will be built for butterflynet), together with the matching `UpgradeXxHeight` in `build/buildconstants/params_butterfly.go`.

👉 Example: [lotus#12966](https://github.com/filecoin-project/lotus/pull/12966) (March 2025) replaced `butterflynet.car.zst` and adjusted `params_butterfly.go` in the same PR. The older [lotus#12266](https://github.com/filecoin-project/lotus/pull/12266) predates zstd compression and dnsaddr, so its file list is no longer what to copy.

## Manual upgrade testing

After a reset, each upgrade's tracking doc has a "Generic Butterfly manual testing items" table (miner setup, sector pledge/terminate/extend/batch, actor withdraw/control-address changes) that's meant to be re-run every time, independent of what the specific upgrade changes. `scripts/butterfly_manual_testing.bash` automates that table against a throwaway miner and prints doc-ready command/output blocks for each item; see the comment at the top of the script for the subcommands.

Run the test miner on scratch-0 or toolshed-1, never on a preminer. The preminers hold the network's mining power and are producing blocks and WindowPoSts, so sealing load there can hurt chain liveness, and a disposable miner shouldn't share a preminer's repo or disk. The spare hosts can be shared with other testing too, so the script's subcommands that change a miner or send funds require `MINER_ADDR` and refuse to act on any other miner.

Mind the host size. scratch-0 and toolshed-1 are `m5a.large` (2 vCPU, 8GB RAM), much smaller than the preminers (`m5a.4xlarge`, 16 vCPU, 61GB). Sealing 512MiB sectors there is slow (expect a few hours for ten sectors) but works, with one catch: Lotus's default Commit2 resource requirement for 512MiB sectors is 11GB of physical RAM, and when it doesn't fit, Commit2 never gets scheduled and the sector sits in `Committing` with no error. The script's `ensure-running` step works around this by lowering `C2_512M_BASE_MIN_MEMORY`. If you run the miner some other way, on a smaller host, or with a different sector size, set the equivalent override yourself, and before assuming a stuck sector is just slow, check `lotus-miner sealing jobs` for a task with no worker running it and grep `/tmp/lotus-miner.log` for `not enough physical memory`.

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

Target the instances and their per-host A records only. Removing the A records too means the hostnames stop resolving to released IPs that AWS may hand to someone else. Destroying all of `module.butterflynet` would also remove the Butterfly DNS zone and security groups. This leaves the VPC, DNS zone, S3 bucket, and IAM roles in place for the next reset. If the hosts were terminated some other way, run `terraform plan` and let the next `terraform apply` reconcile the state. Record the teardown in the network upgrade tracking doc so the next upgrade knows to recreate the hosts.
