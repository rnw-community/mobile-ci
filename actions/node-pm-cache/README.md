# node-pm-cache

Caches the package manager's download store (`pnpm store path`,
`yarn cache dir` / `yarn config get cacheFolder` on Yarn 2+,
`npm config get cache`, `bun pm cache`) in place of `actions/setup-node`'s `cache:` option.

Why not `setup-node`'s cache: its save runs in a post step on every event. A
post step cannot carry a `timeout-minutes`, so a stalled upload turned a
finished job into a cancelled one (a 1.1 GB pnpm store sent 0 bytes for 22
minutes). A pull-request save is also scoped to that PR's ref, so no other run
can restore it. This action instead:

- restores on every event (a pull request still restores the default branch's
  cache);
- leaves the save to the calling workflow, as a plain `actions/cache/save`
  step guarded by `github.event_name != 'pull_request'` and a non-exact hit,
  with `timeout-minutes` and `continue-on-error: true`, so a save failure or
  stall never fails the job. The save cannot live in this action: the runner
  rejects `timeout-minutes` on a composite-action step at job set-up.

Key: `node-pm-v1-<os>-<arch>-<pm>-<sha256 of the lockfile>`; restore falls back
to the `node-pm-v1-<os>-<arch>-<pm>-` prefix. The lockfile must exist (fail
closed; bun keys on `bun.lock`, else the binary `bun.lockb`). The package manager must already be on `PATH`
(run `pnpm/action-setup`, `oven-sh/setup-bun` or `corepack enable` first).

### One pnpm store for every Linux architecture

pnpm's store is content-addressed, so x64 and arm64 jobs share one entry:
`node-pm-v2-Linux-pnpm-<sha256 of the lockfile>`. Three things make that work:

- **The key has no architecture.** macOS, npm and yarn keep the `v1` key above.
- **`path` is `~/`-relative when the store is in the home directory.**
  `actions/cache` hashes the literal path into the entry's version, and a
  different version misses even on the same key, so `/home/runner/...` could
  never restore on `/home/admin/...`. Archive members are relative to the
  workspace, so this also needs `~/.../_work/<repo>/<repo>` at the same depth
  on every runner sharing the cache. `path` is for `actions/cache` only: do not
  read it as a shell path.
- **A seed holds both architectures.** On a Linux run off a pull request with
  no exact hit, the action runs `pnpm fetch` for x64 and arm64 (glibc) with a
  throwaway virtual store. Only the store grows; your `pnpm install` still links
  just the runner's own binaries. A failed fetch fails the step rather than
  saving a store that lacks an architecture. pnpm older than 10.14 cannot do
  this: it warns, and the other architecture's binaries are downloaded per job.

This shares a store across architectures, not across caches. On a fleet where each
node runs its own LAN cache, an entry reaches only the node whose job saved it, so a
new lockfile misses on every node no trusted run has landed on yet.

Call it before installing; the calling workflow saves after installing (see
[Example](#example)).

## Inputs

| Name                   | Required | Default | Description                                                                |
| ---------------------- | -------- | ------- | -------------------------------------------------------------------------- |
| `package-manager`      | yes      |         | `npm`, `yarn`, `pnpm` or `bun`.                                            |
| `working-directory`    | no       | `.`     | Directory holding the lockfile.                                            |

## Outputs

| Name        | Description                                  |
| ----------- | -------------------------------------------- |
| `cache-hit` | `true` when an exact-key entry was restored. |
| `cache-key` | The computed cache key.                      |
| `path`      | The store path for `actions/cache/save`.     |

## Example

```yaml
- uses: actions/setup-node@... # no `cache:`
- name: Restore package manager cache
  id: pm-cache
  uses: rnw-community/mobile-ci/actions/node-pm-cache@v4.20.1 # v4.20.1
  with:
      package-manager: pnpm
- run: pnpm install --frozen-lockfile
- name: Save package manager cache
  if: github.event_name != 'pull_request' && steps.pm-cache.outputs.cache-hit != 'true'
  uses: actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6.1.0
  timeout-minutes: 10
  continue-on-error: true
  with:
      path: ${{ steps.pm-cache.outputs.path }}
      key: ${{ steps.pm-cache.outputs.cache-key }}
```
