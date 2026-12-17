#!/usr/bin/env bash
#
# Sends tFIL on the Butterfly network from the faucet wallet to an address, and
# waits for the message to land. For testers and agents with SSH access to the
# hosts; it doesn't use the web faucet.
#
# Usage:
#   scripts/butterfly_fund.bash <address> <amount-tfil>
#
# Needs SSH as ubuntu to the faucet host (your key in ssh_keys_access). The
# faucet wallet is whatever the lotus-fountain service sends from.
#
# Env overrides:
#   FAUCET_HOST  (toolshed-0.butterfly.fildev.network)
#   FAUCET_ADDR  (the --from of the lotus-fountain service on FAUCET_HOST)
#   SSH_OPTS     extra ssh options, e.g. "-o UserKnownHostsFile=/tmp/kh -o StrictHostKeyChecking=accept-new"

set -euo pipefail

FAUCET_HOST="${FAUCET_HOST:-toolshed-0.butterfly.fildev.network}"
FAUCET_ADDR="${FAUCET_ADDR:-}"
SSH_OPTS="${SSH_OPTS:-}"

[ "$#" -eq 2 ] || { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
to="$1" amount="$2"
is_addr() { [[ "$1" =~ ^[tf][0-4][a-z0-9]+$ ]]; }
is_addr "$to" || { echo "not a Filecoin address: $to" >&2; exit 2; }
[[ "$amount" =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "amount must be a number of tFIL: $amount" >&2; exit 2; }

on_faucet() {
  # shellcheck disable=SC2029,SC2086
  ssh -o BatchMode=yes -o ConnectTimeout=10 $SSH_OPTS "ubuntu@${FAUCET_HOST}" "$@"
}
# Quotes each argument for the remote shell, so no value can add words to the command.
faucet_lotus() { on_faucet "sudo -u fc env LOTUS_PATH=/var/lib/lotus GOLOG_LOG_LEVEL=error lotus $(printf '%q ' "$@")"; }

from="$FAUCET_ADDR"
if [ -z "$from" ]; then
  from=$(on_faucet "systemctl show -p ExecStart --value lotus-fountain" | grep -oE -- '--from [^ ;]+' | awk '{print $2}' | tr -d '"' || true)
  [ -n "$from" ] || { echo "could not read lotus-fountain's --from on ${FAUCET_HOST}; set FAUCET_ADDR" >&2; exit 1; }
fi
is_addr "$from" || { echo "not a Filecoin address for the source wallet: $from" >&2; exit 2; }

echo "sending ${amount} tFIL from ${from} to ${to}" >&2
out=$(faucet_lotus send --from "$from" "$to" "$amount")
cid=$(grep -oE 'bafy2[a-z2-7]{20,}' <<<"$out" | tail -n1 || true)
[ -n "$cid" ] || { printf 'no message CID in output:\n%s\n' "$out" >&2; exit 1; }
# wait-msg exits 0 even when the message failed on chain, so check the receipt.
receipt=$(faucet_lotus state wait-msg --timeout 5m "$cid")
exit_code=$(awk -F': *' '/^Exit Code:/{print $2; exit}' <<<"$receipt")
if [ "$exit_code" != "0" ]; then
  printf 'message %s landed but failed (exit code %s):\n%s\n' "$cid" "${exit_code:-unknown}" "$receipt" >&2
  exit 1
fi
echo "landed: $cid" >&2
echo "balance of ${to}: $(faucet_lotus wallet balance "$to")" >&2
echo "$cid"
