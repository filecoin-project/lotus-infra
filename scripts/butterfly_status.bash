#!/usr/bin/env bash
#
# Read-only status of every Lotus node on the Butterfly network, in one command.
# Use it after a reset (did every node start on the same genesis?) and around an
# upgrade epoch (did every node migrate, and to the same state?).
#
# For each host it prints the Lotus version, genesis CID, network version, chain
# head, whether lotus-miner is running, and the last migration lines from the
# daemon log. It then says whether all nodes agree on genesis and on the latest
# migration's resulting state root.
#
# Usage:
#   scripts/butterfly_status.bash [host...]
#
# Hosts default to every host that runs a Lotus daemon. Pass short names
# (preminer-0) or full names. Needs SSH as ubuntu to the hosts (your key in
# ssh_keys_access) and jq locally. Changes nothing.
#
# Env overrides:
#   BUTTERFLY_DOMAIN  (butterfly.fildev.network)
#   SSH_OPTS          extra ssh options, e.g. "-o UserKnownHostsFile=/tmp/kh -o StrictHostKeyChecking=accept-new"
#                     after the hosts are recreated and have new host keys
#
# Where things are on each host: the daemon logs JSON to /var/log/lotus.log
# (GOLOG_FILE in the lotus-daemon unit, not the journal), miners to
# /var/log/lotus-miner.log, the faucet to /var/log/lotus-fountain.log. Lotus runs
# as the fc user with LOTUS_PATH=/var/lib/lotus.

set -euo pipefail

BUTTERFLY_DOMAIN="${BUTTERFLY_DOMAIN:-butterfly.fildev.network}"
SSH_OPTS="${SSH_OPTS:-}"
DEFAULT_HOSTS=(preminer-0 preminer-1 preminer-2 bootstrap-0 bootstrap-1 toolshed-0 scratch-0)

command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }

hosts=("$@")
[ "${#hosts[@]}" -gt 0 ] || hosts=("${DEFAULT_HOSTS[@]}")

# Runs on each host. Prints key=value lines, then the matching migration log
# lines as raw JSON after a MIGRATIONS marker.
read -r -d '' REMOTE <<'EOF' || true
export GOLOG_LOG_LEVEL=error
L() { sudo -u fc env LOTUS_PATH=/var/lib/lotus lotus "$@" 2>/dev/null; }
echo "version=$(L version | awk '/Daemon:/{print $2}' | sed 's/+api.*//')"
echo "genesis=$(L chain list --height 0 --count 1 | grep -oE 'bafy2[a-z2-7]+' | head -1)"
echo "nv=$(L state network-version | awk '{print $NF}')"
echo "head=$(L chain head --height)"
echo "miner=$(systemctl is-active lotus-miner 2>/dev/null || true)"
echo MIGRATIONS
sudo grep -hE '"(COMPLETED|FAILED)[^"]*migration' /var/log/lotus.log 2>/dev/null | tail -n 3
EOF

fqdn() { case "$1" in *.*) echo "$1" ;; *) echo "$1.${BUTTERFLY_DOMAIN}" ;; esac; }

printf '%-12s %-36s %-4s %-8s %-10s %s\n' HOST VERSION NV HEAD MINER GENESIS
declare -a geneses=() migrated_to=() failed_on=()
migration_lines=""
for h in "${hosts[@]}"; do
  host=$(fqdn "$h")
  # shellcheck disable=SC2086
  if ! out=$(ssh -o BatchMode=yes -o ConnectTimeout=10 $SSH_OPTS "ubuntu@${host}" "bash -s" <<<"$REMOTE" 2>/dev/null); then
    printf '%-12s %s\n' "${h%%.*}" "UNREACHABLE"
    continue
  fi
  kv=$(sed '/^MIGRATIONS$/,$d' <<<"$out")
  get() { awk -F= -v k="$1" '$1==k{sub(/^[^=]*=/,""); print; exit}' <<<"$kv"; }
  genesis=$(get genesis)
  printf '%-12s %-36s %-4s %-8s %-10s %s\n' "${h%%.*}" "$(get version)" "$(get nv)" "$(get head)" "$(get miner)" "$genesis"
  [ -n "$genesis" ] && geneses+=("$genesis")
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    j=$(grep -oE '\{.*\}' <<<"$line" || true)
    [ -n "$j" ] || continue
    migration_lines+=$(jq -r --arg h "${h%%.*}" '"\($h)\t\(.ts)\t\(.msg)\theight=\(.height // "?")\tto=\(.to // "-")\tduration=\(.duration // "-")s"' <<<"$j" 2>/dev/null || true)$'\n'
    msg=$(jq -r '.msg // empty' <<<"$j" 2>/dev/null || true)
    case "$msg" in
      "COMPLETED migration")
        to=$(jq -r '.to // empty' <<<"$j" 2>/dev/null || true)
        [ -n "$to" ] && migrated_to+=("${h%%.*} $to") ;;
      FAILED*) failed_on+=("${h%%.*}") ;;
    esac
  done < <(sed -n '/^MIGRATIONS$/,$p' <<<"$out" | tail -n +2)
done

echo
if [ "${#geneses[@]}" -gt 0 ] && [ "$(printf '%s\n' "${geneses[@]}" | sort -u | wc -l)" -eq 1 ]; then
  echo "genesis: all ${#geneses[@]} reachable nodes agree"
else
  echo "genesis: MISMATCH or none read"
fi

if [ -n "$migration_lines" ]; then
  echo
  echo "migration log lines (latest 3 per host):"
  printf '%s' "$migration_lines" | column -t -s $'\t'
  # Each host's most recent completed migration (not pre-migration) should end at
  # the same state root. ${arr[@]+...} keeps empty arrays safe under set -u on bash 3.2.
  if [ "${#migrated_to[@]}" -eq 0 ]; then
    echo "latest migration: none completed yet"
  else
    latest=$(printf '%s\n' ${migrated_to[@]+"${migrated_to[@]}"} | awk '{last[$1]=$2} END{for (h in last) print last[h]}' | sort -u)
    if [ "$(wc -l <<<"$latest")" -eq 1 ]; then
      echo "latest migration: all hosts with one reached $latest"
    else
      echo "latest migration: hosts DISAGREE on the resulting state root"
    fi
  fi
  if [ "${#failed_on[@]}" -gt 0 ]; then
    echo "FAILED migration lines on: $(printf '%s\n' ${failed_on[@]+"${failed_on[@]}"} | sort -u | tr '\n' ' ')"
  fi
else
  echo "migration log lines: none (no upgrade has run since the daemons started)"
fi
