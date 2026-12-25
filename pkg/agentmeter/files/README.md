# agentmeter

How much of your AI coding agents' limits is left: the 5-hour session and the weekly window of each
subscription, with the time until it resets. As a desktop panel that also counts tokens per day and per
model, in the terminal, or as a module in the yami bar, with a notification when a limit passes 90 %.

```
Claude
  Session  ███████████░░░░░░░░░  57%  resets in 2h 33m (21:40)
  Week     ██████████░░░░░░░░░░  50%  resets in 2d 14h (Wed 10:00)
Codex · Plus
  Session  ████████████████████ 100%  resets in 1h 59m (21:06)
  Week     ███░░░░░░░░░░░░░░░░░  16%  resets in 6d 20h (Sun 16:06)
  You have 1 reset banked - use /usage reset to activate
updated just now via Hermes
```

Made for NomOS. The desktop panel (`panel/`) is the agents panel of Omarchy 4.0.6, adapted to NomOS; see
[Licence](#licence).

## Where the numbers come from

From [Hermes](https://hermes-agent.nousresearch.com/): `hermes usage --provider <id> --json`. Hermes
holds the sign-ins; **agentmeter never reads a token or a credential file.** It only runs that command
and keeps the answer in `~/.cache/agentmeter/usage.json`, asking again after 15 minutes, every
3 minutes once a limit is above 75 %, and right away when a window has reset.

Supported is whatever `hermes usage` knows: Claude (`anthropic`), Codex (`openai-codex`), OpenRouter
credits and more. The panel shows Claude Code and Codex. A provider without a sign-in in Hermes is shown as "not signed in"; if a request
fails, the last good numbers stay.

The token counts in the panel come from the session logs on this computer (Claude Code, Codex, and
OpenCode or Pi where they use those providers). The counting makes no network connection. The results are kept in
`~/.local/state/agentmeter/usage/` and `~/.cache/agentmeter/`: numbers and model names, no conversations.

## Use

```
agentmeter            the limits (from the cache if it is fresh)
agentmeter --refresh  ask Hermes right now
agentmeter --json     the same as JSON
agentmeter panel      open or close the desktop panel
agentmeter watch      keep showing them, updated every 30 seconds
agentmeter bar        a yami bar module: one JSON line every 30 seconds
```

In the bar it shows the fullest window of each agent ("Claude 57% · Codex full till 21:06"), red from
90 %. A click opens the panel, or `agentmeter watch` in a terminal (`xdg-terminal-exec`) if the panel or
Quickshell is not installed. When a limit passes the
warning mark you get one notification per window, critical at 100 %.

## The panel

Limits, tokens of the last seven days and tokens per model, one tab per agent. Colours, font and corners
follow the active yami theme. Tab or the arrow keys switch between agents, Esc or a click outside closes it.
It only runs while it is open.

It needs `quickshell`, `python` and `jq`.

## Settings

`~/.config/agentmeter/config`, all optional:

```
providers = anthropic, openai-codex   # what to ask Hermes for, in this order
warn = 90                             # warn from this percentage on
refresh = 15                          # minutes between two questions to Hermes
hermes = /path/to/hermes              # if it is not on $PATH or in ~/.local/bin
```

## Install

```
cargo build --release
install -Dm755 target/release/agentmeter ~/.local/bin/agentmeter
mkdir -p ~/.local/share/agentmeter && cp -rT panel ~/.local/share/agentmeter/panel
```

On NomOS, put it into the bar with `nomos-bar add agents`. On any other yami setup, an executable
`~/.config/yami/scripts/agents` with `exec agentmeter bar` does the same.

## Limits (0.1.1)

- Token counts cover this computer only.
- One account per provider (the one Hermes is signed in with).
- English texts only.

## Licence

MIT. Most files in `panel/` come from Omarchy 4.0.6 (MIT, © David Heinemeier Hansson), its notice is in
`panel/LICENSE.omarchy`. Changed for NomOS: own window for niri, colours from yami, limits from Hermes
instead of the agents' login files. The agent logos belong to their owners.
