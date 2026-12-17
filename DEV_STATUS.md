# Dev Status — update-opencode-models

> Single source of truth for development progress. Maintained by the build agent.
> Last updated: 2026-12-17

## Overview
`update.sh` refreshes each provider's model list in `~/.config/opencode/opencode.json` from that provider's OpenAI-compatible `/v1/models` endpoint, preserving customizations on existing model entries. `update.sh` at HEAD (last changed in `da83632`) reads and writes both config shapes OpenCode V2 accepts, and the regression suite passes against it. The history was rewritten on 2026-12-17 (X-003) to purge two internal addresses, and the remote matches. Nothing is in flight. All work is committed on `master`: the end-to-end suite and the README test-section fix in `ce1d556`, the `.gitignore` in `0347b8b`, and these two record files in the commit after them. The GitHub remote is public: internal addresses, backend names and model inventories never belong in this repository.

## Feature & Fix Ledger

### [X-001] update.sh finds no providers in a native OpenCode V2 config
- Status: verified
- Expected outcome: `./update.sh --dry-run` against the real config exits 0 and reports every model of both configured providers as kept as-is (19 and 3 models), instead of `[ERROR] No providers found in config file` with exit 1. `tests/test_update.sh` fails on the pre-fix script (only assertions that hold trivially when the script exits early pass) and passes fully after the fix. A real run against a scratch copy of the real config reproduces the original file, and the real config is not modified by the agent.
- Evaluation outcome: Matched. Red run on the unfixed script: 9 passed / 25 failed (predicted 8 / 26; the extra pass was "customized entry survives verbatim", which holds trivially because the unfixed script exits before touching the file). Green run on the fixed script: 34/34 passed, exit 0, as predicted. Real `--dry-run`: exit 0, nothing added or removed. Real run on a scratch copy (`HOME` override, symlinked `auth.json`): exit 0 and byte-identical to the real config; the real config's SHA-256 was identical before and after. Two earlier red-run mismatches were defects in the new test harness, not in the diagnosis: a slow first start of the fake server (Python's `HTTPServer.server_bind` does a reverse-DNS lookup; the fake server now skips it and the wait is 30 s), and bash 3.2 brace-expanding hand-written JSON inside a nested `"$( )"` (fixtures are now built with jq).
- Verification: `tests/test_update.sh` → 34/34, exit 0 (about 2 s). `./update.sh --dry-run` → exit 0. Scratch-copy real run → byte-identical output, real config untouched. `bash -n` on all shell files OK. shellcheck is not installed, so it was not run.
- Files: update.sh, README.md (committed as `3f9d07c`, originally `8bd17bb` before the X-003 rewrite; a byte-for-byte match of this change), tests/test_update.sh, tests/lib.sh, tests/fake_models_server.py (committed in `ce1d556`)
- Last touched: 2026-12-17

