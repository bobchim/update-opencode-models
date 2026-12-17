# OpenCode Model Updater

`update.sh` refreshes the model list in `opencode.json` by querying each
provider's OpenAI-compatible `/v1/models` endpoint. Existing model entries are
never overwritten, so your customizations survive re-runs. A backup is created
before every write.

## Requirements

- `bash`
- `curl`
- `jq`

## Usage

```bash
./update.sh [--direct] [--dry-run] [--help]
```

| Option | Description |
|--------|-------------|
| (none) | Strip the provider prefix from model ids (`gateway/Model` → `Model`) and deduplicate within each provider. |
| `--direct` | Use the raw model ids as returned, with no stripping or deduplication. |
| `--dry-run` | Print what would change without writing anything or creating a backup. |
| `--help` | Show usage and exit. |

Run `--dry-run` first to preview:

```bash
./update.sh --dry-run
```

## What is preserved

- Existing models that are still on the server keep their config as-is
  (`settings`, `variants`, context/output limits, capabilities, etc.).
- Providers that are unreachable or missing a key are skipped, not modified.
- Everything outside each provider's `models` object is left untouched.

## What is updated

- New models returned by the server are added with the default config below.
- Models no longer returned by the server are removed.

## Default model config

New models are added with:

```json
{
  "capabilities": { "tools": true },
  "limit": {
    "context": 262144,
    "output": 128000
  }
}
```

This is the native OpenCode V2 model shape. V2 has no per-model switches for
individual tools such as `skill`, `task` or `webfetch`; the only tool-related
model field is `capabilities.tools`.

Change the `MODEL_CONFIG` variable near the top of the script to customize this.

## Backup

A backup is written to `/tmp/opencode_backup_<timestamp>.json` before each real
run. The path is printed when the run finishes. To restore:

```bash
cp /tmp/opencode_backup_<timestamp>.json ~/.config/opencode/opencode.json
```

## Notes

- The script reads and writes the native OpenCode V2 config shape: providers
  live under the top-level `providers` key and each endpoint is
  `providers.<id>.settings.baseURL`. A config still written in the old V1 shape
  (`provider`, `options.baseURL`) is not recognized.
- Providers and `baseURL`s come from `opencode.json`; API keys come from
  `~/.local/share/opencode/auth.json`.
- A provider is skipped with a warning if it has no `baseURL`, no API key, or is
  unreachable. The warning includes the reason (timeout, HTTP status, etc.).
- `FETCH_TIMEOUT` (top of the script, default 30s) is how long to wait for a
  provider's `/v1/models` response. Raise it if a slow backend reports
  `timed out`.

## Tests

```bash
tests/test_update.sh
```

The tests run `update.sh` against a throwaway home directory and a local fake
`/v1/models` server, so they never touch your real config or backends. They
need `python3` and are skipped when it is not installed.
