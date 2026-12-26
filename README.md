# claude-cost

Persistent local tracking of [Claude Code](https://docs.anthropic.com/en/docs/claude-code), [Codex CLI](https://github.com/openai/codex), [Gemini CLI](https://github.com/google-gemini/gemini-cli) and Antigravity CLI token usage and costs.

Collects daily usage data from [ccusage](https://github.com/ryoppippi/ccusage) and [@ccusage/codex](https://www.npmjs.com/package/@ccusage/codex) into a local SQLite database, so your cost history survives session JSONL rotation and cleanup.

## Why

`ccusage` reads usage directly from Claude Code's session JSONL files. These files get rotated and cleaned up over time — so the further back you look, the more data has already been discarded. Historical usage figures become increasingly understated the longer you wait to check them.

`claude-cost` solves this by collecting each day's totals into a persistent SQLite database before the JSONL files disappear. Once captured, the numbers never change — your cost history stays accurate regardless of how long ago an event occurred.

## Features

- **Multi-provider** — tracks Claude Code, Codex CLI, Gemini CLI and Antigravity CLI usage in one database
- **Incremental collection** — only fetches new data since the last run
- **Automatic backfill** — if your laptop was off for days, it catches up on wake
- **Idempotent** — safe to run multiple times; same data won't duplicate
- **Formatted reports** — daily, monthly, summary views with right-aligned numbers, broken down by provider
- **CSV export** — for spreadsheets or further analysis
- **Zero daemon** — scheduled via launchd (macOS) or systemd timer (Linux)

## Prerequisites

- `sqlite3` (macOS built-in; `apt install sqlite3` on Linux)
- `jq` (`brew install jq` / `apt install jq`)
- `npx` / Node.js (for running ccusage)
- On Windows: [Git for Windows](https://git-scm.com/download/win) (provides Git Bash)

## Install

```bash
git clone https://github.com/anthropics/claude-cost.git  # or your fork
cd claude-cost
make install
```

This will:

1. Copy scripts to `~/.local/bin/`
2. Create config at `~/.config/claude-cost/config` (if not exists)
3. Set up a daily schedule (launchd on macOS, systemd on Linux)

### Windows (Git Bash)

Requires [Git for Windows](https://git-scm.com/download/win), plus `sqlite3`, `jq`, and `npx` in your PATH.

```cmd
git clone https://github.com/anthropics/claude-cost.git
cd claude-cost
install.bat
```

This will:

1. Copy scripts to `%LOCALAPPDATA%\claude-cost\`
2. Create config at `%APPDATA%\claude-cost\config` (if not exists)
3. Set up a daily Task Scheduler job

To uninstall:

```cmd
uninstall.bat
```

### First collection

Then run the first collection:

```bash
claude-cost-collect
```

## Configuration

Edit `~/.config/claude-cost/config`:

```sh
TIMEZONE="UTC"                   # Timezone for date grouping in storage (default: UTC)
REPORT_TIMEZONE="Asia/Taipei"    # Display zone for by-hour / by-weekday-hour (default: $TIMEZONE)
CCUSAGE_VERSION="18.0.10"        # Pinned ccusage (Claude) version
CCUSAGE_CODEX_VERSION="18.0.10"  # Pinned @ccusage/codex version
CCUSAGE_GEMINI_VERSION="20.1.4"  # Pinned ccusage version for Gemini CLI (needs 20.x)
ENABLED_PROVIDERS="claude codex" # Space-separated list of active providers
CODEX_OFFLINE=0                  # 1 = --offline: bundled prices, newer models cost $0 (default: 0)
SCHEDULE_HOUR=2                  # Collection start hour (default: 2)
SCHEDULE_MINUTE=0                # Collection minute (default: 0)
SCHEDULE_INTERVAL_HOURS=6        # Re-run every N hours from SCHEDULE_HOUR; 24 = once daily (default: 6)
```

Collection is idempotent, so it runs several times a day by default (e.g. `02/08/14/20`).
This matters when `TIMEZONE` differs from your wall clock: a single early-morning run can
fire before the previous day has fully elapsed in `TIMEZONE`, leaving the watermark a day
behind. Frequent re-runs let it catch up within hours instead. Set `SCHEDULE_INTERVAL_HOURS=24`
to keep the legacy once-daily behaviour.

To collect only Claude Code usage (no Codex), set:

```sh
ENABLED_PROVIDERS="claude"
```

### Gemini CLI and Antigravity CLI

Add `gemini` to the providers to collect usage of both Gemini CLI and Antigravity CLI (`agy`); the first run backfills every
session still on disk:

```sh
ENABLED_PROVIDERS="claude codex gemini"
```

Sessions are read from `~/.gemini/tmp` and `~/.gemini/antigravity-cli`; the reports show both as
`gemini`. Usage of the Gemini web app, AI Studio or direct
API calls is not recorded there and so is not covered. The cost is what the tokens would
cost at API list prices, even if you use a free tier or a subscription.

### Multiple Claude subscriptions

One machine can hold more than one Claude subscription: a directory tree points Claude
Code at its own config dir by exporting `CLAUDE_CONFIG_DIR` (e.g. in a `.envrc`), so that
account's sessions land there instead of `~/.claude`. List those accounts to collect each
as its own provider:

```sh
CLAUDE_EXTRA_ACCOUNTS="claude-work:$HOME/.claude-work"
ENABLED_PROVIDERS="claude codex claude-work"
```

Each entry defines a provider reading that config dir, with its own watermark — so a newly
added account backfills its whole history independently. Reports can then split the
accounts (`daily-total --by-provider`, `--provider claude-work`) or read the combined
total as usual.

### Self-hosted inference providers

Two extra providers track a self-hosted inference box instead of CLI usage. They are
off by default and are meant for a separate installation on that machine, with its own
`usage.db` — mixing them into a personal CLI database blurs what the numbers mean.

```sh
ENABLED_PROVIDERS="litellm openwebui"

# litellm — reads LiteLLM_SpendLogs from PostgreSQL via `docker exec`
LITELLM_DB_CONTAINER="litellm-db"
LITELLM_DB_USER="litellm"
LITELLM_DB_NAME="litellm"

# openwebui — reads Open WebUI's SQLite database directly (read-only)
OPENWEBUI_DB="/srv/data/webui/webui.db"
```

Both need only `sqlite3`, `jq` and (for `litellm`) `docker` — no Node, since neither
calls `npx`. Local inference has no prompt cache and costs nothing directly, so
`cache_*` and `cost_usd` are always `0` for these rows.

### Cloud-equivalent cost

Since self-hosted rows cost $0, the interesting number is what that traffic *would*
have cost on a hosted API. Set a rate table and a self-hosted row's `cost` column
carries that estimate instead, marked `(eq.)`; `summary` keeps real and equivalent
cost side by side and adds a `saved` figure:

```sh
# <model-glob>:<input $/M>:<output $/M>, first match wins
CLOUD_RATES="claude-*:1.00:5.00 qwen*:0.07:0.67"
CLOUD_RATE_DEFAULT="0.07:0.67"
```

Rates are applied when the report runs, never stored, so revising one re-values the
whole history at once. `cost_usd` keeps meaning real money, and rows from providers
that genuinely are cloud services (`claude`, `codex`, `gemini`) use their actual cost as their
equivalent, and stay unmarked — so the two remain comparable in a mixed database and
an unmarked figure always means real money. Leave `CLOUD_RATES` unset and nothing
about the reports changes.

After changing schedule settings, reload:

```bash
make reload-schedule
```

## Usage

```bash
# Last 30 days, per-model breakdown
claude-cost-report daily

# Last 7 days, aggregated per day
claude-cost-report daily-total --last 7

# Weekly summary (ISO weeks)
claude-cost-report weekly

# Last 4 weeks
claude-cost-report weekly --last 4

# Monthly summary
claude-cost-report monthly

# Hour-of-day breakdown (last 28 days by default) — when are you most active?
claude-cost-report by-hour

# 7×24 weekday/hour heatmap (last 28 days by default)
claude-cost-report by-weekday-hour

# ...for one account only, when several Claude subscriptions are tracked
claude-cost-report by-hour --provider claude-work

# Overall summary with top models
claude-cost-report summary

# Export to CSV
claude-cost-report csv --output costs.csv
```

> **Note:** `by-hour` and `by-weekday-hour` read from the separate `hourly_usage` table, populated for every Claude account — the default `claude` provider and any added via `CLAUDE_EXTRA_ACCOUNTS` (ccusage's `blocks` subcommand). Codex CLI, Gemini CLI and Antigravity CLI usage is collected per day only, so it is not represented in these reports. With more than one account the hours are combined by default, which is usually what you want from a "when am I active" view; `--provider` narrows to one account. `--by-provider` does not apply here — these reports aggregate by hour, not by row.
>
> These two reports display hours in `REPORT_TIMEZONE` (defaults to `TIMEZONE`), re-projecting the stored hours at query time without re-bucketing — so you can keep storage in UTC yet read the heatmap in local time. The other reports (`daily` / `weekly` / `monthly`) are date-bucketed in `TIMEZONE` at collection time and have no hour granularity to shift, so they stay in the storage timezone.

### Shell aliases

Add to your `~/.zshrc` for quick access to the most common reports:

```zsh
if command -v claude-cost-report &> /dev/null; then
    alias ccr-monthly='claude-cost-report monthly'
    alias ccr-weekly='claude-cost-report weekly'
    alias ccr-daily='claude-cost-report daily-total'
fi
```

### Example output

```
  Monthly Usage (last 6 months)

month    input_tok  output_tok  cache_create  cache_read     total_cost  avg_daily_cost  active_days
-------  ---------  ----------  ------------  -------------  ----------  --------------  -----------
2026-04    670,814     285,691  11,761,527    241,229,057       $169.98          $42.50            4
2026-03    581,786   3,994,823  82,513,138    2,434,271,327    $1688.48          $54.47           31
2026-02    236,628      47,021  6,399,105     47,788,790         $38.84           $2.59           15
```

## How it works

```
launchd / systemd timer (every SCHEDULE_INTERVAL_HOURS, e.g. 02/08/14/20)
  → claude-cost-collect
    → for each provider in ENABLED_PROVIDERS:
        claude: npx ccusage@VERSION daily --json --timezone $TIMEZONE
        codex:  npx -y @ccusage/codex@VERSION daily --json [--offline]
        gemini: npx -y ccusage@VERSION gemini daily --json (on deduplicated sessions)
        litellm:   docker exec $LITELLM_DB_CONTAINER psql … LiteLLM_SpendLogs
        openwebui: sqlite3 -readonly $OPENWEBUI_DB … chat_message
    → filters dates between per-provider watermark and yesterday
    → normalises to common TSV format (date, provider, model, tokens…, cost)
    → INSERT OR REPLACE into SQLite (single transaction per provider)
    → updates per-provider watermark
```

Data is stored at `~/.local/share/claude-cost/usage.db`. You can query it directly:

```bash
sqlite3 ~/.local/share/claude-cost/usage.db "SELECT * FROM daily_usage ORDER BY date DESC LIMIT 10;"
```

## Uninstall

```bash
make uninstall
```

This removes scripts and the schedule but **preserves your data and config**.

To fully remove everything:

```bash
rm -rf ~/.local/share/claude-cost ~/.config/claude-cost
```

## Migrating from manual setup

If you previously had scripts in `~/.claude/usage-tracking/`:

1. Copy your existing database: `cp ~/.claude/usage-tracking/usage.db ~/.local/share/claude-cost/usage.db`
2. Run `make install`
3. Unload the old schedule: `launchctl unload ~/Library/LaunchAgents/com.user.cc-usage-collect.plist`
4. Remove old plist: `rm ~/Library/LaunchAgents/com.user.cc-usage-collect.plist`

## Troubleshooting

### Report shows no recent data

Check the collect log first:

```bash
tail -20 ~/.local/share/claude-cost/logs/collect.log
```

Common errors and fixes:

#### `npx: command not found`

launchd (and systemd) run with a minimal `PATH` that typically excludes Homebrew and Node.js. The scheduled job can't find `npx` even though it works in your terminal.

**Fix:** add an `EnvironmentVariables` block to the launchd plist so it includes the full path to `npx`:

```bash
# Edit the plist
nano ~/Library/LaunchAgents/com.claude-cost.collect.plist
```

Add inside the root `<dict>`:

```xml
<key>EnvironmentVariables</key>
<dict>
    <key>PATH</key>
    <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string>
</dict>
```

Then reload and trigger a manual collection:

```bash
launchctl unload ~/Library/LaunchAgents/com.claude-cost.collect.plist
launchctl load  ~/Library/LaunchAgents/com.claude-cost.collect.plist
launchctl start com.claude-cost.collect

# Confirm it worked
tail -5 ~/.local/share/claude-cost/logs/collect.log
```

You should see a line like `INFO: Upserted data (N new rows ...). Watermark updated to YYYY-MM-DD.`

> **Note:** today's data is always collected *tomorrow* — the watermark stops at "yesterday" to avoid partial-day counts. So after a successful run, the latest date in the report will be yesterday.

#### `Another instance is running (lock exists)`

A previous run crashed without releasing the lock directory. Remove it manually:

```bash
rmdir ~/.local/share/claude-cost/.lock
```

#### Watermark is stuck far in the past

If `last_collected_date` is very old and the scheduled job kept failing silently, run a manual collection once the underlying issue is fixed — it will automatically backfill all missed days in a single run.

```bash
claude-cost-collect
```

## License

MIT
