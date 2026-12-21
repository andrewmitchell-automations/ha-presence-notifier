# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What This Project Is

A Claude Code plugin (not a standalone app) that makes Claude push proactively when Home Assistant says the user is away. A `Stop` hook checks the user's HA person entity; if they're not in a "present" place, it blocks the Stop once and tells Claude to call the built-in `PushNotification` tool if it needs the user.

It's a shell script plus plugin manifests, distributed as a public repo that users install via `/plugin marketplace add` and configure with env vars.

## Design Docs

- `docs/plans/2026-04-30-ha-presence-notifier-design.md` is the current design and supersedes the open questions in `DESIGN.md`. Read it before changing hook behavior.
- `docs/plans/DESIGN.md` is the original spec, kept for history.

## Layout

```
.claude-plugin/plugin.json       # plugin metadata; version is bumped here by release tooling
.claude-plugin/marketplace.json  # lets the repo act as its own marketplace
hooks/hooks.json                 # registers the Stop hook
hooks/presence-check.sh          # all of the logic
README.md / SETUP.md             # user docs: config table, HA token + zone setup, troubleshooting
release.sh / .bumpversion.toml   # release tooling
```

## How the Hook Works (`hooks/presence-check.sh`)

1. If `stop_hook_active` is true, exit 0. This loop guard limits it to one forced continuation per prompt.
2. Resolve the token: `HA_TOKEN`, or else `op read "$HA_TOKEN_OP_REF"` with a 5 s timeout. macOS has no `timeout(1)`, so the script uses its own watchdog.
3. `GET {HA_URL}/api/states/{HA_PERSON_ENTITY}` with a 5 s timeout and read `.state`.
4. Compare the state with `HA_PRESENT_STATES` (default `home`), a comma-separated list of:
   - state names, matched case-insensitively (a person's state is the display name of their zone);
   - zone entity IDs (`zone.coworking`), checked only after the names fail and only when the state isn't `not_home`/`unknown`/`unavailable`. A zone matches if its `persons` attribute lists the person or its `friendly_name` equals the state.
5. If nothing matches, print `{"decision": "block", "reason": "..."}`. The reason tells Claude to push only if it needs the user.

Why `Stop` and not `Notification`/`UserPromptSubmit` is recorded in the design doc. Don't switch hooks without reading it.

### Failure posture

On any error (missing config, `op` failure, timeout, bad token, unreachable HA, parse failure, failed zone lookup), log a line prefixed `ha-presence-notifier:` to stderr and **exit 0 with no output**, which means "assume present". Notification spam is worse than a missed notification.

## Configuration Surface

| Var | Notes |
|---|---|
| `HA_URL` | required |
| `HA_TOKEN` or `HA_TOKEN_OP_REF` | one required; `HA_TOKEN` wins |
| `HA_PERSON_ENTITY` | required |
| `HA_PRESENT_STATES` | optional, default `home`; names and/or `zone.*` IDs |

Keep this surface small: extend an existing variable before adding a new one, and keep the README and SETUP tables in sync with the script.

## Conventions

- Bash plus `curl` and `jq` only. The script must run on macOS's bash 3.2: no associative arrays, no `mapfile`, and guard empty-array expansion under `set -u` (`"${arr[@]+"${arr[@]}"}"`).
- The plugin never delivers notifications itself and never configures `PushNotification`. Don't add ntfy, Pushover or similar.
- Keep the `reason` text easy for forks to edit.

## Testing

There's no test suite. To check a change, run the script against a small fake HA server (a Python `http.server` that serves `/api/states/<entity>`), piping `{}` on stdin with the env vars set. Cover present, away, zone-ID, name-match, failed-lookup and `stop_hook_active` cases. `bash -n hooks/presence-check.sh` catches syntax errors.

## Releasing

`./release.sh patch|minor|major` from an up-to-date `main`. It runs `uvx bump-my-version` (edits `plugin.json`, commits `Release vX.Y.Z`, tags `vX.Y.Z`), pushes with tags and creates a GitHub release with generated notes. Don't edit the version in `plugin.json` by hand.
