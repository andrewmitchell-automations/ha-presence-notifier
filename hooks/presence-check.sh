#!/usr/bin/env bash
# ha-presence-notifier Stop hook.
#
# Reads Stop-hook JSON on stdin. Queries Home Assistant for the configured
# person entity. If the user is not in any state or zone listed in
# HA_PRESENT_STATES (default: home), blocks the Stop and injects a reason
# instructing Claude to call PushNotification before finishing.
#
# Fail-closed on every infrastructure error (network, auth, parse, missing
# config) — silent exit 0 means "no opinion, let Claude stop normally."

set -uo pipefail

log() { printf 'ha-presence-notifier: %s\n' "$1" >&2; }

input=$(cat)

stop_hook_active=$(printf '%s' "$input" | jq -r '.stop_hook_active // false' 2>/dev/null)
if [ "$stop_hook_active" = "true" ]; then
    exit 0
fi

# Read a 1Password secret reference with a hard timeout. macOS has no
# timeout(1), and a hung `op` would stall every Stop. The watchdog must not
# inherit stdout, or the caller's $(...) waits out the full sleep.
op_read_with_timeout() {
    local ref="$1" secs="$2" outf pid wpid rc
    outf=$(mktemp) || return 1
    op read "$ref" >"$outf" 2>/dev/null &
    pid=$!
    ( sleep "$secs"; kill -9 "$pid" ) >/dev/null 2>&1 &
    wpid=$!
    wait "$pid" 2>/dev/null
    rc=$?
    kill "$wpid" 2>/dev/null
    [ "$rc" -eq 0 ] && cat "$outf"
    rm -f "$outf"
    return "$rc"
}

# HA_TOKEN_OP_REF lets the token stay in 1Password instead of settings.json.
# HA_TOKEN wins when both are set.
if [ -z "${HA_TOKEN:-}" ] && [ -n "${HA_TOKEN_OP_REF:-}" ]; then
    if ! command -v op >/dev/null 2>&1; then
        log "HA_TOKEN_OP_REF is set but the op CLI is not on PATH"
        exit 0
    fi
    HA_TOKEN=$(op_read_with_timeout "$HA_TOKEN_OP_REF" 5) || {
        log "op read failed or timed out for HA_TOKEN_OP_REF"
        exit 0
    }
fi

if [ -z "${HA_URL:-}" ] || [ -z "${HA_TOKEN:-}" ] || [ -z "${HA_PERSON_ENTITY:-}" ]; then
    log "missing required env var (HA_URL, HA_TOKEN or HA_TOKEN_OP_REF, HA_PERSON_ENTITY)"
    exit 0
fi

present_states="${HA_PRESENT_STATES:-home}"

ha_get() {
    curl --max-time 5 -fsS \
        -H "Authorization: Bearer $HA_TOKEN" \
        -H "Content-Type: application/json" \
        "${HA_URL%/}/api/states/$1" 2>/dev/null
}

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

response=$(ha_get "$HA_PERSON_ENTITY") || {
    log "Home Assistant query failed (network, timeout, or non-2xx)"
    exit 0
}

state=$(printf '%s' "$response" | jq -r '.state // empty' 2>/dev/null)
if [ -z "$state" ]; then
    log "could not parse .state from Home Assistant response"
    exit 0
fi
state_lc=$(lower "$state")

# HA_PRESENT_STATES entries are either state names ("home", "Coworking") or
# zone entity IDs ("zone.coworking"). A person's state is the display name of
# the zone they're in, so names are matched case-insensitively first. Zone IDs
# survive renames, but need a lookup, so they're only resolved afterwards.
zone_ids=()
IFS=',' read -ra present_array <<<"$present_states"
for present in "${present_array[@]}"; do
    trimmed="${present#"${present%%[![:space:]]*}"}"
    trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
    [ -z "$trimmed" ] && continue
    case "$trimmed" in
        zone.*) zone_ids+=("$trimmed") ;;
        *) [ "$state_lc" = "$(lower "$trimmed")" ] && exit 0 ;;
    esac
done

# not_home, unknown and unavailable mean "in no zone": skip the lookups.
case "$state" in
    not_home|unknown|unavailable) zone_ids=() ;;
esac

for zone_id in "${zone_ids[@]+"${zone_ids[@]}"}"; do
    zone_json=$(ha_get "$zone_id") || {
        log "Home Assistant query failed for ${zone_id}; assuming present"
        exit 0
    }
    # Present if the zone lists this person, or its name is the person's state.
    printf '%s' "$zone_json" | jq -e \
        --arg person "$HA_PERSON_ENTITY" --arg state "$state_lc" \
        '((.attributes.persons // []) | index($person) != null)
         or ((.attributes.friendly_name // "" | ascii_downcase) == $state)' \
        >/dev/null 2>&1 && exit 0
done

reason="User is confirmed away from home (verified via Home Assistant; presence state: \"${state}\"). If you need a reponse from the user, call PushNotification with a one-line summary of what you need. Keep it under 200 chars. Only call PushNotification if you need action from the user, and if you have not already called PushNotification this turn. If you do not receive this notice at the end of a subsequent turn, that means the user has returned home and you can resume your usual workflow."

jq -n --arg reason "$reason" '{decision: "block", reason: $reason}'
exit 0
