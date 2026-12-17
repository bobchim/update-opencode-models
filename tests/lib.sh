#!/bin/bash
# Shared helpers for the update.sh regression tests.
#
# Each test gets a throwaway $HOME (HOME_DIR) holding a native OpenCode V2
# config and auth file, plus a local fake server (start_server) that stands in
# for a provider's OpenAI-compatible /v1/models endpoint. Nothing here reads
# or writes the real ~/.config/opencode or ~/.local/share/opencode.
#
# Written for bash 3.2 (what /bin/bash is on macOS): no associative arrays,
# and fixture JSON is built with jq instead of hand-quoted strings, because
# bash 3.2 mis-tracks quotes around a line continuation nested in "$( )".

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TESTS_DIR/.." && pwd)"
UPDATE_SH="$REPO_ROOT/update.sh"
SERVER_PY="$TESTS_DIR/fake_models_server.py"

# Fields allowed by the published V2 schema (https://opencode.ai/config.json:
# Config.ModelEncoded and Config.Model.Capabilities). Both objects set
# additionalProperties: false, so a key outside these lists is invalid.
V2_MODEL_FIELDS="modelID type family name releaseDate compatibility package realtime settings headers body capabilities variants cost disabled limit"
V2_CAPABILITY_FIELDS="tools freeform input output temperature reasoning"

WORK_DIR=""      # scratch directory shared by all tests
HOME_DIR=""      # throwaway $HOME for the current test
CONFIG_PATH=""   # $HOME_DIR/.config/opencode/opencode.json
AUTH_PATH=""     # $HOME_DIR/.local/share/opencode/auth.json
OUT_FILE=""      # combined stdout/stderr of the last update.sh run
RUN_RC=0         # exit status of the last update.sh run
SERVER_PID=""    # pid of the current fake server
SERVER_PORT=""   # port the current fake server listens on

PASS_COUNT=0
FAIL_COUNT=0

# tests_setup: create the scratch directory and arm the cleanup trap.
tests_setup() {
    WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/update_sh_tests.XXXXXX")" || return 1
    HOME_DIR="$WORK_DIR/home"
    CONFIG_PATH="$HOME_DIR/.config/opencode/opencode.json"
    AUTH_PATH="$HOME_DIR/.local/share/opencode/auth.json"
    OUT_FILE="$WORK_DIR/output.log"
    list_backups > "$WORK_DIR/backups_before"
    trap tests_teardown EXIT
}

# list_backups: print the update.sh backups that currently exist in /tmp.
list_backups() {
    ls /tmp/opencode_backup_*.json 2>/dev/null | sort
}

# newest_backup: print the path of the most recent update.sh backup in /tmp.
newest_backup() {
    list_backups | tail -1
}

# backup_count: print how many update.sh backups currently exist in /tmp.
backup_count() {
    list_backups | grep -c .
}

# tests_teardown: stop the fake server, delete the scratch directory and only
# the /tmp backups created while the tests ran.
tests_teardown() {
    stop_server
    [ -n "$WORK_DIR" ] || return 0
    list_backups > "$WORK_DIR/backups_after"
    comm -13 "$WORK_DIR/backups_before" "$WORK_DIR/backups_after" |
        while IFS= read -r backup; do
            rm -f "$backup"
        done
    rm -rf "$WORK_DIR"
}

# new_test_home: give the next test a fresh $HOME with the config and auth
# directories in place.
new_test_home() {
    stop_server
    rm -rf "$HOME_DIR"
    mkdir -p "$(dirname "$CONFIG_PATH")" "$(dirname "$AUTH_PATH")"
}

# write_config <json>: install <json> as the test's opencode.json.
write_config() {
    printf '%s\n' "$1" > "$CONFIG_PATH"
}

# write_auth <provider>=<key> ...: install an auth.json entry for each pair.
write_auth() {
    local pair entry sep=""
    local json="{"
    for pair in "$@"; do
        entry="$(printf '{"type":"api","key":"%s"}' "${pair#*=}")"
        json="$json$sep\"${pair%%=*}\":$entry"
        sep=","
    done
    printf '%s}\n' "$json" > "$AUTH_PATH"
}

# v2_config <baseURL> <alpha-models-json>: print a native OpenCode V2 config.
# Provider "alpha" is an OpenAI-compatible backend at <baseURL> with the given
# models; "beta" has no baseURL and must always be skipped and left untouched.
v2_config() {
    jq -n --arg url "$1" --argjson models "$2" '{
        "$schema": "https://opencode.ai/config.json",
        "update": "auto",
        "model": "alpha/kept-model",
        "permissions": [{ action: "edit", resource: "*", effect: "allow" }],
        "providers": {
            alpha: {
                name: "Alpha",
                package: "aisdk:@ai-sdk/openai-compatible",
                settings: { baseURL: $url },
                models: $models
            },
            beta: { name: "Beta", models: { "sentinel-model": { disabled: true } } }
        }
    }'
}

