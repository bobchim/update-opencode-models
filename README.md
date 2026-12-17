# OpenCode Model Updater

`update.sh` refreshes the model list in `opencode.json` by querying each
provider's OpenAI-compatible `/v1/models` endpoint. Existing model entries are
never overwritten, so your customizations survive re-runs. A backup is created
before every write.

It works with both config shapes OpenCode V2 accepts: the native V2 shape
(`providers` / `settings.baseURL`) and the legacy V1 shape (`provider` /
`options.baseURL`). The shape is detected automatically and never converted.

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

New models are added with a default that matches the config shape in use. The
context/output limits are shared and set once in `MODEL_LIMITS` near the top of
the script.

V2 shape (`providers`): `capabilities.tools` is the only tool-related model
field.

```json
{
  "capabilities": { "tools": true },
  "limit": { "context": 262144, "output": 128000 }
}
```

V1 shape (`provider`): flat per-tool booleans, matching the entries already
present in a V1 config.

```json
{
  "tools": true, "skill": true, "task": true, "lsp": true,
  "codesearch": true, "websearch": true, "webfetch": true,
  "limit": { "context": 262144, "output": 128000 }
}
```

Change `MODEL_LIMITS`, `MODEL_CONFIG_V1` or `MODEL_CONFIG_V2` to customize these.

## Backup

A backup is written to `/tmp/opencode_backup_<timestamp>.json` before each real
run. The path is printed when the run finishes. To restore:

```bash
cp /tmp/opencode_backup_<timestamp>.json ~/.config/opencode/opencode.json
```

## Notes

- The script accepts both config shapes. It detects which one `opencode.json`
  uses and logs it (`Config shape: v1 …` or `v2 …`):

  | Shape | Providers live under | Endpoint | API key |
  |-------|----------------------|----------|---------|
  | v2 (native) | `providers.<id>` | `settings.baseURL` | `auth.json` |
  | v1 (legacy) | `provider.<id>` | `options.baseURL` | `auth.json`, then inline `options.apiKey` |

  If both `providers` and `provider` are present, the V2 map is used. The
  script never rewrites the config from one shape to the other.
- Each provider's `baseURL` is used exactly as configured: the model list is
  read from `<baseURL>/models`, so `https` endpoints and path-prefixed proxies
  (for example `https://gateway.example.com/team/v1`) work. A `baseURL` without
  a scheme is treated as `http://`. Certificates are verified the way your
  `curl` verifies them, so an internal CA has to be in the system trust store or
  named in `~/.curlrc` (`cacert = /path/to/ca.pem`).
- API keys come from `~/.local/share/opencode/auth.json`; for the V1 shape the
  provider's inline `options.apiKey` is used as a fallback.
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
model-list server, so they never touch your real config or backends. They
cover the native V2 shape: provider and endpoint lookup, the merge rules,
`--dry-run`, skipped providers, `--direct`, and the base URL's scheme and path
(plain `http`, `https`, path prefixes). They need `python3`; the two HTTPS
tests also need `openssl` and are skipped without it. The legacy V1 shape has
no tests yet.
