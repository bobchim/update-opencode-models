#!/bin/bash

# =============================================================================
# OpenCode Model Updater
# Updates opencode.json with available models from OpenAI-compatible API backends
#
# opencode.json comes in two shapes and OpenCode V2 accepts both. The script
# detects which one is in use and reads/writes that shape; it never converts
# the config from one shape to the other.
#   v2 (native):  top-level "providers", endpoint providers.<id>.settings.baseURL,
#                 model entries use "capabilities" and "limit"
#   v1 (legacy):  top-level "provider",  endpoint provider.<id>.options.baseURL,
#                 model entries use flat per-tool booleans and "limit"
#
# Merge behavior (user customizations are preserved):
#   - Models still present on the server keep their existing config entry as-is
#     (custom limits, reasoningEffort, etc. are not overwritten); --refresh-limits
#     re-syncs their limit.context / limit.output from detection
#   - Models new to the server are added with the default MODEL_CONFIG, with
#     context/output limits detected from the gateway's model list and models.dev
#   - Models no longer returned by the server are removed from the config
# =============================================================================

# -----------------------------------------------------------------------------
# Configuration Variables - Modify these values as needed
# -----------------------------------------------------------------------------

# OpenCode's own config file
CONFIG_FILE="$HOME/.config/opencode/opencode.json"
# OpenCode's credential store (SQLite). OPENCODE_DB overrides the location,
# as it does for OpenCode itself.
OPENCODE_DB="${OPENCODE_DB:-$HOME/.local/share/opencode/opencode.db}"

# An inline "{env:NAME}" credential template in opencode.json. The regex is
# kept in a variable because bash 3.2 cannot parse it inline in [[ =~ ]].
ENV_TEMPLATE_RE='^\{env:([A-Za-z_][A-Za-z0-9_]*)\}$'

TEMP_FILE="/tmp/opencode_updated_$$.json"
BACKUP_FILE="/tmp/opencode_backup_$(date +%Y%m%d_%H%M%S).json"

# Max seconds to wait for a provider's /v1/models response. Some backends
# take ~10s to answer, so this must be comfortably above that.
FETCH_TIMEOUT=30

# Context/output limits for models new to a provider, shared by both shapes so
# they are tuned in one place.
MODEL_LIMITS='{"context":262144,"output":128000}'

# Default config for models new to a provider, V2 shape. V2 has no per-model
# switches for individual tools (skill, task, webfetch, ...): capabilities.tools
# is the only tool-related model field.
MODEL_CONFIG_V2='{"capabilities":{"tools":true},"limit":'"$MODEL_LIMITS"'}'

# Default config for models new to a provider, V1 shape. Uses the flat
# per-tool booleans so new entries look like the ones already in a V1 config.
MODEL_CONFIG_V1='{"tools":true,"skill":true,"task":true,"lsp":true,"codesearch":true,"websearch":true,"webfetch":true,"limit":'"$MODEL_LIMITS"'}'

# Default config for the active shape; set by the main script once the config
# shape has been detected.
MODEL_CONFIG=""

# Which shape opencode.json uses: "v1" or "v2". Set by the main script via
# detect_config_shape; read by providers_root / baseurl_path / select_model_config.
CONFIG_SHAPE=""

# Limit detection. limit.context / limit.output for models new to a provider
# are taken from the first source that has them: the gateway's /v1/models
# fields (context_length or max_input_tokens, max_output_tokens), then the
# models.dev index keyed by the id's upstream prefix (see
# MODELS_DEV_PROVIDER_MAP). Undetected fields fall back to MODEL_LIMITS.
MODELS_DEV_URL="https://models.dev/api.json"
MODELS_DEV_CACHE_FILE="/tmp/opencode_models_dev.json"
MODELS_DEV_CACHE_TTL=86400        # seconds the cached index stays fresh (24h)
MODELS_DEV_TIMEOUT=30             # seconds to wait for the index download

# Gateway model-id prefix -> models.dev provider id, one "prefix=provider" per
# line. Prefixes not listed are normalized (dots removed, lower-case, other
# runs of non-alphanumerics -> "-") and tried as a provider id.
MODELS_DEV_PROVIDER_MAP="Z.ai Coding Plan=zai
deepseek=deepseek"

# Mode flags (populated by parse_args)
DIRECT_MODE=false
DRY_RUN=false
REFRESH_LIMITS=false

USAGE="Usage: $(basename "$0") [--direct] [--refresh-limits] [--dry-run] [--help]

Updates opencode.json with models fetched from each provider's baseURL.

Modes:
  (default)  Strip the provider prefix from each model id (everything before
             and including the first '/', e.g. gateway/Model -> Model) and
             deduplicate model names per provider (within each provider's own
             model list). Use this when each provider is an independent backend
             that may return prefixed model ids.
   --direct   Previous behavior: fetch raw model ids as returned by the server,
              no stripping, no deduplication.

