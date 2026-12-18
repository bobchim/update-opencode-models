#!/bin/bash

# =============================================================================
# OpenCode First-Time Setup
# Prepares ~/.config/opencode/opencode.json on a new machine:
#   - no config file yet          -> writes the default config below, including
#                                    the "boilerx" provider with an empty model list
#   - config exists, no boilerx   -> adds ONLY the "boilerx" provider; everything
#                                    else in the file is left untouched
#   - boilerx already configured  -> does nothing; an existing entry is never
#                                    overwritten (checked under "provider" and
#                                    "providers")
# Run update.sh afterwards to fill in the provider's model list.
# =============================================================================

# -----------------------------------------------------------------------------
# Configuration Variables - Modify these values as needed
# -----------------------------------------------------------------------------

CONFIG_FILE="$HOME/.config/opencode/opencode.json"
CONFIG_DIR=$(dirname "$CONFIG_FILE")
BACKUP_DIR="/tmp"

# The one provider this script adds.
PROVIDER_NAME="boilerx"
PROVIDER_NPM="@ai-sdk/openai-compatible"
PROVIDER_BASE_URL="http://10.31.10.50:8000/v1"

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

First-time setup of opencode.json. Writes the default config when the file does
not exist yet; otherwise adds the \"$PROVIDER_NAME\" provider ($PROVIDER_BASE_URL)
only if it is not configured yet. An existing $PROVIDER_NAME entry is never
overwritten, and nothing else in an existing config is modified.

Options:
  --dry-run  Print what would be written, but do not touch any file.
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
    # An existing config is only ever added to, never rewritten.
    if ! jq -e 'type == "object"' "$CONFIG_FILE" >/dev/null 2>&1; then
        echo "[ERROR] $CONFIG_FILE is not a JSON object - leaving it untouched"
        exit 1
    fi

    if provider_configured "$CONFIG_FILE"; then
        log_ok "Provider $PROVIDER_NAME is already configured in $CONFIG_FILE - nothing to do"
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
        exit 0
    fi

    BACKUP_FILE="$BACKUP_DIR/opencode_backup_$(date +%Y%m%d_%H%M%S).json"
    cp "$CONFIG_FILE" "$BACKUP_FILE" || {
        echo "[ERROR] Could not back up $CONFIG_FILE - leaving it untouched"
        exit 1
    }
    log_info "Backup created: $BACKUP_FILE"
    write_config "$NEW_CONFIG" || {
        echo "[ERROR] Failed to write $CONFIG_FILE (original backed up at $BACKUP_FILE)"
        exit 1
    }
    log_ok "Added provider $PROVIDER_NAME ($PROVIDER_BASE_URL) to $CONFIG_FILE"
fi

echo ""
echo "=========================================="
echo "Setup Complete!"
echo "=========================================="
echo "Next steps:"
echo "  1. Provide the API key for $PROVIDER_NAME (opencode auth login, or options.apiKey in the config)"
echo "  2. Run $(dirname "$0")/update.sh to fill in the model list"
