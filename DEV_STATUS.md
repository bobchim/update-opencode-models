# Dev Status — update-opencode-models

> Single source of truth for development progress. Maintained by the build agent.
> Last updated: 2026-12-18

## Overview
`update.sh` refreshes each provider's model list in `~/.config/opencode/opencode.json` from that provider's OpenAI-compatible `/v1/models` endpoint, preserving customizations on existing model entries. `update.sh` at HEAD (last changed in the commit "support for both v1 v2 config") reads and writes both config shapes OpenCode V2 accepts, and the regression suite passes against it. History was rewritten three times (X-003 and X-004 on 2026-12-17, X-005 on 2026-12-18) to purge internal addresses and node names; the remote matches. All work is committed on `master`; nothing is in flight. Commits are cited by subject because history rewrites change hashes. The GitHub remote is public: internal addresses, node names and model inventories never belong in this repository.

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
- Expected outcome: On a V2-shaped config the script behaves exactly as X-001 delivered (all 34 end-to-end assertions pass). On a V1-shaped config it reads `provider.<id>.options.baseURL`, writes new models with the flat V1 default, and falls back to an inline `options.apiKey`.
- Evaluation outcome: Partly verified. The end-to-end suite passed 34/34 against this tree, before and after every history rewrite (V2 path, matches). The V1 path has no test in this repository and was not exercised by this agent.
- Verification: `tests/test_update.sh` → 34/34, exit 0, most recently on the tree produced by X-005.
- Files: update.sh, README.md (commit "support for both v1 v2 config"; authored outside this agent's sessions)
- Last touched: 2026-12-18

### [X-003] Purge internal addresses from the public history
- Status: verified
- Expected outcome: Only the five commits after the commit "simpler" are rewritten; the first three keep their exact hashes and signatures. In the rewritten commits only the three address lines change (each internal address becomes a documentation address, `192.0.2.10` or `192.0.2.50`); authors, committers, dates and messages stay identical, and old and new `master` have the same content. After the force push the remote tip equals local `master`, the old commits and blobs are gone from the local store, and no remaining object contains a private address.
- Evaluation outcome: The first attempt did not match: all eight hashes changed, although every other check passed. Cause: the first three commits carried GitHub web-flow PGP signatures, which no rewrite can preserve, and `-- --all` had recreated those commits too. Nothing had been pushed, so it was undone and redone bounded to the commits that held the addresses; that run matched the prediction on every check. Not verifiable from this machine: whether GitHub still serves now-unreachable old commits by direct URL (its caches and garbage collection), and any other clone, which keeps the old history until it re-clones. The hashes this rewrite produced were changed again by X-004 and X-005, and X-005 rewrote the signed commits as well.
- Verification: per-commit tree and raw-object comparison of old against new history; `git ls-remote`; `git cat-file --batch-all-objects` scan; `git fsck --unreachable`.
- Files: repository history (`update.sh` in the commits "updaet" and "minor fix")
- Last touched: 2026-12-17

### [X-004] Purge internal node names from the public history
- Status: verified
- Expected outcome: Only the seven commits after the commit "updaet" are rewritten; the first four keep their exact hashes and signatures. In the commit "minor fix" exactly two lines change (a node name in the help text and another in the same paragraph, each replaced by a neutral placeholder); everything else is tree-identical, all metadata identical, and old and new `master` have the same content. After the force push the remote tip equals local `master`, the old commits and blob are gone from the local store, and no remaining object contains either name or a private address.
- Evaluation outcome: Matched except for the line count: three lines changed in "minor fix", not two. One of the names occurred twice in that file (a help-text line and a code comment further down); the pre-rewrite scan had counted distinct words per blob, not occurrences, and only the context around the other name had been inspected. The third change is the same intended substitution, so nothing unintended was altered. Scope: the user asked for one name by name; the second was included because it sat in the same commit and paragraph and the rewrite's reach was identical either way. The same caveats as X-003 apply to GitHub's caches and other clones. The hashes this rewrite produced were changed again by X-005.
- Verification: per-commit tree comparison and changed-line listing for old against new history; `git ls-remote`; `git cat-file --batch-all-objects` scan; `git fsck --unreachable`.
- Files: repository history (`update.sh` in the commit "minor fix")
- Last touched: 2026-12-17

### [X-005] Purge the last node name from the public history
- Status: verified
- Expected outcome: All 11 commits are rewritten, because the name is in the root commit; the three early commits lose their GitHub signatures (the cost the user accepted). Lines changed per commit, oldest first: 1, 5, 2, 1, 1, 2, 2, 2, 2, 2, 2, each a pure substitution of the name with `gateway`; authors, committers, dates and messages identical; old and new `master` differ in exactly three lines (`update.sh`, `README.md`, `DEV_STATUS.md`); no commit contains the name afterwards.
- Evaluation outcome: Matched except the line count of the tip commit: 3, not 2. The inventory had counted the name only in `update.sh` and `README.md`, while the committed ledger of that commit also spelled it out; the rewrite covered every file and changed exactly that line as well. Two slips in the verification itself were caught before anything was pushed: an exact inventory is needed before predicting counts (the earlier scan counted distinct words, not occurrences), and the first run of the per-commit comparison aborted on an uninitialised counter, so it was fixed and rerun. Signatures were present on the three early commits before and absent after, as accepted. `git push --force-with-lease` on the audited tip `42c6f60` succeeded (forced update to `179299f`); remote tip equaled local `master`; all 11 pre-rewrite commits were gone from the local store; 18 remaining blobs scanned, 0 with a node name and 0 with a private address; no unreachable objects; `tests/test_update.sh` passed 34/34 on the rewritten files. The same caveats as X-003 apply to GitHub's caches and other clones.
- Verification: per-commit comparison of old against new history (changed-line counts against the inventory, and a check that every removed line reappears with only the name swapped); `git log --format` metadata comparison; `tests/test_update.sh`; `git ls-remote`; `git cat-file --batch-all-objects` scan; `git fsck --unreachable`.
- Carried over from the retired audit entry: an exact-value search on 2026-12-17 found none of the five credential values from `auth.json` in any git object or in any file under the repository, and `opencode.json` holds no key-like values. The audit also added `.gitignore` and led to X-003.
- Current commit IDs (oldest first): `ba5d554` init, `666472e` init, `062be4a` simpler, `3549968` updaet, `d88706f` minor fix, `93ad6ae` increase timeout, `5bea099` bugfix, `8faa7ab` support for both v1 v2 config, `f827ed4` add end-to-end tests and fix the readme test section, `a19264a` add gitignore, `179299f` add dev status ledger and domain notes, then the commit that updates this file.
- Files: repository history (`update.sh`, `README.md`, `DEV_STATUS.md` in the commits listed); DEV_STATUS.md
- Last touched: 2026-12-18

## Known Issues

### [I-001] Request URL is rebuilt as http://<host:port>/v1/models
- Status: open
- Symptom: `fetch_models_from_server` runs the endpoint through `extract_host_port`, which drops the scheme and any path prefix from the baseURL, then hardcodes `http://` and `/v1/models`. Both current backends are plain `http` with a baseURL ending in `/v1`, so it works today; an `https` endpoint would silently be requested over `http`, and a path-prefixed baseURL would lose its prefix.
- Notes: replace with `"${BASE_URL%/}/models"` if an https or path-prefixed backend is ever added. Still present at HEAD.

### [I-002] README points at a test suite that does not exist
- Status: closed
- Symptom: The Tests section of the README said to run `./test_update.sh`; no such file existed in the working tree or in any commit.
- Notes: Fixed in the commit "add end-to-end tests and fix the readme test section": the section now describes `tests/test_update.sh` and states that the legacy V1 shape has no tests yet.

### [I-003] Internal addresses remain in the public repository's history
- Status: closed
- Symptom: Two RFC1918 host:port pairs appeared in `update.sh` as committed in "updaet" and "minor fix".
- Notes: Purged by X-003. Residual exposure outside this machine: GitHub's retention of unreachable commits and other clones.

### [I-004] A node name remains in the usage-text example
- Status: closed
- Symptom: The cluster node prefix used as the example in the usage text of `update.sh` and in the README's option table appeared in every commit, including the signed early ones.
- Notes: Purged by X-005 at the user's request; the example now reads `gateway/Model`. The three early commits lost their GitHub signatures in the process.

## Running & Pending Processes
| Process | How to check / stop | State | Notes |
|---------|--------------------|-------|-------|
| (none) | | | Test fake servers are started and stopped inside `tests/test_update.sh`. |
