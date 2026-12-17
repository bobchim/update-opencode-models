# Dev Status — update-opencode-models

> Single source of truth for development progress. Maintained by the build agent.
> Last updated: 2026-12-18

## Overview
`update.sh` refreshes each provider's model list in `~/.config/opencode/opencode.json` from that provider's OpenAI-compatible `/v1/models` endpoint, preserving customizations on existing model entries. The script reads and writes both config shapes OpenCode V2 accepts, requests each provider at its configured base URL (scheme and path included), and the regression suite passes against it. History was rewritten on 2026-12-17 and 2026-12-18 to purge internal addresses and node names; the remote matches. Commits are cited by subject because history rewrites change hashes. The GitHub remote is public: internal addresses, node names and model inventories never belong in this repository.

## Feature & Fix Ledger

### [X-001] update.sh finds no providers in a native OpenCode V2 config
- Status: verified
- Expected outcome: `./update.sh --dry-run` against the real config exits 0 and reports every model of both configured providers as kept as-is (19 and 3 models), instead of `[ERROR] No providers found in config file` with exit 1. `tests/test_update.sh` fails on the pre-fix script (only assertions that hold trivially when the script exits early pass) and passes fully after the fix. A real run against a scratch copy of the real config reproduces the original file, and the real config is not modified by the agent.
- Evaluation outcome: Matched. Red run on the unfixed script: 9 passed / 25 failed (predicted 8 / 26; the extra pass was "customized entry survives verbatim", which holds trivially because the unfixed script exits before touching the file). Green run on the fixed script: 34/34 passed, exit 0, as predicted. Real `--dry-run`: exit 0, nothing added or removed. Real run on a scratch copy (`HOME` override, symlinked `auth.json`): exit 0 and byte-identical to the real config; the real config's SHA-256 was identical before and after. Two earlier red-run mismatches were defects in the new test harness, not in the diagnosis: a slow first start of the fake server (Python's `HTTPServer.server_bind` does a reverse-DNS lookup; the fake server now skips it and the wait is 30 s), and bash 3.2 brace-expanding hand-written JSON inside a nested `"$( )"` (fixtures are now built with jq).
- Verification: `tests/test_update.sh` → 34/34, exit 0 (about 2 s). `./update.sh --dry-run` → exit 0. Scratch-copy real run → byte-identical output, real config untouched. `bash -n` on all shell files OK. shellcheck is not installed, so it was not run.
- Files: update.sh, README.md (committed as "bugfix"; a byte-for-byte match of this change), tests/test_update.sh, tests/lib.sh, tests/fake_models_server.py (committed in "add end-to-end tests and fix the readme test section")
- Last touched: 2026-12-17

