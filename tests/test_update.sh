#!/bin/bash
# Regression tests for update.sh.
#
# Every test runs update.sh against a throwaway $HOME holding a native
# OpenCode V2 config, with a local fake server standing in for the provider's
# OpenAI-compatible model list. The real ~/.config/opencode and
# ~/.local/share/opencode are never read or written.
#
# Usage: tests/test_update.sh        (exit status 0 = every assertion passed)

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$TESTS_DIR/lib.sh"

# Bearer token the fake backend accepts; tests use the same value as API key.
TOKEN="test-token-123"
# What update.sh must give a model that is new to the provider.
DEFAULT_MODEL='{"capabilities":{"tools":true},"limit":{"context":262144,"output":128000}}'
# A model entry with user customizations that must survive a run untouched.
CUSTOM_MODEL='{"capabilities":{"tools":true},"limit":{"context":4096,"output":512},"settings":{"reasoningEffort":"high"}}'

for dependency in curl jq python3; do
    if ! command -v "$dependency" > /dev/null 2>&1; then
        echo "SKIP: $dependency is required to run these tests"
        exit 0
    fi
done
# The HTTPS tests also need openssl; without it they are skipped one by one.
if command -v openssl > /dev/null 2>&1; then HAVE_OPENSSL=1; else HAVE_OPENSSL=0; fi

tests_setup || { echo "FAIL: could not create a scratch directory"; exit 1; }

# run_test <description> <test function>
run_test() {
    echo "test: $1"
    new_test_home
    "$2"
}

test_help() {
    run_update --help
    assert_eq "exit status is 0" 0 "$RUN_RC"
    assert_output "prints the usage text" "Usage: update.sh [--direct] [--dry-run] [--help]"
}

test_finds_v2_providers() {
    start_server "$TOKEN" "kept-model" || return 1
    write_config "$(v2_config "$(alpha_url)" '{"kept-model":{"limit":{"context":1000}}}')"
    write_auth "alpha=$TOKEN"
    local backups_before
    backups_before="$(backup_count)"

    run_update

    assert_eq "exit status is 0" 0 "$RUN_RC"
    assert_not_output "no longer reports missing providers" "No providers found"
    assert_output "lists the providers found under .providers" "provider(s) in config: alpha,beta"
    assert_output "reads the endpoint from settings.baseURL" "Updated alpha (127.0.0.1:$SERVER_PORT): 1 models (1 kept as-is)"
    assert_output "skips a provider without baseURL" "No baseURL for beta - skipped"
    assert_output "reaches the end" "Update Complete!"
    assert_eq "creates exactly one backup" 1 "$(( $(backup_count) - backups_before ))"
}

test_merges_models() {
    start_server "$TOKEN" "kept-model" "gw/new-model" "Z.ai Coding Plan/new-model" "legacy-name" || return 1
    local filter models
    filter='{"kept-model": $kept, "stale-model": {"capabilities": {"tools": true}}, "gw/legacy-name": {"capabilities": {"tools": false}}}'
    models="$(jq -n --argjson kept "$CUSTOM_MODEL" "$filter")"
    write_config "$(v2_config "$(alpha_url)" "$models")"
    write_auth "alpha=$TOKEN"

    run_update

    assert_eq "exit status is 0" 0 "$RUN_RC"
    assert_output "summarises kept, added and removed models" \
        "Updated alpha (127.0.0.1:$SERVER_PORT): 3 models (2 kept as-is) (+ added: new-model) (- removed: stale-model)"
    assert_eq "customized entry survives verbatim" "$CUSTOM_MODEL" \
        "$(jq -c '.providers.alpha.models["kept-model"]' "$CONFIG_PATH")"
    assert_eq "new model gets the V2 default config" "$DEFAULT_MODEL" \
        "$(jq -c '.providers.alpha.models["new-model"]' "$CONFIG_PATH")"
    assert_eq "prefixed entry migrates to the bare name with its customization" \
        '{"capabilities":{"tools":false}}' "$(jq -c '.providers.alpha.models["legacy-name"]' "$CONFIG_PATH")"
    assert_eq "exactly the three live models remain" "kept-model,legacy-name,new-model" \
        "$(jq -r '.providers.alpha.models | keys | join(",")' "$CONFIG_PATH")"
    assert_keys_within "default entry uses only V2 model fields" "$V2_MODEL_FIELDS" '.providers.alpha.models["new-model"]'
    assert_keys_within "default capabilities use only V2 capability fields" \
        "$V2_CAPABILITY_FIELDS" '.providers.alpha.models["new-model"].capabilities'
}