# alpha_url: print the OpenAI-compatible base URL of the current fake server.
alpha_url() {
    printf 'http://127.0.0.1:%s/v1' "$SERVER_PORT"
}

# start_server <token> <model-id> ...: run the fake /v1/models backend listing
# the given model ids. SERVER_PORT is set once it is listening. A server that
# fails to come up is recorded as a failed assertion.
start_server() {
    local token="$1"
    shift
    local port_file="$WORK_DIR/server_port" waited=0
    stop_server
    rm -f "$port_file"
    python3 "$SERVER_PY" --portfile "$port_file" --token "$token" -- "$@" \
        > "$WORK_DIR/server.log" 2>&1 &
    SERVER_PID=$!
    while [ ! -s "$port_file" ] && [ "$waited" -lt 600 ]; do
        if ! kill -0 "$SERVER_PID" 2>/dev/null; then
            wait "$SERVER_PID" 2>/dev/null
            SERVER_PID=""
            report_server_log "fake server exited early"
            return 1
        fi
        sleep 0.05
        waited=$((waited + 1))
    done
    if [ ! -s "$port_file" ]; then
        stop_server
        report_server_log "fake server did not start within 30 seconds"
        return 1
    fi
    SERVER_PORT="$(cat "$port_file")"
}

# report_server_log <reason>: fail the current test and echo the fake server's
# output, so a startup problem can be diagnosed from the test log alone.
report_server_log() {
    fail "$1"
    if [ -s "$WORK_DIR/server.log" ]; then
        sed 's/^/    | /' "$WORK_DIR/server.log"
    fi
}

# stop_server: end the current fake server, if any.
stop_server() {
    if [ -n "$SERVER_PID" ]; then
        kill "$SERVER_PID" 2>/dev/null
        wait "$SERVER_PID" 2>/dev/null
        SERVER_PID=""
    fi
}

# run_update [update.sh arguments]: run the updater against the test $HOME.
run_update() {
    HOME="$HOME_DIR" "$UPDATE_SH" "$@" > "$OUT_FILE" 2>&1
    RUN_RC=$?
}

# alpha_models: print provider alpha's models from the test config, canonically.
alpha_models() {
    jq -S -c '.providers.alpha.models' "$CONFIG_PATH"
}

# ok <name>: record a passed assertion.
ok() {
    PASS_COUNT=$((PASS_COUNT + 1))
    echo "  ok: $1"
}

# fail <message>: record a failed assertion.
fail() {
    FAIL_COUNT=$((FAIL_COUNT + 1))
    echo "  FAIL: $1"
}

# assert_eq <name> <expected> <actual>
assert_eq() {
    if [ "$2" = "$3" ]; then
        ok "$1"
    else
        fail "$1: expected [${2:0:120}], got [${3:0:120}]"
    fi
}

# assert_output <name> <text>: the last update.sh output contains <text>.
assert_output() {
    if grep -qF -- "$2" "$OUT_FILE"; then
        ok "$1"
    else
        fail "$1: output lacks [$2]"
    fi
}

# assert_not_output <name> <text>: the last update.sh output lacks <text>.
assert_not_output() {
    if grep -qF -- "$2" "$OUT_FILE"; then
        fail "$1: output contains [$2]"
    else
        ok "$1"
    fi
}

# assert_keys_within <name> <allowed fields> <jq path>: every key of the object
# at <jq path> in the test config must be one of <allowed fields>. A config or
# path that is not an object fails the assertion instead of passing by default.
assert_keys_within() {
    local config extra
    if ! config="$(jq -c . "$CONFIG_PATH" 2>/dev/null)"; then
        fail "$1: the test config is not valid JSON"
        return 0
    fi
    extra="$(printf '%s' "$config" | jq -r --arg allowed " $2 " \
        "$3 | if type == \"object\" then (keys[] as \$k | select(\$allowed | contains(\" \" + \$k + \" \") | not) | \$k) else \"<not an object>\" end" \
        2>/dev/null | tr '\n' ',' | sed 's/,$//')"
    assert_eq "$1" "" "$extra"
}
