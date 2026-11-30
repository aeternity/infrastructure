#!/usr/bin/env bash
# Node health check, run by goss (see test/goss/local/health.yml) or by hand.
#
# usage: health_check.sh [--network=main|uat] [--network_id=ID] [--genesis_hash=HASH]
#                        [--min_height=N] [--min_sync_pct=PCT] [--min_peers=N]
#                        [--max_stale_min=N] [--version=VERSION] [HOST]
#
# Everything is read from a single /v3/status request, so the check does not depend
# on optional endpoint groups (e.g. the chain group is disabled on seed nodes).
# --max_stale_min fails when the top block height has not changed for that long;
# it needs a writable state directory (HEALTH_STATE_DIR, default /tmp).
set -o pipefail

genesis_hash_main="kh_pbtwgLrNu23k9PA6XCZnUbtsvEFeQGgavY4FS2do3QP8kcp2z"
genesis_hash_uat="kh_wUCideEB8aDtUaiHCtKcfywU6oHZW6gnyci8Mw6S1RSTCnCRu"
network_id_main=ae_mainnet
network_id_uat=ae_uat

HOST=127.0.0.1
min_height=0
min_peers=0
max_stale_min=0
network_id=""
genesis_hash=""
min_sync_pct=""
version=""

while [ $# -gt 0 ]; do
    case $1 in
        --network=*)
            network="${1#*=}"
            genesis_hash_var=genesis_hash_${network}
            network_id_var=network_id_${network}
            genesis_hash="${!genesis_hash_var:-}"
            network_id="${!network_id_var:-}"
            ;;
        --network_id=*) network_id="${1#*=}" ;;
        --genesis_hash=*) genesis_hash="${1#*=}" ;;
        --min_height=*) min_height="${1#*=}" ;;
        --min_sync_pct=*) min_sync_pct="${1#*=}" ;;
        --min_peers=*) min_peers="${1#*=}" ;;
        --max_stale_min=*) max_stale_min="${1#*=}" ;;
        --version=*) version="${1#*=}" ;;
        -*) ;; # unknown options are ignored
        *) HOST="$1" ;;
    esac
    shift
done

passed=""
failed=""

node_status=$(curl -sS -m4 "http://$HOST:3013/v3/status" 2>/dev/null)
# jq exits 0 on empty input, so emptiness is checked separately
if [ -z "$node_status" ] || ! printf '%s' "$node_status" | jq -e 'type == "object" and has("top_block_height")' >/dev/null 2>&1; then
    printf "\nFailed tests:\n- node_status\n" >&2
    exit 1
fi
passed+=" node_status"

# Evaluates a jq boolean expression against the status document.
check() {
    printf '%s' "$node_status" | jq -e "$@" >/dev/null 2>&1
}

check_fresh() {
    local state height now last_height last_time
    state="${HEALTH_STATE_DIR:-/tmp}/aeternity_health_${HOST//[^A-Za-z0-9]/_}"
    height=$(printf '%s' "$node_status" | jq -r '.top_block_height')
    now=$(date +%s)
    if [ -r "$state" ]; then
        read -r last_height last_time < "$state"
    fi
    if [ -z "${last_time:-}" ] || [ "$last_height" != "$height" ]; then
        printf '%s %s\n' "$height" "$now" > "$state" 2>/dev/null
        return 0
    fi
    [ $((now - last_time)) -le $((max_stale_min * 60)) ]
}

check --argjson m "$min_height" '.top_block_height >= $m' && passed+=" min_height" || failed+=" min_height"

if [ -n "$genesis_hash" ]; then
    check --arg v "$genesis_hash" '.genesis_key_block_hash == $v' && passed+=" genesis" || failed+=" genesis"
fi
if [ -n "$network_id" ]; then
    check --arg v "$network_id" '.network_id == $v' && passed+=" network_id" || failed+=" network_id"
fi
if [ -n "$version" ]; then
    check --arg v "$version" '.node_version == $v' && passed+=" version" || failed+=" version"
fi
if [ -n "$min_sync_pct" ]; then
    check --argjson p "$min_sync_pct" '.sync_progress >= $p' && passed+=" sync_progress" || failed+=" sync_progress"
fi
if [ "$min_peers" -gt 0 ]; then
    check --argjson p "$min_peers" '.peer_count >= $p' && passed+=" peers" || failed+=" peers"
fi
if [ "$max_stale_min" -gt 0 ]; then
    check_fresh && passed+=" fresh_height" || failed+=" fresh_height"
fi

printf "Passed tests:\n"
for pass in $passed; do
    printf "%s\n" "- $pass"
done
if [ -n "$failed" ]; then
    printf "\nFailed tests:\n" >&2
    for fail in $failed; do
        printf "%s\n" "- $fail" >&2
    done
    exit 1
fi