Behavior:
   Model entries that already exist in opencode.json are kept as-is, so user
   customizations (reasoningEffort, context/output limits, etc.) are never
   overwritten. Only models new to the provider get the default config, and
   models that no longer exist on the provider are removed.

   Limits: limit.context and limit.output of new models are detected from, in
   order, the gateway's /v1/models fields (context_length or max_input_tokens,
   max_output_tokens) and the models.dev index keyed by the model id's
   upstream prefix (MODELS_DEV_PROVIDER_MAP). Undetected fields fall back to
   MODEL_LIMITS. Existing entries are only touched by --refresh-limits.

Options:
   --refresh-limits  Also re-sync limit.context / limit.output of models that
              already exist in the config, from the same detection. Combine
              with --dry-run to preview every change first.
  --dry-run  Compute and print what would change, but do not write to the
             config file (no backup is created either).
  --help     Show this help and exit.
"

# -----------------------------------------------------------------------------
# Helper Functions
# -----------------------------------------------------------------------------

log_info() {
    echo "[INFO] $1"
}

log_ok() {
    echo "[OK] $1"
}

log_warn() {
    echo "[WARN] $1"
}

check_dependencies() {
    if ! command -v curl &> /dev/null; then
        log_warn "curl is required but not installed"
        return 1
    fi

    if ! command -v jq &> /dev/null; then
        log_warn "jq is required but not installed"
        return 1
    fi

    return 0
}

# Parse command-line arguments into the global mode flags.
# Exits the script on --help or an unknown flag.
parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --direct)
                DIRECT_MODE=true
                shift
                ;;
            --dry-run)
                DRY_RUN=true
                shift
                ;;
            --refresh-limits)
                REFRESH_LIMITS=true
                shift
                ;;
            --help|-h)
                echo "$USAGE"
                exit 0
                ;;
            *)
                echo "[ERROR] Unknown option: $1" >&2
                echo "$USAGE" >&2
                exit 2
                ;;
        esac
    done
}

# Detect which provider shape opencode.json uses.
# Prints "v2" when the top-level "providers" map has entries, "v1" when the
# (deprecated but accepted) top-level "provider" map has entries, else "".
# V2 wins when both are present, since it is the native key.
detect_config_shape() {
    local config_file="$1"

    if [ ! -f "$config_file" ]; then
        echo ""
        return
    fi

    local v2_count=0 v1_count=0
    v2_count=$(jq -r '(.providers // {}) | length' "$config_file" 2>/dev/null) || v2_count=0
    v1_count=$(jq -r '(.provider // {}) | length' "$config_file" 2>/dev/null) || v1_count=0

    if [ "$v2_count" -gt 0 ] 2>/dev/null; then
        echo "v2"
    elif [ "$v1_count" -gt 0 ] 2>/dev/null; then
        echo "v1"
    else
        echo ""
    fi
}

# jq path of the providers map for the active shape, e.g. ".providers".
providers_root() {
    case "$CONFIG_SHAPE" in
        v1) echo ".provider" ;;
        *)  echo ".providers" ;;
    esac
}

# jq path, relative to a provider object, of the settings object for the
# active shape: "options" (V1) or "settings" (V2).
settings_path() {
    case "$CONFIG_SHAPE" in
        v1) echo "options" ;;
        *)  echo "settings" ;;
    esac
}

# jq path, relative to a provider object, of the endpoint URL for the active
# shape, e.g. "options.baseURL" (V1) or "settings.baseURL" (V2).
baseurl_path() {
    echo "$(settings_path).baseURL"
}

# Default model config matching the active shape.
select_model_config() {
    case "$CONFIG_SHAPE" in
        v1) echo "$MODEL_CONFIG_V1" ;;
        *)  echo "$MODEL_CONFIG_V2" ;;
    esac
}

# One-line description of the active shape, for logs.
describe_config_shape() {
    case "$CONFIG_SHAPE" in
        v1) echo "v1 (provider.<id>.options.baseURL)" ;;
        v2) echo "v2 (providers.<id>.settings.baseURL)" ;;
        *)  echo "unknown" ;;
    esac
}

# Get list of providers from opencode.json, from whichever map the active
# shape uses.
get_providers_from_config() {
    local config_file="$1"

    if [ ! -f "$config_file" ]; then
        echo ""
        return
    fi

    local root
    root=$(providers_root)

    # Check if provider key exists and is not empty
    local providers
    providers=$(jq -r "$root"' // {} | keys[]' "$config_file" 2>/dev/null) || true

    echo "$providers"
}