### [F-001] Support both V1 and V2 config shapes
- Status: implemented
- Expected outcome: On a V2-shaped config the script behaves exactly as X-001 delivered (all 34 end-to-end assertions pass). On a V1-shaped config it reads `provider.<id>.options.baseURL`, writes new models with the flat V1 default, and falls back to an inline `options.apiKey`.
- Evaluation outcome: Partly verified. The end-to-end suite passed 34/34 against the tree now at `da83632` (V2 path, matches). The V1 path has no test in this repository and was not exercised by this agent.
- Verification: `tests/test_update.sh` → 34/34, exit 0. The tree at `da83632` is content-identical to the pre-rewrite tip, so the result carries over X-003.
- Files: update.sh, README.md (commit `da83632`, originally `641d89e`; authored outside this agent's sessions)
- Last touched: 2026-12-17

### [X-002] Audit the repository for sensitive information
- Status: verified
- Expected outcome: No credential value from `auth.json` and no key-like value from `opencode.json` appears in any git object or in any file under the repository; commit author identities and the remote URL carry no private email or embedded token. After redaction, a scan of the working tree for private addresses and internal backend names finds nothing. A new `.gitignore` keeps credential files out while `.env.example`, `update.sh` and `tests/test_update.sh` stay committable.
- Evaluation outcome: Matched. Exact-value search over all 27 objects then in the store plus every file on disk: 0 occurrences for each of the five keys; `opencode.json` holds 0 key-like values; no unreachable objects; authors are GitHub `noreply` addresses; the remote is SSH with no token; `git ls-remote` showed one branch and no tags. A pattern scan found two RFC1918 addresses in historical `update.sh` blobs only (became I-003, purged by X-003). This agent's own untracked `DEV_STATUS.md` and `DOMAIN_NOTES.md` held internal addresses and backend names; redacted before anything from them was committed, and a rescan (with a positive control) found nothing. `git check-ignore` matched every credential pattern and none of the three paths that must stay committable.
- Verification: `git cat-file --batch-all-objects` with an exact `grep -F` per key value (values never printed); `git log --all -p` enumeration of every URL and host:port; `grep -rn` over the working tree including untracked files; `git check-ignore -v`.
- Files: DEV_STATUS.md, DOMAIN_NOTES.md, .gitignore
- Last touched: 2026-12-17

### [X-003] Purge internal addresses from the public history
- Status: verified
- Expected outcome: Only the five commits after `3b1aef2` are rewritten; the first three keep their exact hashes and signatures. In the rewritten commits only the three address lines change (each internal address becomes a documentation address, `192.0.2.10` or `192.0.2.50`); authors, committers, dates and messages stay identical, and old and new `master` have the same content. After the force push the remote tip equals local `master`, the old commits and blobs are gone from the local store, and no remaining object contains a private address.
- Evaluation outcome: The first attempt did not match: all eight hashes changed, although every other check passed. Cause: the first three commits carry GitHub web-flow PGP signatures, which no rewrite can preserve, and `-- --all` had recreated those commits too. Nothing had been pushed, so it was undone and redone bounded to `3b1aef2..master`; that run matched the prediction on every check. `git push --force-with-lease` on the audited tip `641d89e` succeeded (`641d89e...da83632`); remote tip equals local `master`; the five old commits and the two old blobs are no longer valid objects locally; 11 remaining blobs scanned, 0 with private addresses; no unreachable objects. Not verifiable from this machine: whether GitHub still serves the now-unreachable old commits by direct URL (its caches and garbage collection), and any other clone, which keeps the old history until it re-clones.
- Verification: per-commit tree and raw-object comparison of old against new history; `git ls-remote`; `git cat-file --batch-all-objects` scan; `git fsck --unreachable`.
- Hash map (old → new): `808d7f6` → `cc87ad9`, `16ceb90` → `9e17ca9`, `b5d094f` → `20deb14`, `8bd17bb` → `3f9d07c`, `641d89e` → `da83632`. One internal backend name still appears in `9e17ca9` next to the long-standing `gateway` usage example; the user asked only for the addresses.
- Files: repository history (`update.sh` in the commits above); DEV_STATUS.md
- Last touched: 2026-12-17

## Known Issues

### [I-001] Request URL is rebuilt as http://<host:port>/v1/models
- Status: open
- Symptom: `fetch_models_from_server` runs the endpoint through `extract_host_port`, which drops the scheme and any path prefix from the baseURL, then hardcodes `http://` and `/v1/models`. Both current backends are plain `http` with a baseURL ending in `/v1`, so it works today; an `https` endpoint would silently be requested over `http`, and a path-prefixed baseURL would lose its prefix.
- Notes: replace with `"${BASE_URL%/}/models"` if an https or path-prefixed backend is ever added. Still present at HEAD.

### [I-002] README points at a test suite that does not exist
- Status: closed
- Symptom: The Tests section of the README said to run `./test_update.sh`; no such file exists in the working tree or in any commit.
- Notes: Fixed in `ce1d556`: the section now describes `tests/test_update.sh` and states that the legacy V1 shape has no tests yet.

### [I-003] Internal addresses remain in the public repository's history
- Status: closed
- Symptom: Two RFC1918 host:port pairs appeared in `update.sh` as committed in `808d7f6` and `16ceb90`.
- Notes: Purged by X-003. Residual exposure outside this machine: GitHub's retention of unreachable commits and other clones.

## Running & Pending Processes
| Process | How to check / stop | State | Notes |
|---------|--------------------|-------|-------|
| (none) | | | Test fake servers are started and stopped inside `tests/test_update.sh`. |
