#!/bin/bash

# =============================================================================
# OpenCode First-Time Setup
# Prepares ~/.config/opencode/opencode.json on a new machine. Asks for the
# provider name and server address (defaults: boilerx, 10.31.10.50:8000), then:
#   - no config file yet          -> writes the default config below, including
#                                    the provider with an empty model list
#   - config exists, no such provider -> adds ONLY that provider; everything
#                                    else in the file is left untouched
#   - provider already configured -> asks whether to replace ONLY its address
#                                    (baseURL); the models, key and every other
#                                    setting of the entry are kept (checked under
#                                    "provider" and "providers")
#   - after creating the config or adding the provider, runs
#     "opencode auth login <provider>" so OpenCode prompts for the API key
#     itself and stores it in its credential database, where update.sh reads
#     it from.
# Run update.sh afterwards to fill in the provider's model list.
# =============================================================================

# -----------------------------------------------------------------------------
# Configuration Variables - Modify these values as needed
# -----------------------------------------------------------------------------

CONFIG_FILE="$HOME/.config/opencode/opencode.json"
CONFIG_DIR=$(dirname "$CONFIG_FILE")
BACKUP_DIR="/tmp"

# Defaults offered when the prompts below are answered with Enter.
DEFAULT_PROVIDER_NAME="boilerx"
DEFAULT_PROVIDER_ADDRESS="10.31.10.50:8000"
PROVIDER_NPM="@ai-sdk/openai-compatible"

# Set from the prompts in the main script (the defaults in --dry-run).
PROVIDER_NAME=""
PROVIDER_BASE_URL=""

# Default config written when no config file exists yet. The "provider" map is
# filled in from the variables above; the model list is left empty for
# update.sh. This is the V1 ("provider" / "options") shape.
DEFAULT_CONFIG='{
  "$schema": "https://opencode.ai/config.json",
  "autoupdate": true,
  "permission": {
    "*": "ask",
    "read": "allow",
    "edit": "allow",
    "glob": "allow",
    "grep": "allow",
    "list": "allow",
    "todoread": "allow",
    "todowrite": "allow",
    "bash": {
      "*": "allow",
      "ls*": "allow",
      "cat*": "allow",
      "grep*": "allow",
      "find*": "allow",
      "head*": "allow",
      "echo*": "allow",
      "tree*": "allow",
      "sort*": "allow",
      "git*": "ask"
    },
    "skill": "allow",
    "task": {
      "*": "allow",
      "Explore*": "allow"
    },
    "lsp": "allow",
    "codesearch": "allow",
    "websearch": "allow",
    "webfetch": "allow",
    "doom_loop": "ask",
    "external_directory": "deny"
  },
  "provider": {}
}'

# Mode flags (populated by parse_args)
DRY_RUN=false

USAGE="Usage: $(basename "$0") [--dry-run] [--help]

First-time setup of opencode.json. Asks for the provider name and server
address (defaults: $DEFAULT_PROVIDER_NAME, $DEFAULT_PROVIDER_ADDRESS), writes
the default config when the file does not exist yet or adds only that provider
to an existing one, then runs \"opencode auth login <provider>\" so OpenCode
prompts for the API key and stores it in its credential database (where
update.sh reads it from). If the provider is already configured, it asks
whether to overwrite only its address; nothing else in an existing config is
ever modified.

Options:
  --dry-run  Print what would be written and run, using the default provider
             name and address, but do not prompt or touch any file.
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
            --dry-run)
                DRY_RUN=true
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

# Ask for a value, offering a default, and store it in the named global
# variable. An empty answer, or a non-interactive stdin (EOF), selects the
# default.
prompt_with_default() {
    local var="$1"
    local prompt="$2"
    local default="$3"
    local answer=""

    printf '%s' "$prompt"
    IFS= read -r answer || answer=""
    if [ -z "$answer" ]; then
        answer="$default"
    fi
    printf -v "$var" '%s' "$answer"
}

# Turn a typed server address into the provider's baseURL: an address without
# a scheme gets http://, and /v1 is appended unless the path already ends with it.
#   10.31.10.50:8000              -> http://10.31.10.50:8000/v1
#   https://gw.example.com        -> https://gw.example.com/v1
#   https://gw.example.com/api/v1 -> https://gw.example.com/api/v1
normalize_base_url() {
    local address="$1"

    address="${address%/}"
    case "$address" in
        http://*|https://*) ;;
        *) address="http://$address" ;;
    esac
    case "$address" in
        */v1) ;;
        *) address="$address/v1" ;;
    esac

    echo "$address"
}

# Hand the API key to OpenCode itself: "opencode auth login" prompts for it and
# stores it in OpenCode's credential database, which is also where update.sh
# reads it from.
run_auth_login() {
    if ! command -v opencode &> /dev/null; then
        log_warn "opencode not found - once it is installed, run: opencode auth login $PROVIDER_NAME"
        return 0
    fi

    log_info "Starting opencode auth login for $PROVIDER_NAME - enter the API key when prompted"
    if opencode auth login "$PROVIDER_NAME"; then
        log_ok "API key stored for $PROVIDER_NAME"
    else
        log_warn "opencode auth login did not complete - run it yourself: opencode auth login $PROVIDER_NAME"
    fi
}