### [F-001] Support both V1 and V2 config shapes
- Status: implemented
- Expected outcome: On a V2-shaped config the script behaves exactly as X-001 delivered (all end-to-end assertions pass). On a V1-shaped config it reads `provider.<id>.options.baseURL`, writes new models with the flat V1 default, and falls back to an inline `options.apiKey`.
- Evaluation outcome: Partly verified. The end-to-end suite passed against this tree before and after every history rewrite and after X-006 (V2 path, matches). The V1 path has no test in this repository and was not exercised by this agent.
- Verification: `tests/test_update.sh` → 45/45, exit 0, most recently on the tree produced by X-006.
- Files: update.sh, README.md (commit "support for both v1 v2 config"; authored outside this agent's sessions)
- Last touched: 2026-12-18

### [X-004] Purge internal node names from the public history
- Status: verified
- Expected outcome: Only the seven commits after the commit "updaet" are rewritten; the first four keep their exact hashes and signatures. In the commit "minor fix" exactly two lines change (a node name in the help text and another in the same paragraph, each replaced by a neutral placeholder); everything else is tree-identical, all metadata identical, and old and new `master` have the same content. After the force push the remote tip equals local `master`, the old commits and blob are gone from the local store, and no remaining object contains either name or a private address.
- Evaluation outcome: Matched except for the line count: three lines changed in "minor fix", not two. One of the names occurred twice in that file (a help-text line and a code comment further down); the pre-rewrite scan had counted distinct words per blob, not occurrences, and only the context around the other name had been inspected. The third change is the same intended substitution, so nothing unintended was altered. Scope: the user asked for one name by name; the second was included because it sat in the same commit and paragraph and the rewrite's reach was identical either way. GitHub may still serve now-unreachable old commits by direct URL for a while, and any other clone keeps the old history until it re-clones. The hashes this rewrite produced were changed again by X-005.
- Verification: per-commit tree comparison and changed-line listing for old against new history; `git ls-remote`; `git cat-file --batch-all-objects` scan; `git fsck --unreachable`.
- Files: repository history (`update.sh` in the commit "minor fix")
- Last touched: 2026-12-17

### [X-005] Purge the last node name from the public history
- Status: verified
- Expected outcome: All 11 commits are rewritten, because the name is in the root commit; the three early commits lose their GitHub signatures (the cost the user accepted). Lines changed per commit, oldest first: 1, 5, 2, 1, 1, 2, 2, 2, 2, 2, 2, each a pure substitution of the name with `gateway`; authors, committers, dates and messages identical; old and new `master` differ in exactly three lines (`update.sh`, `README.md`, `DEV_STATUS.md`); no commit contains the name afterwards.
- Evaluation outcome: Matched except the line count of the tip commit: 3, not 2. The inventory had counted the name only in `update.sh` and `README.md`, while the committed ledger of that commit also spelled it out; the rewrite covered every file and changed exactly that line as well. Two slips in the verification itself were caught before anything was pushed: an exact inventory is needed before predicting counts (the earlier scan counted distinct words, not occurrences), and the first run of the per-commit comparison aborted on an uninitialised counter, so it was fixed and rerun. Signatures were present on the three early commits before and absent after, as accepted. `git push --force-with-lease` on the audited tip succeeded; remote tip equaled local `master`; all 11 pre-rewrite commits were gone from the local store; every remaining object scanned, none with a node name or a private address; no unreachable objects. The same caveats as for X-004 apply to GitHub's caches and other clones.
- Carried over from retired entries: two RFC1918 addresses that were committed in `update.sh` in early December were purged from history on 2026-12-17 (the rewrite was first done wider than needed, which showed that GitHub web-flow signatures cannot survive a history rewrite, and then redone bounded to the commits that held them). An exact-value audit on the same day found none of the five credential values from `auth.json` in any git object or in any file under the repository, and `opencode.json` holds no key-like values. That audit added `.gitignore`.
- Verification: per-commit comparison of old against new history (changed-line counts against the inventory, and a check that every removed line reappears with only the name swapped); `git log --format` metadata comparison; `tests/test_update.sh`; `git ls-remote`; `git cat-file --batch-all-objects` scan; `git fsck --unreachable`.
- Files: repository history (`update.sh`, `README.md`, `DEV_STATUS.md` in the commits listed); DEV_STATUS.md
- Last touched: 2026-12-18

### [X-006] Use each provider's configured scheme and path instead of forcing http
- Status: verified
- Expected outcome: A new `models_url` builds `<baseURL>/models` from the configured base URL, so an `https` base URL is requested over `https`, a path prefix such as `/api/v1` is kept, and a scheme-less base URL still gets `http://`. `tests/test_update.sh` gains 11 assertions: on the unfixed script exactly 5 fail (https fetch, no warning for https, untrusted-certificate message, path prefix kept, no fallback to `/v1/models`) and 40 pass; after the fix all 45 pass. A real `--dry-run` against the two configured plain-http backends reports the same result as before (19 and 3 models kept). TLS verification stays on: an untrusted certificate makes the script skip the provider with a plain-language reason.
- Evaluation outcome: Matched on every count. Red run: 5 failed / 40 passed / 0 skipped. Green run: 45 / 0 / 0. Real `--dry-run`: exit 0, 19 and 3 kept as-is. One prediction did not match and was explained: a scratch dry-run against a public `https` model-list API timed out. Direct `curl` to the same hosts (openrouter.ai, api.together.xyz, api.deepinfra.com) could not open a TCP connection either, while api.github.com answered in 0.2 s, so this machine's network blocks those hosts; the URL the code builds was identical to the one probed. The connecting evidence came from GitHub instead: through the script, the base URL `https://api.github.com` produced `HTTP status 404 - skipped` in under a second, that is, a completed TLS handshake against a public certificate chain using the system trust store and an HTTP round trip. A 200 response with a body over `https` is shown only by the local HTTPS test, so no public model API was exercised end to end from this machine.
- Verification: `tests/test_update.sh` (45 assertions, including HTTPS against a throwaway certificate trusted through curl's `~/.curlrc`, and a refused untrusted certificate); `bash -n`; direct `curl` probes with and without the script; `./update.sh --dry-run`.
- Files: update.sh, README.md, tests/fake_models_server.py, tests/lib.sh, tests/test_update.sh (committed in "use the scheme and path of each base url"); DOMAIN_NOTES.md
- Last touched: 2026-12-18

## Known Issues

### [I-001] Request URL was rebuilt as http://<host:port>/v1/models
- Status: closed
- Symptom: `fetch_models_from_server` ran the base URL through `extract_host_port`, which dropped the scheme and any path prefix, then hardcoded `http://` and `/v1/models`. An `https` endpoint was requested over `http` and a path-prefixed base URL lost its prefix.
- Notes: Fixed by X-006. `extract_host_port` now only produces the short label used in log lines.

### [I-004] A node name remains in the usage-text example
- Status: closed
- Symptom: The cluster node prefix used as the example in the usage text of `update.sh` and in the README's option table appeared in every commit, including the signed early ones.
- Notes: Purged by X-005 at the user's request; the example now reads `gateway/Model`. The three early commits lost their GitHub signatures in the process.

## Running & Pending Processes
| Process | How to check / stop | State | Notes |
|---------|--------------------|-------|-------|
| (none) | | | Test fake servers are started and stopped inside `tests/test_update.sh`. |