# Get the API key for a provider the way OpenCode resolves it: the credential
# OpenCode stored (opencode auth login), then the first set environment
# variable among the provider's "env" names, then the inline apiKey of the
# active shape (settings.apiKey for V2, options.apiKey for V1). An inline
# "{env:NAME}" value is expanded from the environment.
# Sets API_KEY (empty when none is found) and KEY_LOOKED_IN, a description of
# the places checked, in the caller's shell.
get_api_key() {
    local provider="$1"
    local config_file="${2:-}"
    local key=""
    local root name

    API_KEY=""
    KEY_LOOKED_IN=""

    if command -v sqlite3 &> /dev/null && [ -f "$OPENCODE_DB" ]; then
        KEY_LOOKED_IN="$OPENCODE_DB"
        key=$(sqlite3 -readonly "$OPENCODE_DB" "
            SELECT CASE WHEN json_valid(value) THEN json_extract(value, '\$.key') ELSE value END
            FROM credential
            WHERE integration_id = '${provider//\'/\'\'}' AND active = 1
            LIMIT 1" 2>/dev/null) || key=""
    fi

    if [ -z "$key" ] && [ -f "$config_file" ]; then
        root=$(providers_root)
        KEY_LOOKED_IN="${KEY_LOOKED_IN:+$KEY_LOOKED_IN, }the provider's env list and $(settings_path).apiKey"

        while [ -z "$key" ] && IFS= read -r name; do
            case "$name" in
                ""|[0-9]*|*[!A-Za-z0-9_]*) continue ;;
            esac
            key="${!name:-}"
        done <<< "$(jq -r "$root.\"$provider\".env[]? // empty" "$config_file" 2>/dev/null)"

        if [ -z "$key" ]; then
            key=$(jq -r "$root.\"$provider\".$(settings_path).apiKey // \"\" " "$config_file" 2>/dev/null) || true
            # An inline "{env:NAME}" is expanded from the environment; a NAME
            # that is not a shell variable name yields no key.
            case "$key" in
                "{env:"*"}")
                    if [[ "$key" =~ $ENV_TEMPLATE_RE ]]; then
                        name="${BASH_REMATCH[1]}"
                        key="${!name:-}"
                    else
                        key=""
                    fi
                    ;;
            esac
        fi
    fi

    API_KEY="$key"
}

# Short host[:port] label for a baseURL, used in log lines only. The request
# itself is built from the full baseURL (see models_url).
# Input: http://192.0.2.10:8888/v1 -> Output: 192.0.2.10:8888
extract_host_port() {
    local url="$1"

    # Remove protocol (http:// or https://)
    local without_protocol
    without_protocol=$(echo "$url" | sed -E 's|^https?://||')

    # Remove /v1 or /v1/ suffix and anything after
    local host_port
    host_port=$(echo "$without_protocol" | sed -E 's|/v1/*$||' | cut -d'/' -f1)

    echo "$host_port"
}

# Get baseURL for a provider from opencode.json, from the key the active shape uses
get_baseurl() {
    local config_file="$1"
    local provider="$2"
    local root baseurl
    root=$(providers_root)
    baseurl=$(baseurl_path)

    jq -r "$root.\"$provider\".$baseurl // \"\" " "$config_file" 2>/dev/null || echo ""
}

# Build the URL of a provider's OpenAI-compatible model list from its baseURL.
# The scheme and any path prefix are kept exactly as configured, because that
# is the endpoint OpenCode itself talks to. A baseURL without a scheme is
# treated as http, as earlier versions of this script did.
models_url() {
    local url="$1"

    case "$url" in
        http://*|https://*) ;;
        *) url="http://$url" ;;
    esac

    echo "${url%/}/models"
}

# Get existing models for a provider from config
get_existing_models() {
    local config_file="$1"
    local provider="$2"
    local root
    root=$(providers_root)

    jq -r "$root.\"$provider\".models | keys[] // \"\" " "$config_file" 2>/dev/null || true
}

# Remove the provider prefix from a model id by stripping everything before
# and including the first '/'. Models without a '/' are returned unchanged.
strip_prefix() {
    local model="$1"

    case "$model" in
        */*)
            echo "${model#*/}"
            ;;
        *)
            echo "$model"
            ;;
    esac
}

# Normalize a newline-separated list of model ids by stripping the prefix from
# each entry. Used so the diff against existing config entries is fair even if
# the config still contains prefixed names from a previous (pre-migration) run.
normalize_model_list() {
    local models="$1"
    local out=""
    local base

    while IFS= read -r model; do
        [ -z "$model" ] && continue
        base=$(strip_prefix "$model")
        out="${out:+$out$'\n'}$base"
    done <<< "$models"

    echo "$out"
}

# Print each non-empty line of a multi-line string with the given prefix.
log_lines() {
    local text="$1"
    local prefix="$2"
    local line

    while IFS= read -r line; do
        [ -z "$line" ] && continue
        echo "$prefix$line"
    done <<< "$text"
}

# Normalize a gateway model-id prefix into a candidate models.dev provider id:
# dots removed, lower-cased, runs of other non-alphanumerics collapsed to "-".
normalize_provider_id() {
    local prefix="$1"

    echo "$prefix" | sed -E 's/[.]//g' | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//'
}

