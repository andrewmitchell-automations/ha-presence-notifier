# ha-presence-notifier

A Claude Code plugin that flips Claude's `PushNotification` calibration from "err toward not sending" to "push proactively" whenever Home Assistant confirms you're away from home.

## Why

Claude Code's built-in `PushNotification` tool defaults to a conservative posture — it tries hard not to interrupt you. That's the right default when you're at the keyboard. It's the wrong default when you fired off a 20-minute prompt and walked out the door.

This plugin wires a Stop hook to your Home Assistant person entity. When Claude is about to stop and you're verified away, it forces one continuation with an injected instruction to call `PushNotification` before finishing.

## How it works

1. After every Claude response, the Stop hook runs.
2. The hook queries `GET {HA_URL}/api/states/{HA_PERSON_ENTITY}` with your long-lived token.
3. If you're in a state or zone listed in `HA_PRESENT_STATES` (default: `home`), the hook exits silently and Claude stops normally.
4. Otherwise the hook returns `{"decision": "block", "reason": "..."}`, which forces Claude to continue with an injected instruction to send a `PushNotification` summarizing the response.
5. Claude pushes (or doesn't), then stops. The `stop_hook_active` flag prevents an infinite loop — you only get one forced continuation per prompt.

Any infrastructure failure (network unreachable, bad token, timeout, parse error) makes the hook exit silently — assume home, prefer missed notifications over spurious interruptions.

## Install

In Claude Code:

```
/plugin marketplace add andrewmitchell-automations/ha-presence-notifier
/plugin install ha-presence-notifier@ha-presence-notifier
```

Then set three env vars (see [SETUP.md](./SETUP.md) for details on getting an HA token):

```jsonc
// ~/.claude/settings.local.json
{
  "env": {
    "HA_URL": "https://ha.example.com",
    "HA_TOKEN": "<long-lived-access-token>",
    "HA_PERSON_ENTITY": "person.your_name"
  }
}
```

## Configuration

| Var | Required | Default | Purpose |
|---|---|---|---|
| `HA_URL` | yes | — | Base URL of your Home Assistant instance |
| `HA_TOKEN` | yes, unless `HA_TOKEN_OP_REF` is set | — | Long-lived access token |
| `HA_TOKEN_OP_REF` | no | — | 1Password secret reference (e.g. `op://Vault/Home Assistant/credential`) read with `op read` on each Stop when `HA_TOKEN` is not set. Keeps the token out of `settings.json`. Needs the `op` CLI signed in where Claude Code runs; adds about 0.5 s per turn. |
| `HA_PERSON_ENTITY` | yes | — | e.g. `person.andrew` |
| `HA_PRESENT_STATES` | no | `home` | Comma-separated list of places where you count as "present", so no push is sent. Each entry is a state name (`home`, `Coworking Loft`, matched case-insensitively) or a zone entity ID (`zone.coworking`). See [Multiple zones](#multiple-zones-coworking-spaces-cafes-the-office). |

Anything outside `HA_PRESENT_STATES` — including `unknown`, `unavailable`, `not_home`, and custom zones like `Work` or `Gym` — is treated as away.

### Multiple zones (coworking spaces, cafes, the office)

If you also work from other places, define each one as a [zone](https://www.home-assistant.io/integrations/zone/) in Home Assistant (**Settings → Areas, labels & zones → Zones**) and add it to `HA_PRESENT_STATES`. While you're in any listed zone, the hook stays quiet, just as it does at home:

```jsonc
"HA_PRESENT_STATES": "home, zone.coworking_loft, zone.blue_bottle"
```

You can list a zone in either of two ways:

- **Zone entity ID** (`zone.blue_bottle`), recommended. It keeps working if you rename the zone. It costs one extra Home Assistant request per listed zone, made only when your state doesn't already match a name in the list and you're in some zone, not `not_home`.
- **Zone name** (`Blue Bottle`), as it appears in your person's state. Matching ignores case but needs the exact name, so renaming the zone in HA breaks it.

If a zone lookup fails (typo in the ID, network error), the hook logs it and assumes you're present, the same as every other failure.

## Requirements

- Claude Code with `PushNotification` available
- A Home Assistant instance reachable from where Claude Code runs
- `bash`, `curl`, and `jq` on `PATH`

## Known quirk: the "Stop hook error" label

When the hook blocks a Stop to redirect Claude into a `PushNotification` call, the chat surface shows it as `Stop hook error: ...`. This is *not* an error — the hook exits 0 with a valid `{"decision":"block","reason":"..."}`, which is the documented mechanism for a Stop hook to inject context for Claude's next turn. The plugin is working as designed; Claude Code's UI just labels every blocking decision the same way it labels a script crash.

Tracked upstream in [anthropics/claude-code#34600](https://github.com/anthropics/claude-code/issues/34600). Until that's resolved, expect the redirect to look like an error in chat. The behavior is correct.

## License

MIT
