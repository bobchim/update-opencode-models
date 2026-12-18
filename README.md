# OpenCode Model Updater

`update.sh` refreshes the model list in `opencode.json` by querying each
provider's OpenAI-compatible `/v1/models` endpoint. Existing model entries are
never overwritten, so your customizations survive re-runs. A backup is created
before every write.

It works with both config shapes OpenCode V2 accepts: the native V2 shape
(`providers` / `settings.baseURL`) and the legacy V1 shape (`provider` /
`options.baseURL`). The shape is detected automatically and never converted.

## First-time setup

`setup.sh` (needs only `jq`) prepares `~/.config/opencode/opencode.json` on a
new machine. It asks for the provider name and server address — Enter accepts
the defaults, `boilerx` and `10.31.10.50:8000` — and then:

- No config file yet → writes a default config: the schema, `autoupdate`, a
  `permission` block, and the provider with an empty model list.
- Config exists but has no such provider → adds **only** that provider.
  Everything else in the file is left untouched; a backup is written first.
- Provider already configured (under either `provider` or `providers`) → asks
  whether to overwrite **only its address** (`baseURL`), showing the current
  one; the models, key and every other setting of the entry are kept, and a
  backup is written first. Declining, or just pressing Enter, leaves the file
  as it is.
- After creating the config or adding the provider it runs
  `opencode auth login <provider>`, so OpenCode itself prompts for the API key
  and stores it in its credential database (`opencode.db`), where `update.sh`
  reads it from.

```bash
./setup.sh [--dry-run] [--help]
```

The address may be `host:port` or a full URL; it becomes the provider's
`baseURL` (`10.31.10.50:8000` → `http://10.31.10.50:8000/v1`; an address already
ending in `/v1` is kept as is). Then run `./update.sh` to fill in the model
list.

`setup.sh` writes the V1 shape (`provider` / `options`). Added to a config that
uses the native V2 `providers` map, it yields a mixed config, which OpenCode
accepts.

## Requirements

- `bash`
- `curl`
- `jq`
- `sqlite3`, to read OpenCode's credential store (optional — without it only a
  V1 inline `options.apiKey` can supply a key)

## Usage

```bash
./update.sh [--direct] [--refresh-limits] [--dry-run] [--help]
```

| Option | Description |
|--------|-------------|
| (none) | Strip the provider prefix from model ids (`gateway/Model` → `Model`) and deduplicate within each provider. |
| `--direct` | Use the raw model ids as returned, with no stripping or deduplication. |
| `--refresh-limits` | Also re-sync `limit.context` / `limit.output` of models that already exist, from limit detection (see below). |
| `--dry-run` | Print what would change without writing anything or creating a backup. |
| `--help` | Show usage and exit. |

Run `--dry-run` first to preview:

```bash
./update.sh --dry-run
./update.sh --dry-run --refresh-limits
```

## What is preserved

- Existing models that are still on the server keep their config as-is
  (`settings`, `variants`, context/output limits, capabilities, etc.). The only
  exception is `--refresh-limits`, which re-syncs their limits from detection.
- Providers that are unreachable or missing a key are skipped, not modified.
- Everything outside each provider's `models` object is left untouched.

## What is updated

- New models returned by the server are added with the default config below,
  with context/output limits taken from limit detection when available.
- Models no longer returned by the server are removed.

## Model limits

`limit.context` and `limit.output` of **new** models are detected per model.
Each field comes from the first source that has it:

1. **The gateway's `/v1/models` fields** — `context_length` (or
   `max_input_tokens`) and `max_output_tokens`. Most authoritative, because it
   is the serving upstream.
2. **The [models.dev](https://models.dev) index**, looked up as
   `<provider>/<model>` where `<provider>` comes from the model id's prefix
   (`Z.ai Coding Plan/glm-5.4` → `zai/glm-5.4`). `MODELS_DEV_PROVIDER_MAP` at
   the top of the script maps prefixes to provider ids; unlisted prefixes are
   normalized and tried as-is. The same model name has different limits on
   different providers, so the prefix is what makes the lookup correct.
3. **`MODEL_LIMITS`** — the fallback when neither source knows the model.

The index (~7 MB) is downloaded at most once per `MODELS_DEV_CACHE_TTL`
(24h) into `MODELS_DEV_CACHE_FILE`. If it cannot be fetched, the script warns
and continues with the gateway fields only.

Existing entries are **never** changed by a normal run. To re-sync their limits
from detection, use `--refresh-limits`; combine it with `--dry-run` to see every
change first. Fields with no detected value are left as they are, so models no
source knows (for example self-hosted ones) keep whatever the config says.

## Default model config

New models are added with a default that matches the config shape in use. The
`limit` shown is the fallback (`MODEL_LIMITS`, set once near the top of the
script); when limit detection finds a context or output value for the model,
that value replaces the fallback.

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
  | v2 (native) | `providers.<id>` | `settings.baseURL` | `opencode.db`, then the provider's `env` variables, then inline `settings.apiKey` |
  | v1 (legacy) | `provider.<id>` | `options.baseURL` | `opencode.db`, then the provider's `env` variables, then inline `options.apiKey` |

  If both `providers` and `provider` are present, the V2 map is used. The
  script never rewrites the config from one shape to the other.
- Each provider's `baseURL` is used exactly as configured: the model list is
  read from `<baseURL>/models`, so `https` endpoints and path-prefixed proxies
  (for example `https://gateway.example.com/team/v1`) work. A `baseURL` without
  a scheme is treated as `http://`. Certificates are verified the way your
  `curl` verifies them, so an internal CA has to be in the system trust store or
  named in `~/.curlrc` (`cacert = /path/to/ca.pem`).
- API keys are resolved the way OpenCode does: first the credential it stored
  in `~/.local/share/opencode/opencode.db` (`OPENCODE_DB` overrides the path;
  needs `sqlite3`), then the first set environment variable named in the
  provider's `env` list, then the inline key of the shape in use
  (`settings.apiKey` for V2, `options.apiKey` for V1). An inline `{env:NAME}`
  value is expanded from the environment. When no key is found, the warning
  lists the places that were checked.
- A provider is skipped with a warning if it has no `baseURL`, no API key, or is
  unreachable. The warning includes the reason (timeout, HTTP status, etc.).
- `FETCH_TIMEOUT` (top of the script, default 30s) is how long to wait for a
  provider's `/v1/models` response. Raise it if a slow backend reports
  `timed out`.