# models.dev provider id for a gateway model-id prefix: MODELS_DEV_PROVIDER_MAP
# decides when it lists the prefix, otherwise the normalized prefix is used.
models_dev_provider_for() {
    local prefix="$1"
    local line

    while IFS= read -r line; do
        [ -z "$line" ] && continue
        case "$line" in
            "$prefix="*)
                echo "${line#*=}"
                return
                ;;
        esac
    done <<< "$MODELS_DEV_PROVIDER_MAP"

    normalize_provider_id "$prefix"
}

# Build { prefix: models.dev provider id } for every distinct prefix found in
# the gateway's model entries (the part before the first '/' of each id).
prefix_provider_map_json() {
    local entries_json="$1"
    local out="{}" prefix

    while IFS= read -r prefix; do
        [ -z "$prefix" ] && continue
        out=$(jq -cn --arg json "$out" --arg k "$prefix" --arg v "$(models_dev_provider_for "$prefix")" \
            '($json | fromjson) + {($k): $v}')
    done <<< "$(jq -r '.[] | .id | select(contains("/")) | split("/")[0]' <<< "$entries_json" 2>/dev/null | sort -u)"

    echo "$out"
}

# Make the models.dev index available as MODELS_DEV_INDEX: a flat
# { "provider/model": {context, output} } object with lower-case keys, built
# from a cached copy of MODELS_DEV_URL younger than MODELS_DEV_CACHE_TTL.
# Sets MODELS_DEV_INDEX to "" when the index cannot be obtained, in which
# case limit detection relies on the gateway fields only.
load_models_dev_index() {
    MODELS_DEV_INDEX=""

    local cache_ok=false age=0
    if [ -f "$MODELS_DEV_CACHE_FILE" ]; then
        age=$(( $(date +%s) - $(stat -f %m "$MODELS_DEV_CACHE_FILE" 2>/dev/null || stat -c %Y "$MODELS_DEV_CACHE_FILE") ))
        if [ "$age" -le "$MODELS_DEV_CACHE_TTL" ]; then
            cache_ok=true
        fi
    fi

    if [ "$cache_ok" = false ]; then
        log_info "Downloading models.dev index (cached for $((MODELS_DEV_CACHE_TTL / 3600))h in $MODELS_DEV_CACHE_FILE)..."
        local tmp="/tmp/opencode_models_dev_$$.json"
        if ! curl -s --max-time "$MODELS_DEV_TIMEOUT" -o "$tmp" "$MODELS_DEV_URL" \
           || ! jq -e 'type == "object"' "$tmp" >/dev/null 2>&1; then
            rm -f "$tmp"
            log_warn "Could not fetch the models.dev index - detecting limits from the gateway fields only"
            return 0
        fi
        mv -f "$tmp" "$MODELS_DEV_CACHE_FILE"
    fi

    MODELS_DEV_INDEX=$(jq -c '
        reduce (to_entries[] | select(.value | type == "object")
                | .key as $p
                | (.value.models | if type == "object" then . else {} end) | to_entries[]
                | select(.value | type == "object") | select(.value.limit.context? != null)
                | {key: "\($p | ascii_downcase)/\(.key | ascii_downcase)",
                   value: {context: .value.limit.context, output: .value.limit.output}}) as $e
            ({}; .[$e.key] = $e.value)
    ' "$MODELS_DEV_CACHE_FILE" 2>/dev/null) || MODELS_DEV_INDEX=""
}

# Detect context/output limits for a provider's final model names.
#   entries_json: the gateway's model entries ([{id, context_length,
#                 max_input_tokens, max_output_tokens}, ...])
#   models:       the final newline-separated names after strip / dedup
#   strip:        "true" when names are the ids minus their prefix
# Prints { name: {context, output, source: {context, output}} }. A null field
# has no detected value and keeps the existing/default limit. Each field comes
# from the first source that has it: gateway fields, then models.dev keyed by
# the id's prefix (MODELS_DEV_PROVIDER_MAP) and base name. When several
# entries collapse onto one name the first one with a value wins (server order).
detect_model_limits() {
    local entries_json="$1"
    local models="$2"
    local strip="$3"

    local names_json prefix_json index_json
    names_json=$(printf '%s\n' "$models" | jq -R 'select(length > 0)' | jq -s .)
    prefix_json=$(prefix_provider_map_json "$entries_json")
    index_json="${MODELS_DEV_INDEX:-}"
    [ -n "$index_json" ] || index_json="{}"

    jq -cn --argjson entries "$entries_json" --argjson names "$names_json" --argjson strip "$strip" \
          --argjson pmap "$prefix_json" --argjson index "$index_json" '
        def base: if contains("/") then .[index("/") + 1:] else . end;
        def name: if $strip then base else . end;
        def gctx: [.context_length, .max_input_tokens] | map(select(type == "number")) | .[0] // null;
        def gout: .max_output_tokens | if type == "number" then . else null end;
        def blank: {context: null, output: null, source: {context: null, output: null}};
        def setctx($v; $s): if .context == null and $v != null then .context = $v | .source.context = $s else . end;
        def setout($v; $s): if .output == null and $v != null then .output = $v | .source.output = $s else . end;
        (reduce $entries[] as $e ({};
            ($e.id | name) as $n
            | .[$n] = ((.[$n] // blank) | setctx($e | gctx; "gateway") | setout($e | gout; "gateway")))) as $g
        | (reduce $entries[] as $e ($g;
            ($e.id | name) as $n
            | ($e.id | base | ascii_downcase) as $b
            | (if ($e.id | contains("/")) then ($e.id | split("/")[0]) else null end) as $p
            | (if $p == null then null
               else $index["\($pmap[$p] // ($p | ascii_downcase))/\($b)"] end) as $md
            | .[$n] = ((.[$n] // blank)
                | setctx($md.context; "models.dev")
                | setout($md.output; "models.dev")))) as $detected
        | reduce $names[] as $n ({}; .[$n] = ($detected[$n] // blank))
    '
}

# Compact summary of where the detected limits of a set of names come from,
# e.g. "15 models.dev, 2 gateway, 2 default".
limits_summary() {
    local names="$1"
    local limits_json="$2"

    jq -rn --argjson limits "$limits_json" \
          --argjson names "$(printf '%s\n' "$names" | jq -R 'select(length > 0)' | jq -s .)" '
        [$names[] as $m | ($limits[$m] // {}) | (.source.context // .source.output // "default")]
        | group_by(.) | map("\(length) \(.[0])") | join(", ")
    '
}

# One line per EXISTING model whose limits detection would change, e.g.
# "glm-4.5: context 262144 -> 131072 (models.dev)". Fields with no detected
# value, or already equal to the detected one, are not listed.
limits_change_lines() {
    local existing_json="$1"
    local limits_json="$2"

    jq -r --argjson limits "$limits_json" '
        to_entries[] | select(.value | type == "object") | .key as $m
        | ($limits[$m] // {}) as $l
        | .value.limit as $cur
        | [ (if ($l.context != null and $l.context != ($cur.context? // null))
             then "context \($cur.context? // "unset") -> \($l.context) (\($l.source.context))" else empty end),
            (if ($l.output != null and $l.output != ($cur.output? // null))
             then "output \($cur.output? // "unset") -> \($l.output) (\($l.source.output))" else empty end) ]
        | select(length > 0) | "\($m): \(join(", "))"
    ' <<< "$existing_json"
}

# One line per NEW model describing the limits it will be added with.
new_limits_lines() {
    local added="$1"
    local limits_json="$2"

    jq -rn --argjson limits "$limits_json" \
          --argjson added "$(printf '%s\n' "$added" | jq -R 'select(length > 0)' | jq -s .)" '
        $added[] as $m | ($limits[$m] // {}) as $l
        | [ (if $l.context != null then "context \($l.context)" else empty end),
            (if $l.output != null then "output \($l.output)" else empty end) ] as $f
        | (if ($f | length) > 0
           then "\($f | join(", ")) (\($l.source.context // $l.source.output))"
           else "default" end) as $desc
        | "\($m): \($desc)"
    '
}

# Fetch models from an OpenAI-compatible API endpoint into FETCHED_MODELS.
# On failure, sets FETCH_ERROR to a human-readable reason and returns 1.
fetch_models_from_server() {
    local url="$1"
    local api_key="$2"
    local body_file="/tmp/models_fetch_$$.json"

    FETCHED_MODELS=""
    FETCHED_ENTRIES="[]"
    FETCH_ERROR=""

    if [ -z "$api_key" ]; then
        FETCH_ERROR="no API key"
        return 1
    fi

    local http_code
    local curl_exit=0
    http_code=$(curl -s --max-time "$FETCH_TIMEOUT" -o "$body_file" -w "%{http_code}" \
        "$url" \
        -H "accept: application/json" \
        -H "Authorization: Bearer $api_key") || curl_exit=$?

    if [ "$curl_exit" -eq 28 ]; then
        FETCH_ERROR="timed out after ${FETCH_TIMEOUT}s"
    elif [ "$curl_exit" -eq 60 ]; then
        FETCH_ERROR="TLS certificate not trusted (curl exit 60; add the CA to the system trust store or point curl at it via ~/.curlrc)"
    elif [ "$curl_exit" -ne 0 ]; then
        FETCH_ERROR="curl exited with code $curl_exit"
    elif [ "$http_code" != "200" ]; then
        FETCH_ERROR="HTTP status $http_code"
    elif [ ! -s "$body_file" ]; then
        FETCH_ERROR="empty response body"
    fi

    if [ -n "$FETCH_ERROR" ]; then
        rm -f "$body_file"
        return 1
    fi

    FETCHED_MODELS=$(jq -r '.data[].id' "$body_file" 2>/dev/null || true)

    # Per-entry limit fields for detection; "[]" disables it for this fetch.
    FETCHED_ENTRIES=$(jq -c '[.data[]? | {id, context_length, max_input_tokens, max_output_tokens}] | map(select(.id != null))' "$body_file" 2>/dev/null) || FETCHED_ENTRIES="[]"
    rm -f "$body_file"
}

# Get existing models for a provider from config as a JSON object.
# Prints "{}" when the provider or its models map is absent.
get_existing_models_json() {
    local config_file="$1"
    local provider="$2"
    local root
    root=$(providers_root)

    local result
    result=$(jq -c "$root.\"$provider\".models // {}" "$config_file" 2>/dev/null) || true

    if [ -z "$result" ]; then
        echo "{}"
    else
        echo "$result"
    fi
}

# Merge the fetched model list into the provider's existing models object so
# user customizations are preserved:
#   - models still present on the server keep their existing entry as-is
#     (with refresh="true", only their limit.context / limit.output are re-synced
#     from limits_json where a value was detected)
#   - models new to the server are added with the default model config, with
#     detected limits from limits_json ({ name: {context, output} }) applied
#   - models no longer returned by the server are removed
# When strip is "true" (default mode), a provider prefix ("prefix/Name") is
# stripped from BOTH the fetched ids and the existing config keys, and the
# fetched list is deduplicated (first occurrence wins, order preserved), so
# such entries migrate to the bare name while keeping their customizations.
merge_models_json() {
    local existing_json="$1"
    local models="$2"
    local model_config="$3"
    local strip="$4"
    local limits_json="${5:-}"
    local refresh="${6:-false}"
    [ -n "$limits_json" ] || limits_json="{}"

    local allowed_json
    allowed_json=$(printf '%s\n' "$models" | jq -R 'select(length > 0)' | jq -s .)

    jq -c --argjson allowed "$allowed_json" --argjson default "$model_config" --argjson strip "$strip" \
          --argjson limits "$limits_json" --argjson refresh "$refresh" '
        def strip1: if contains("/") then .[index("/") + 1:] else . end;
        def blank: {context: null, output: null};
        def with_limits($l):
            (if $l.context != null then .limit.context = $l.context else . end)
          | (if $l.output != null then .limit.output = $l.output else . end);
        (if type == "object" then . else {} end) as $base
        | (if $strip
           then $allowed | map(strip1) | reduce .[] as $m ([]; if index($m) then . else . + [$m] end)
           else $allowed
           end) as $names
        | (if $strip
           then $base | with_entries({key: (.key | strip1), value: .value})
           else $base
           end) as $normalized
        | ($normalized | with_entries(select(.key as $k | ($names | index($k)) != null))) as $kept
        | reduce $names[] as $m ($kept;
            if has($m) then
                (if $refresh then .[$m] |= with_limits($limits[$m] // blank) else . end)
            else
                . + {($m): ($default | with_limits($limits[$m] // blank))}
            end)
    ' <<< "$existing_json"
}

# Update a specific provider in the config file, in whichever map the active
# shape uses
update_provider_models() {
    local config_file="$1"
    local temp_file="$2"
    local provider="$3"
    local models_json="$4"
    local root
    root=$(providers_root)

    jq --arg p "$provider" --argjson m "$models_json" \
       "$root"'.[$p] = ('"$root"'[$p] | .models = $m)' \
       "$config_file" > "$temp_file"
}

# -----------------------------------------------------------------------------
# Main Script Logic
# -----------------------------------------------------------------------------

# Parse arguments first so --help works regardless of the environment.
parse_args "$@"

set -e

# Temp file holding the globally-seen set of base model names (default mode
# only). Uses a file rather than an associative array to stay bash-3.2
# compatible (macOS ships bash 3.2 as /bin/bash).
SEEN_FILE=$(mktemp)
trap 'rm -f "$SEEN_FILE"' EXIT

echo "=========================================="
echo "OpenCode Model Updater"
if [ "$DIRECT_MODE" = true ]; then
    echo "Mode: direct (raw model ids, no strip / no dedup)"
else
    echo "Mode: default (strip prefix, per-provider dedup)"
fi
if [ "$REFRESH_LIMITS" = true ]; then
    echo "Refresh limits: ON (existing models' limits re-synced from detection)"
fi
if [ "$DRY_RUN" = true ]; then
    echo "Dry-run: ON (no files will be written)"
fi
echo "=========================================="

# Check dependencies
if ! check_dependencies; then
    echo "[ERROR] Missing required dependencies (curl, jq)"
    exit 1
fi

# Step 1: Validate config file exists
if [ ! -f "$CONFIG_FILE" ]; then
    echo "[ERROR] Config file not found: $CONFIG_FILE"
    exit 1
fi

# Step 2: Detect the config shape, then list providers from it
# opencode.json is either V2 shape ("providers"/"settings") or V1 shape
# ("provider"/"options"); every jq path below depends on this, so it is the
# gate for "no providers" as well.
log_info "Detecting config shape..."
CONFIG_SHAPE=$(detect_config_shape "$CONFIG_FILE")

if [ -z "$CONFIG_SHAPE" ]; then
    echo "[ERROR] No providers found in config file (no entries under top-level \"providers\" or \"provider\")"
    exit 1
fi

log_ok "Config shape: $(describe_config_shape)"
MODEL_CONFIG=$(select_model_config)

log_info "Reading providers from config..."
PROVIDERS=$(get_providers_from_config "$CONFIG_FILE")

PROVIDER_COUNT=$(echo "$PROVIDERS" | wc -l | tr -d ' ')
log_info "Found $PROVIDER_COUNT provider(s) in config: $(echo "$PROVIDERS" | tr '\n' ', ' | sed 's/,$//')"

# Whether fetched ids are prefix-stripped (default mode) or used verbatim.
if [ "$DIRECT_MODE" = true ]; then STRIP=false; else STRIP=true; fi

# Limit detection consults the models.dev index once per run (cached).
load_models_dev_index

# API keys come from OpenCode's SQLite credential store.
if ! command -v sqlite3 &> /dev/null; then
    log_warn "sqlite3 not found - API keys can only come from the provider's env list or its inline apiKey"
fi

# Step 3: Create backup (skip in dry-run)
if [ "$DRY_RUN" = true ]; then
    log_info "Dry-run mode: skipping backup creation"
else
    cp "$CONFIG_FILE" "$BACKUP_FILE"
    log_info "Backup created: $BACKUP_FILE"
fi

# Working copy for incremental updates
WORKING_CONFIG="$CONFIG_FILE"

echo ""

# Step 4: Process each provider
while IFS= read -r provider; do
    [ -z "$provider" ] && continue

    # Get baseURL from config
    BASE_URL=$(get_baseurl "$CONFIG_FILE" "$provider")

    if [ -z "$BASE_URL" ]; then
        log_warn "No baseURL for $provider - skipped"
        continue
    fi

    # Short label for log lines, and the model-list URL built from the baseURL
    HOST_PORT=$(extract_host_port "$BASE_URL")
    MODELS_URL=$(models_url "$BASE_URL")

    # Get API key (OpenCode's credential database, then the provider's env list,
    # then the inline apiKey of the active shape). Sets API_KEY and KEY_LOOKED_IN.
    get_api_key "$provider" "$CONFIG_FILE"

    if [ -z "$API_KEY" ]; then
        log_warn "No API key for $provider (looked in ${KEY_LOOKED_IN:-nowhere}) - skipped"
        continue
    fi

    # Fetch models from server (FETCH_ERROR holds the reason on failure)
    if ! fetch_models_from_server "$MODELS_URL" "$API_KEY"; then
        log_warn "Failed to fetch models from $provider ($HOST_PORT): ${FETCH_ERROR:-unknown error} - skipped"
        continue
    fi
    RAW_MODELS="$FETCHED_MODELS"
    RAW_ENTRIES="$FETCHED_ENTRIES"

    # Process fetched models according to the active mode.
    PROCESSED_MODELS=""
    if [ "$DIRECT_MODE" = true ]; then
        # Direct mode: use raw ids verbatim (previous behavior).
        PROCESSED_MODELS="$RAW_MODELS"
    else
        # Default mode: strip prefix and deduplicate per provider (each
        # provider is an independent backend, so no cross-provider dedup).
        # Reset the seen-file so dedup is scoped to this provider only.
        : > "$SEEN_FILE"
        DEDUPED=""
        while IFS= read -r model; do
            [ -z "$model" ] && continue
            base=$(strip_prefix "$model")

            # Skip duplicates within this provider's own model list.
            if grep -qxF "$base" "$SEEN_FILE" 2>/dev/null; then
                continue
            fi

            printf '%s\n' "$base" >> "$SEEN_FILE"
            DEDUPED="${DEDUPED:+$DEDUPED$'\n'}$base"
        done <<< "$RAW_MODELS"
        PROCESSED_MODELS="$DEDUPED"
    fi

    if [ -z "$PROCESSED_MODELS" ]; then
        log_warn "No new models to add for $provider ($HOST_PORT) - skipped"
        continue
    fi

    # Detect context/output limits for every name (gateway fields, then
    # models.dev). Applied to new models always; to existing ones only with
    # --refresh-limits.
    if ! LIMITS_JSON=$(detect_model_limits "$RAW_ENTRIES" "$PROCESSED_MODELS" "$STRIP"); then
        log_warn "Limit detection failed for $provider - falling back to the default limits"
        LIMITS_JSON="{}"
    fi

    # Get existing models before update for comparison (read from original config)
    EXISTING_MODELS=$(get_existing_models "$CONFIG_FILE" "$provider")

    # In default mode, normalize existing entries too so the diff is fair even
    # if the config still holds prefixed names from a previous run.
    if [ "$DIRECT_MODE" = false ]; then
        EXISTING_MODELS=$(normalize_model_list "$EXISTING_MODELS")
    fi

    # Calculate added and removed models
    NEW_COUNT=0
    ADDED_COUNT=0
    ADDED=""
    ADDED_LIST=""
    REMOVED=""

    while IFS= read -r model; do
        [ -z "$model" ] && continue

        # Check if this new model exists in the original config
        if echo "$EXISTING_MODELS" | grep -qxF "$model"; then
            :  # Model still exists, no change
        else
            ADDED="${ADDED:+$ADDED, }$model"
            ADDED_LIST="${ADDED_LIST:+$ADDED_LIST$'\n'}$model"
            ADDED_COUNT=$((ADDED_COUNT + 1))
        fi
        NEW_COUNT=$((NEW_COUNT + 1))
    done <<< "$PROCESSED_MODELS"

    # Check for removed models (exist in original but not in new)
    while IFS= read -r model; do
        [ -z "$model" ] && continue

        if echo "$PROCESSED_MODELS" | grep -qxF "$model"; then
            :  # Model still exists
        else
            REMOVED="${REMOVED:+$REMOVED, }$model"
        fi
    done <<< "$EXISTING_MODELS"

    # Build the log message
    LOG_MSG="Updated $provider ($HOST_PORT): $NEW_COUNT models ($((NEW_COUNT - ADDED_COUNT)) kept as-is)"
    if [ -n "$ADDED" ]; then
        LOG_MSG="$LOG_MSG (+ added: $ADDED)"
    fi
    if [ -n "$REMOVED" ]; then
        LOG_MSG="$LOG_MSG (- removed: $REMOVED)"
    fi

    # Limit reporting: what new models get, and what --refresh-limits changes.
    EXISTING_MODELS_JSON=$(get_existing_models_json "$CONFIG_FILE" "$provider")
    REFRESH_LINES=$(limits_change_lines "$EXISTING_MODELS_JSON" "$LIMITS_JSON" || true)
    REFRESH_COUNT=$(printf '%s\n' "$REFRESH_LINES" | grep -c . || true)
    NEW_LIMIT_LINES=$(new_limits_lines "$ADDED_LIST" "$LIMITS_JSON" || true)
    if [ "$ADDED_COUNT" -gt 0 ]; then
        LOG_MSG="$LOG_MSG; limits: $(limits_summary "$ADDED_LIST" "$LIMITS_JSON")"
    fi
    if [ "$REFRESH_LIMITS" = true ] && [ "$REFRESH_COUNT" -gt 0 ]; then
        LOG_MSG="$LOG_MSG; limits refreshed on $REFRESH_COUNT model(s)"
    fi

    # Build the new models object by merging the fetched list with the existing
    # one: entries for models still on the server are preserved untouched (user
    # customizations survive; only their limits change with --refresh-limits),
    # new models get the default config with detected limits, and models
    # deleted on the provider side are dropped.
    MODELS_JSON=$(merge_models_json "$EXISTING_MODELS_JSON" "$PROCESSED_MODELS" "$MODEL_CONFIG" "$STRIP" "$LIMITS_JSON" "$REFRESH_LIMITS")

    # Dry-run: report only, do not touch the config.
    if [ "$DRY_RUN" = true ]; then
        log_info "[DRY-RUN] $LOG_MSG"
        if [ "$REFRESH_LIMITS" = true ] && [ -n "$REFRESH_LINES" ]; then
            log_info "[DRY-RUN] --refresh-limits would change:"
            log_lines "$REFRESH_LINES" "[DRY-RUN]   "
        fi
        if [ -n "$NEW_LIMIT_LINES" ]; then
            log_info "[DRY-RUN] new models would be added with:"
            log_lines "$NEW_LIMIT_LINES" "[DRY-RUN]   "
        fi
        continue
    fi

    # Update config file (work on a copy to preserve other providers)
    TEMP_UPDATE="/tmp/opencode_provider_$$.json"
    if update_provider_models "$WORKING_CONFIG" "$TEMP_UPDATE" "$provider" "$MODELS_JSON"; then
        mv "$TEMP_UPDATE" "$WORKING_CONFIG"
        log_ok "$LOG_MSG"
    else
        rm -f "$TEMP_UPDATE"
        log_warn "Failed to update $provider"
    fi

done <<< "$PROVIDERS"

# Step 5: Move working config back to original location (if different)
if [ "$DRY_RUN" = false ] && [ "$WORKING_CONFIG" != "$CONFIG_FILE" ]; then
    mv "$WORKING_CONFIG" "$CONFIG_FILE"
fi

echo ""
echo "=========================================="
echo "Update Complete!"
echo "=========================================="
if [ "$DRY_RUN" = false ]; then
    echo "Backup saved to: $BACKUP_FILE"
else
    echo "Dry-run: no changes were written"
fi