# The provider entry this script adds, in the V1 "provider.<id>" shape used by
# DEFAULT_CONFIG, with an empty model list.
provider_json() {
    jq -cn --arg name "$PROVIDER_NAME" --arg npm "$PROVIDER_NPM" --arg url "$PROVIDER_BASE_URL" \
        '{npm: $npm, name: $name, options: {baseURL: $url}, models: {}}'
}

# Return 0 when PROVIDER_NAME is configured under either provider map.
provider_configured() {
    local config_file="$1"

    jq -e --arg name "$PROVIDER_NAME" \
        '(.provider[$name] // .providers[$name]) != null' "$config_file" >/dev/null 2>&1
}

# Print the config read from stdin with PROVIDER_NAME added under "provider".
# Every other key is passed through unchanged. Used for both the default
# config and an existing file.
with_provider() {
    jq --arg name "$PROVIDER_NAME" --argjson p "$(provider_json)" '.provider[$name] = $p'
}

# The provider's current baseURL, from whichever map holds it (V1 first).
get_provider_base_url() {
    local config_file="$1"

    jq -r --arg name "$PROVIDER_NAME" \
        '(.provider[$name].options.baseURL // .providers[$name].settings.baseURL) // ""' \
        "$config_file" 2>/dev/null || echo ""
}

# Print the config file with PROVIDER_NAME's baseURL replaced by url in every
# map that holds the provider (V1 options.baseURL, V2 settings.baseURL). The
# rest of the entry, and the rest of the file, is passed through unchanged.
overwrite_provider_base_url() {
    local config_file="$1"
    local url="$2"

    jq --arg name "$PROVIDER_NAME" --arg url "$url" '
        (if (.provider[$name]? // null) != null
         then .provider = (.provider | .[$name].options.baseURL = $url) else . end)
        | (if (.providers[$name]? // null) != null
           then .providers = (.providers | .[$name].settings.baseURL = $url) else . end)
    ' "$config_file"
}

# Ask a yes/no question on stdin and return 0 only for an explicit yes.
# Anything else, including an empty answer or a non-interactive stdin, is no.
confirm() {
    local answer=""

    printf '%s' "$1"
    IFS= read -r answer || answer=""
    case "$answer" in
        [yY]|[yY][eE][sS]) return 0 ;;
        *) return 1 ;;
    esac
}

# Write json to the config file atomically: write a sibling temp file, then
# rename it into place. An existing file keeps its mode; a new file is 0600.
write_config() {
    local json="$1"
    local tmp

    tmp=$(mktemp "$CONFIG_DIR/.opencode.json.XXXXXX") || return 1
    if [ -f "$CONFIG_FILE" ]; then
        cp -p "$CONFIG_FILE" "$tmp" || { rm -f "$tmp"; return 1; }
    fi
    printf '%s\n' "$json" > "$tmp" || { rm -f "$tmp"; return 1; }
    mv -f "$tmp" "$CONFIG_FILE"
}

# Back up the existing config, then replace it with json.
backup_and_write_config() {
    local json="$1"

    BACKUP_FILE="$BACKUP_DIR/opencode_backup_$(date +%Y%m%d_%H%M%S).json"
    cp "$CONFIG_FILE" "$BACKUP_FILE" || {
        echo "[ERROR] Could not back up $CONFIG_FILE - leaving it untouched"
        return 1
    }
    log_info "Backup created: $BACKUP_FILE"
    write_config "$json" || {
        echo "[ERROR] Failed to write $CONFIG_FILE (original backed up at $BACKUP_FILE)"
        return 1
    }
}

# -----------------------------------------------------------------------------
# Main Script Logic
# -----------------------------------------------------------------------------

# Parse arguments first so --help works regardless of the environment.
parse_args "$@"

set -e

echo "=========================================="
echo "OpenCode First-Time Setup"
if [ "$DRY_RUN" = true ]; then
    echo "Dry-run: ON (no files will be written)"
fi
echo "=========================================="

# Check dependencies
if ! check_dependencies; then
    echo "[ERROR] Missing required dependency: jq"
    exit 1
fi

# Ask for the provider (the defaults are used on Enter, and always in dry-run).
if [ "$DRY_RUN" = true ]; then
    PROVIDER_NAME="$DEFAULT_PROVIDER_NAME"
    PROVIDER_BASE_URL=$(normalize_base_url "$DEFAULT_PROVIDER_ADDRESS")
    log_info "[DRY-RUN] Would ask for the provider name [$DEFAULT_PROVIDER_NAME] and server address [$DEFAULT_PROVIDER_ADDRESS]"
else
    prompt_with_default PROVIDER_NAME "Provider name (opencode provider id) [$DEFAULT_PROVIDER_NAME]: " "$DEFAULT_PROVIDER_NAME"
    prompt_with_default PROVIDER_ADDRESS "Server address, host:port or URL [$DEFAULT_PROVIDER_ADDRESS]: " "$DEFAULT_PROVIDER_ADDRESS"
    PROVIDER_BASE_URL=$(normalize_base_url "$PROVIDER_ADDRESS")
