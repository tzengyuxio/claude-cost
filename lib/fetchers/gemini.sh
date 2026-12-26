#!/bin/bash
# lib/fetchers/gemini.sh — Fetcher for Gemini CLI usage, priced by ccusage
#
# ccusage reads Gemini CLI sessions itself, but as of 20.1.4 it counts a session
# file twice when it sits under two project dirs, and leaves thinking tokens out
# of outputTokens (while still pricing them). So the sessions are normalised into
# a temporary data dir first, and ccusage only prices the result.

# _gemini_messages <tmp_dir>
# Prints every message record that carries tokens, one JSON object per line.
# Older Gemini CLI versions write one JSON document per session, newer ones JSONL
# (subagents one directory deeper). fromjson? skips a half-written last line.
_gemini_messages() {
    find "$1" -type f -path '*/chats/*' -name '*.json' \
        -exec jq -c '.messages[]? | select(.tokens)' {} + || return 1
    find "$1" -type f -path '*/chats/*' -name '*.jsonl' \
        -exec jq -cR 'fromjson? | objects | (., .["$set"].messages[]?) | select(.id and .tokens)' {} +
}

# fetch_gemini <last_watermark> <yesterday>
# Outputs TSV: date, provider, model, input, output, cache_creation, cache_read, cost
# _retry_once and _check_priced come from claude.sh.
fetch_gemini() { _retry_once "ccusage gemini" _fetch_gemini_once "$@"; }

_fetch_gemini_once() {
    local last="$1"
    local yesterday="$2"
    local src="${GEMINI_DATA_DIR:-$HOME/.gemini}/tmp"
    local work rows
    if [[ ! -d "$src" ]]; then
        echo "WARN: no Gemini CLI data at $src" >&2
        return 0
    fi
    work=$(mktemp -d)
    mkdir -p "$work/data/tmp/all/chats"

    # One record per message id: JSONL re-appends a message each time it changes.
    # Thinking bills as output and tool-use prompts as input, so fold them in.
    if ! _gemini_messages "$src" > "$work/messages" \
        || ! jq -s '{
            sessionId: "all", projectHash: "all", kind: "main",
            messages: (group_by(.id) | map(last
                | {id, timestamp, type: "gemini", content: "", model,
                   tokens: (.tokens | {
                       input: ((.input // 0) + (.tool // 0)),
                       output: ((.output // 0) + (.thoughts // 0)),
                       cached: (.cached // 0), thoughts: 0, tool: 0, total: (.total // 0)})}))
        }' "$work/messages" > "$work/data/tmp/all/chats/session-all.json"; then
        echo "ERROR: could not read Gemini CLI sessions in $src" >&2
        command rm -rf "$work"
        return 1
    fi

    # ccusage 20 sends usage pings by default; an unattended job should not.
    if ! GEMINI_DATA_DIR="$work/data" CCUSAGE_TELEMETRY_DISABLED=1 \
        npx -y "ccusage@${CCUSAGE_GEMINI_VERSION}" gemini daily --json --timezone "$TIMEZONE" \
        > "$work/out" 2> "$work/err"; then
        echo "ERROR: ccusage gemini failed" >&2
        sed 's/^/  | /' "$work/err" >&2
        command rm -rf "$work"
        return 1
    fi

    if ! rows=$(jq -r --arg yesterday "$yesterday" --arg last "${last:-}" '
        .daily[]
        | select(.date <= $yesterday and .date > $last)
        | .date as $d
        | .modelBreakdowns[]
        | [$d, "gemini", .modelName, .inputTokens, .outputTokens,
           .cacheCreationTokens, .cacheReadTokens, .cost]
        | @tsv
    ' "$work/out"); then
        echo "ERROR: unexpected ccusage gemini output" >&2
        command rm -rf "$work"
        return 1
    fi
    command rm -rf "$work"
    _check_priced "ccusage gemini" "$rows" || return 1
    if [[ -n "$rows" ]]; then printf '%s\n' "$rows"; fi
}