test_touches_only_provider_models() {
    start_server "$TOKEN" "kept-model" "new-model" || return 1
    write_config "$(v2_config "$(alpha_url)" '{"kept-model":{}}')"
    write_auth "alpha=$TOKEN"
    local before newest
    before="$WORK_DIR/before.json"
    cp "$CONFIG_PATH" "$before"

    run_update

    newest="$(newest_backup)"
    assert_eq "exit status is 0" 0 "$RUN_RC"
    assert_eq "writes under .providers, not a stray V1 .provider key" "false" "$(jq -r 'has("provider")' "$CONFIG_PATH")"
    assert_eq "everything outside alpha.models is untouched" \
        "$(jq -S -c 'del(.providers.alpha.models)' "$before")" \
        "$(jq -S -c 'del(.providers.alpha.models)' "$CONFIG_PATH")"
    assert_eq "backup file is a copy of the original config" \
        "$(jq -S -c . "$before")" "$(jq -S -c . "$newest")"
}

test_dry_run_writes_nothing() {
    start_server "$TOKEN" "kept-model" "new-model" || return 1
    write_config "$(v2_config "$(alpha_url)" '{"kept-model":{},"stale-model":{}}')"
    write_auth "alpha=$TOKEN"
    local before backups_before
    before="$WORK_DIR/before.json"
    cp "$CONFIG_PATH" "$before"
    backups_before="$(backup_count)"

    run_update --dry-run

    assert_eq "exit status is 0" 0 "$RUN_RC"
    assert_output "still reports what would change" \
        "[DRY-RUN] Updated alpha (127.0.0.1:$SERVER_PORT): 2 models (1 kept as-is) (+ added: new-model) (- removed: stale-model)"
    assert_eq "config is left byte-identical" 0 "$(cmp -s "$before" "$CONFIG_PATH"; echo $?)"
    assert_eq "no backup is created" 0 "$(( $(backup_count) - backups_before ))"
}

test_skips_provider_without_key() {
    start_server "$TOKEN" "new-model" || return 1
    write_config "$(v2_config "$(alpha_url)" '{"kept-model":{}}')"
    write_auth "unrelated=some-other-key"

    run_update

    assert_eq "exit status is 0" 0 "$RUN_RC"
    assert_output "says why alpha was skipped" "No API key for alpha - skipped"
    assert_eq "models are left untouched" '{"kept-model":{}}' "$(alpha_models)"
}

test_reports_fetch_failures() {
    start_server "$TOKEN" "new-model" || return 1
    write_config "$(v2_config "$(alpha_url)" '{"kept-model":{}}')"
    write_auth "alpha=wrong-token"

    run_update

    assert_eq "exit status is 0" 0 "$RUN_RC"
    assert_output "names the provider and the HTTP status" \
        "Failed to fetch models from alpha (127.0.0.1:$SERVER_PORT): HTTP status 401 - skipped"
    assert_eq "models are left untouched" '{"kept-model":{}}' "$(alpha_models)"
}

test_direct_mode_keeps_raw_ids() {
    start_server "$TOKEN" "gw/a" "other/gw/a" "gw/legacy-name" || return 1
    write_config "$(v2_config "$(alpha_url)" '{"gw/legacy-name":{"capabilities":{"tools":false}}}')"
    write_auth "alpha=$TOKEN"
    local filter expected
    filter='{"gw/a": $default, "other/gw/a": $default, "gw/legacy-name": {"capabilities": {"tools": false}}}'

    run_update --direct

    expected="$(jq -S -c -n --argjson default "$DEFAULT_MODEL" "$filter")"
    assert_eq "exit status is 0" 0 "$RUN_RC"
    assert_output "reports the raw ids" \
        "Updated alpha (127.0.0.1:$SERVER_PORT): 3 models (1 kept as-is) (+ added: gw/a, other/gw/a)"
    assert_eq "ids are neither stripped nor deduplicated" "$expected" "$(alpha_models)"
}