fi

case "$PROVIDER_NAME" in
    ""|*[!A-Za-z0-9_-]*)
        echo "[ERROR] Provider name must not be empty and may only contain letters, digits, '-' and '_' (got: $PROVIDER_NAME)"
        exit 1
        ;;
esac
log_info "Provider $PROVIDER_NAME at $PROVIDER_BASE_URL"

NEW_CONFIG=""

if [ ! -f "$CONFIG_FILE" ]; then
    # First-time setup: write the default config with the provider added.
    log_info "No config file at $CONFIG_FILE"
    NEW_CONFIG=$(with_provider <<< "$DEFAULT_CONFIG") || {
        echo "[ERROR] Failed to build the default config"
        exit 1
    }

    if [ "$DRY_RUN" = true ]; then
        log_info "[DRY-RUN] Would create $CONFIG_FILE with the default config and provider $PROVIDER_NAME"
        echo "$NEW_CONFIG"
        log_info "[DRY-RUN] Would then run: opencode auth login $PROVIDER_NAME"
        exit 0
    fi

    mkdir -p "$CONFIG_DIR" || {
        echo "[ERROR] Cannot create directory $CONFIG_DIR"
        exit 1
    }
    write_config "$NEW_CONFIG" || {
        echo "[ERROR] Failed to write $CONFIG_FILE"
        exit 1
    }
    log_ok "Created $CONFIG_FILE with provider $PROVIDER_NAME ($PROVIDER_BASE_URL)"
else
    # An existing config is only ever added to, or the one provider's address
    # replaced; nothing else in it is rewritten.
    if ! jq -e 'type == "object"' "$CONFIG_FILE" >/dev/null 2>&1; then
        echo "[ERROR] $CONFIG_FILE is not a JSON object - leaving it untouched"
        exit 1
    fi

    if provider_configured "$CONFIG_FILE"; then
        # The provider exists: offer to point it at the new address, and change
        # nothing else. The stored API key does not depend on the address, so
        # opencode auth login is not run here.
        CURRENT_URL=$(get_provider_base_url "$CONFIG_FILE")
        CURRENT_LABEL="${CURRENT_URL:-<no baseURL>}"

        if [ "$CURRENT_URL" = "$PROVIDER_BASE_URL" ]; then
            log_ok "Provider $PROVIDER_NAME is already configured at $PROVIDER_BASE_URL - nothing to do"
            log_info "To set or replace its API key: opencode auth login $PROVIDER_NAME"
            exit 0
        fi

        if [ "$DRY_RUN" = true ]; then
            log_info "[DRY-RUN] Provider $PROVIDER_NAME is already configured at $CURRENT_LABEL"
            log_info "[DRY-RUN] Would ask whether to overwrite its address with $PROVIDER_BASE_URL (everything else kept)"
            exit 0
        fi

        if ! confirm "Provider $PROVIDER_NAME is already configured at $CURRENT_LABEL. Overwrite its address with $PROVIDER_BASE_URL? [y/N]: "; then
            echo ""
            log_ok "Keeping the existing configuration for $PROVIDER_NAME"
            log_info "To set or replace its API key: opencode auth login $PROVIDER_NAME"
            exit 0
        fi

        NEW_CONFIG=$(overwrite_provider_base_url "$CONFIG_FILE" "$PROVIDER_BASE_URL") || {
            echo "[ERROR] Failed to update the address of $PROVIDER_NAME"
            exit 1
        }
        backup_and_write_config "$NEW_CONFIG" || exit 1
        log_ok "Updated provider $PROVIDER_NAME address: $CURRENT_LABEL -> $PROVIDER_BASE_URL (everything else kept)"
        log_info "To set or replace its API key: opencode auth login $PROVIDER_NAME"
        exit 0
    fi

    log_info "Provider $PROVIDER_NAME not found in $CONFIG_FILE"
    NEW_CONFIG=$(with_provider < "$CONFIG_FILE") || {
        echo "[ERROR] Failed to merge the provider into $CONFIG_FILE"
        exit 1
    }

    if [ "$DRY_RUN" = true ]; then
        log_info "[DRY-RUN] Would add provider $PROVIDER_NAME to $CONFIG_FILE; everything else stays as-is"
        provider_json | jq .
        log_info "[DRY-RUN] Would then run: opencode auth login $PROVIDER_NAME"
        exit 0
    fi

    backup_and_write_config "$NEW_CONFIG" || exit 1
    log_ok "Added provider $PROVIDER_NAME ($PROVIDER_BASE_URL) to $CONFIG_FILE"
fi

# The config is in place; let OpenCode collect and store the API key.
run_auth_login

echo ""
echo "=========================================="
echo "Setup Complete!"
echo "=========================================="
echo "Next steps:"
echo "  Run $(dirname "$0")/update.sh to fill in the model list"