test_https_baseurl() {
    [ "$HAVE_OPENSSL" = 1 ] || { skip "openssl is not installed"; return 0; }
    start_tls_server "$TOKEN" "kept-model" || return 1
    trust_ca "$TLS_CA"
    write_config "$(v2_config "https://127.0.0.1:$SERVER_PORT/v1" '{"kept-model":{}}')"
    write_auth "alpha=$TOKEN"

    run_update

    assert_eq "exit status is 0" 0 "$RUN_RC"
    assert_output "fetches the models over https" "Updated alpha (127.0.0.1:$SERVER_PORT): 1 models (1 kept as-is)"
    assert_not_output "no fetch warning for alpha" "Failed to fetch models from alpha"
}

test_https_rejects_untrusted_certificate() {
    [ "$HAVE_OPENSSL" = 1 ] || { skip "openssl is not installed"; return 0; }
    start_tls_server "$TOKEN" "new-model" || return 1
    write_config "$(v2_config "https://127.0.0.1:$SERVER_PORT/v1" '{"kept-model":{}}')"
    write_auth "alpha=$TOKEN"

    run_update

    assert_eq "exit status is 0" 0 "$RUN_RC"
    assert_output "says the certificate is not trusted" \
        "Failed to fetch models from alpha (127.0.0.1:$SERVER_PORT): TLS certificate not trusted"
    assert_eq "models are left untouched" '{"kept-model":{}}' "$(alpha_models)"
}

test_keeps_baseurl_path_prefix() {
    SERVER_PATHS="/api/v1/models"
    start_server "$TOKEN" "kept-model" || return 1
    write_config "$(v2_config "http://127.0.0.1:$SERVER_PORT/api/v1/" '{"kept-model":{}}')"
    write_auth "alpha=$TOKEN"

    run_update

    assert_eq "exit status is 0" 0 "$RUN_RC"
    assert_output "requests <baseURL>/models, keeping the path prefix" "Updated alpha (127.0.0.1:$SERVER_PORT): 1 models (1 kept as-is)"
    assert_not_output "does not fall back to /v1/models" "HTTP status 404"
}

test_baseurl_without_scheme_defaults_to_http() {
    start_server "$TOKEN" "kept-model" || return 1
    write_config "$(v2_config "127.0.0.1:$SERVER_PORT/v1" '{"kept-model":{}}')"
    write_auth "alpha=$TOKEN"

    run_update

    assert_eq "exit status is 0" 0 "$RUN_RC"
    assert_output "treats a scheme-less baseURL as http" "Updated alpha (127.0.0.1:$SERVER_PORT): 1 models (1 kept as-is)"
}

run_test "--help prints usage and exits 0" test_help
run_test "finds providers in a V2 config and reads settings.baseURL" test_finds_v2_providers
run_test "keeps customizations, adds new models, removes stale ones" test_merges_models
run_test "rewrites only providers.<id>.models" test_touches_only_provider_models
run_test "--dry-run reports without writing" test_dry_run_writes_nothing
run_test "skips a provider that has no API key" test_skips_provider_without_key
run_test "skips a provider whose backend rejects the key" test_reports_fetch_failures
run_test "--direct keeps raw model ids" test_direct_mode_keeps_raw_ids
run_test "honours an https baseURL" test_https_baseurl
run_test "refuses an HTTPS endpoint whose certificate is not trusted" test_https_rejects_untrusted_certificate
run_test "keeps the path prefix of a baseURL" test_keeps_baseurl_path_prefix
run_test "treats a baseURL without a scheme as http" test_baseurl_without_scheme_defaults_to_http

echo ""
if [ "$FAIL_COUNT" -eq 0 ]; then
    echo "All tests passed ($PASS_COUNT assertions, $SKIP_COUNT skipped)."
else
    echo "$FAIL_COUNT assertion(s) failed, $PASS_COUNT passed, $SKIP_COUNT skipped."
fi
[ "$FAIL_COUNT" -eq 0 ]
