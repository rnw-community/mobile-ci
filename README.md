[![russia must lose. Ukraine must win. Donate.](https://vitaliiyehorov.dev/ukraine/banner.svg)](https://savelife.in.ua/en/donate-en/)

[![self-test](https://github.com/rnw-community/mobile-ci/actions/workflows/self-test.yml/badge.svg)](https://github.com/rnw-community/mobile-ci/actions/workflows/self-test.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

# mobile-ci

Reusable composite actions and `workflow_call` workflows for fleet-native
React Native / Expo mobile CI: fingerprinted native-app caches, e2e on a simlock farm,
and simulator/emulator lifecycle management on self-hosted runners.

**Zero EAS-cloud dependency for CI builds.** Every test pipeline here builds
fleet-native — `expo prebuild` then raw `xcodebuild` / `gradlew` on
self-hosted runners, no EAS cloud builds, no `eas-cli`. Native fingerprinting
uses the standalone [`@expo/fingerprint`](https://www.npmjs.com/package/@expo/fingerprint)
package tokenlessly.

**Test credentials.** `ios-e2e.yml`, `android-e2e.yml` and store captures
on the farm require `simlock-token` to lease devices. The warm-up in
`seed-native-cache.yml` needs no secrets by default. These jobs run without
`EXPO_TOKEN` or store signing credentials.

**Released.** Exact `vX.Y.Z` tags are published, plus a floating major tag
per major (`v6` is current, at `v6.1.0`; `v5` stays frozen at `v5.4.0`, `v4` at `v4.20.1`, `v3` at `v3.3.2`,
`v2` at `v2.3.0` and `v1` at `v1.23.1`) that
moves with the latest release of that major — pin to an exact tag or a full
commit SHA for reproducibility, or `@v6` to float. See
[CONTRIBUTING.md](CONTRIBUTING.md) for the versioning policy and
[RELEASE.md](RELEASE.md) for the release procedure.

Opt in to **[content-addressed E2E pass records](docs/e2e-result-cache.md)** with
`e2e-result-cache: true` on either e2e workflow. The Linux planner hashes the
production bundle/assets, resolved config, native key, complete test contract
and device inputs. A validated prior pass skips base fetch/repack, native builds
and the e2e suite, with producer links on the successful required check.
Unrelated docs, store copy, screenshots and CI workflows need no app path
exemption list. Cache errors run the suite; the default remains off. See the
rollout requirements before enabling it.

## A pull request no longer compiles native code

**Since `v3.0.0`, and the default.** An Expo/React Native e2e or screenshot
run used to build the app on a Mac (iOS) or through Gradle (Android) on every
pull request. It no longer does. `ios-e2e.yml`, `android-e2e.yml` and
`store-screenshots.yml` now compute the **native fingerprint key** of the
target's native surface on Linux, fetch the **base binary** published for that
key, and **repack** it with this commit's JavaScript — on the x86_64 Linux
pool, in minutes. Only a key with *no* published base reaches a Mac or a Gradle
build, and a default-branch run then publishes the base it built, so the next
pull request repacks again.

Three actions state that, and nothing else changes for a caller:
[`expo-native-key`](actions/expo-native-key/README.md) computes the key,
[`expo-base-binary`](actions/expo-base-binary/README.md) fetches or publishes
the base under it, and [`expo-repack`](actions/expo-repack/README.md) produces
this commit's binary from that base and asserts the result — a repack that
cannot be verified fails the build rather than shipping the base's own
JavaScript.

**The one thing a consumer must add** is a `permissions:` block on the job that
calls the workflow. A reusable workflow can only narrow the token its caller
granted, never add a scope, so in a repository whose default workflow token is
read-only no default-branch run can publish a base, and a native key nothing
has warmed yet never gets warmed:

```yaml
jobs:
    e2e:
        permissions:
            contents: read
            packages: write
            actions: read
        uses: rnw-community/mobile-ci/.github/workflows/ios-e2e.yml@v6.1.0 # v6.1.0
```

A read-only token does **not** mean nothing works. A base that is already
published stays readable, so pull requests keep repacking; what fails is the
publish step on a default-branch run, and the effect is that a *newly moved*
native key never gets warmed — every run on that key compiles natively until
the permission is granted. A store that cannot be read at all is different
again: `expo-base-binary` fails the lookup closed rather than reporting an
absent base, because an unreadable store is not an empty one.

Read [docs/repack.md](docs/repack.md) for the whole contract — what
`fingerprint.config.js` must ignore and must not, how a key is warmed, and the
`build-strategy` escape hatches (`repack` refuses to compile at all; `native`
is the old v2 behaviour and a regression). The host side is in
[docs/self-hosted-runners.md](docs/self-hosted-runners.md#the-linux-repack-pool-expo-e2e-and-screenshot-runs).

## Quick start

Minimal iOS e2e pipeline for a single app:

```yaml
# .github/workflows/ios-e2e.yml
name: iOS E2E
on:
    workflow_dispatch:
    pull_request:
    push:
        branches: [main]
jobs:
    e2e:
        # Required: a reusable workflow can only narrow what the caller grants.
        permissions:
            contents: read
            packages: write
            actions: read
        uses: rnw-community/mobile-ci/.github/workflows/ios-e2e.yml@v6.1.0 # v6.1.0
        with:
            targets: >-
                [{"name":"bare","appDir":"apps/mobile","workspace":"MyApp.xcworkspace","scheme":"MyApp","appId":"com.example.app","prebuildCommand":""}]
            e2e-dir: e2e
            simlock-url: https://simlock.example.com
        secrets:
            simlock-token: ${{ secrets.SIMLOCK_TOKEN }}
```

See [docs/workflows/ios-e2e.md](docs/workflows/ios-e2e.md) for the
full input reference, and the same doc's siblings under
[docs/workflows/](docs/workflows/) for `android-e2e.yml` and the rest —
each has a **Minimal** and a **Full** example. Complete caller workflows for
five app shapes are in [docs/examples/](docs/examples/README.md); CI lints them
and checks every input, secret and permission against this commit.

## Which workflow do I need?

**What kind of app?**

- **Expo / React Native** — the rest of this guide.
- **Pure Swift / Xcode** (no Node, Expo or CocoaPods) —
  [`swift-ios.yml`](docs/workflows/swift-ios.md) builds once, shards simulator
  tests and optionally signs and uploads to TestFlight; or compose
  `apple-signing` + `xcode-archive-upload` yourself. Example:
  [docs/examples/swift-xcode-app/](docs/examples/swift-xcode-app/).

**Expo / React Native, by job to be done:**

| You want | Use | Choose |
| --- | --- | --- |
| E2E on pull requests | [`ios-e2e.yml`](docs/workflows/ios-e2e.md), [`android-e2e.yml`](docs/workflows/android-e2e.md) | `turbo-affected` → `expo-base-plan.yml` (`expo-native-key` → `expo-base-binary` fetch → `expo-repack`, on Linux) → `e2e-suite` \| no base found: `build-ios-app` → `e2e-suite`. |
| Pull requests that do not compile native code | [`seed-native-cache.yml`](docs/workflows/seed-native-cache.md), the warm-up | Run it on a default-branch push with a `paths:` filter; it publishes the base binary every pull request repacks. Pass it the same `fingerprint-config` / `fingerprint-env` / `build-secrets-env` as the e2e callers. See [docs/repack.md](docs/repack.md). |
| Development builds for testers | [`native-dev-release.yml`](docs/workflows/native-dev-release.md) | `distribution: github-release` (default; a public repository, or testers with repository access) or `eas` (an EAS install page; private repositories). `build-location: local` (default, your fleet) or `cloud` (EAS servers; needs `distribution: eas`). `call-scope`: one per brand when you call it once per brand. |
| Store releases | [`native-publish.yml`](docs/workflows/native-publish.md) | `credentials-source`: `secrets` (default; ASC / Play keys as GitHub secrets) or `eas` (keys stored on EAS; one `EXPO_TOKEN` for every team). `record-scope`: one per brand when you call it once per brand. `mode: auto` + `ota-baseline`: `github-release` (the store build record on the tag's release) or `eas-channel` (what the EAS channel already serves) to skip the build when only JavaScript changed. |
| Releasing an uploaded build (App Review, Play production) | [`store-release.yml`](docs/workflows/store-release.md) | Dry run by default; `dry-run: false` submits the iOS version for review and promotes the Android build `android-from-track` → `android-to-track` with `android-rollout`. `github-environment` puts the job behind required reviewers. |
| OTA previews on pull requests | [`expo-ota-preview.yml`](docs/workflows/expo-ota-preview.md) | `ota-backend: github-release` (default; tokenless, **public repositories and previews only**) or `eas` (EAS Update; private repositories, and the only backend for production). See [Choosing an OTA backend](#choosing-an-ota-backend). |
| Production OTA updates | the [`eas-update`](actions/eas-update/README.md) action, gated on `native-publish.yml`'s `decision` output | Run the job in a GitHub Environment with required reviewers. [`eas-channel-fingerprint`](actions/eas-channel-fingerprint/README.md) answers "can this commit ship as an OTA on channel X?" on its own. |
| A gate against orphaning published OTAs | [`expo-fingerprint-guard.yml`](docs/workflows/expo-fingerprint-guard.md) | Fails a pull request that moves the native runtime fingerprint, unless labelled. |
| Store screenshots | [`store-screenshots.yml`](docs/workflows/store-screenshots.md) | A `capture-scenes` manifest: iOS through your e2e project on a simlock farm, Android on simlock or over adb; optional gated store upload. |
| Cleanup | [`pr-closed-cleanup-reusable.yml`](docs/workflows/pr-closed-cleanup-reusable.md) + [`preview-sweep-reusable.yml`](docs/workflows/preview-sweep-reusable.md) (GitHub Release previews); [`eas-channel-cleanup-reusable.yml`](docs/workflows/eas-channel-cleanup-reusable.md) (EAS channels) | The first cancels a closed pull request's runs on a shared fleet, whatever else you use. |

Every calling job needs a `permissions:` block granting at least what the
called workflow's jobs request — see the table in
[docs/examples/README.md](docs/examples/README.md#permissions-at-a-glance).

## What changed in v6.2.x

- **v6.2.0** — `package-manager-cache` on `ios-e2e.yml`, `android-e2e.yml` and `expo-base-plan.yml` (default `true`).
  Set it to `false` where the registry is faster than the cache: in a large private repository the restore took 24 s
  and the install after it 9 s, while an install without the cache took 21 s, and 11 s with only the app's packages.
  The e2e jobs now look for the result of `e2e-env-job` every 10 s instead of every 30 s: up to 360 API calls an hour
  for each waiting job and each 100 jobs of the run.

## What changed in v6.1.x

- **v6.1.0** — `git-cache-key` on `ios-e2e.yml`, `android-e2e.yml` and `expo-base-plan.yml`. Save `.git` with
  `actions/cache/save` on your default branch, after a checkout with `persist-credentials: false` because every
  pull request can read the entry, and pass the key's prefix: the plan and e2e jobs restore it before their
  checkout and fetch only what is missing. In a large private repository a checkout went from about 34 s to 13 s.

## What changed in v6.0.0

An e2e suite now waits in the farm's own queue and starts with the devices it gets. Before,
it polled the farm's free count without a place in that queue, so runs that lease directly
took each device first, and it held devices while it waited for the rest (#360, #324).

To move a caller to `@v6.1.0` (one that uses `simulator-device` has nothing to do but step 1):

1. Delete `e2e-capacity-wait-minutes` and `e2e-full-capacity-wait-minutes` from calls to
   `ios-e2e.yml` and `android-e2e.yml`, and `targets`, `capacity-wait-minutes` and
   `full-capacity-wait-minutes` from calls to `e2e-suite`. `queueMs` and `restMs` of
   `simlockDevices()` replace them, with defaults of 20 and 5 minutes. Both must be positive:
   `0` no longer means "start at once".
2. Wrap the engine in the e2e config: `leaseFirst(mobile({ …, device: farm }), farm)`. See
   [`leaseFirst`](packages/e2e-simlock/README.md#leasefirstengine-farm). Without it a run waits
   for every worker's device before it starts.
3. Keep `e2e-workers` times the targets that run at once within what the farm runs at once,
   of that platform and in total: the workflows no longer lower it or split the farm between
   targets. A shared `e2e-concurrency-group` runs the targets one at a time.

## What changed in v5.0.0

**Maestro is gone.** E2E tests and iOS store captures run one way: a tester-army
suite from Linux against devices leased from a simlock farm. `v4` stays frozen at
`v4.20.1`, so a caller on it keeps working until it moves.

To move a caller to `@v5.4.0`:

1. Rename the calls: `ios-maestro.yml` is `ios-e2e.yml`, `android-maestro.yml` is
   `android-e2e.yml`. Their result jobs are now `iOS E2E result` and `Android E2E
   result`, so update any required check, `needs` or `workflow_run` that names one.
2. On both, delete `test-framework`, `flows-dir` and the other flow inputs,
   `shard-count`, `balance-shards`, `junit-report`, `maestro-*`, `ios-driver`,
   `android-driver`, `device-cloud-*`, `redroid-*`, `emulator-*`, `simulator-*`,
   `simslim-*`, `test-runner-labels`, `e2e-required`, `include-tags`, `exclude-tags`,
   `pre-test-command`, `app-warm-seconds`, `infra-retries`, `settle-before-flow` and
   `shard-manifest-dir`. Replace
   `test-timeout-minutes` with `e2e-timeout-minutes`. `e2e-dir`, `simlock-url` and
   the `simlock-token` secret are now required. Rename `runner-labels` to
   `build-runner-labels` and the `maestro-secrets-env` secret to `e2e-secrets-env`; drop `device-cloud-api-key`.
   A target's `flowsDir` no longer means anything: remove it.
3. `android-abis: auto` now means `arm64-v8a`, the ABI of the farm's emulators, on
   `android-e2e.yml` and `seed-native-cache.yml` alike. iOS builds are always `arm64`:
   delete `ios-simulator-archs` everywhere.
4. On `store-screenshots.yml`, iOS entries are always captured by the e2e project.
   Delete `test-framework`, `capture-mode`, `capture-runner-labels`, `screenshots-dir`,
   `scenes-*-pattern`, `launch-settle-seconds`, `deeplink-confirm-*`, `maestro-*`,
   `simslim-*` and `simulator-*`, in the config file too, where an unknown key fails
   closed. Pass `e2e-dir`, `simlock-url` and `simlock-token`,
   and rename the `maestro-secrets-env` secret here too. An iOS `landscape` entry, a `flow` scene, a
   `{"id", "env"}` locale object and a `seed-command` with iOS entries now fail closed,
   as do iOS and Android entries in one call. For Android farm captures replace
   `test-framework: e2e` with `android-driver: simlock`. Direct Android captures
   (`avd` and `redroid`) still accept deep links only.
5. Runner label: pass `trf-macos-arm64-4x7` (the shape label) rather than
   `macos-maestro` where a fleet advertises it.

6. If the resolved Android ABIs change, run the warm-up on the default branch
   after bumping the pin. The new ABI set has its own native key.

Removed actions: `run-maestro-ios`, `run-maestro-android`, `run-maestro-android-redroid`,
`run-maestro-device-cloud`, `maestro-flow-timings`, `capture-screenshots-ios`, and
`scripts/maestro/`. `redroid-container` stays for an Android store capture.

Removed from actions that stay: `allow-multiline`, `append-to` and the `lines` output of
`apply-secret-env`; `screenshots-dir`, `locale-env` and `maestro-*` of
`capture-screenshots-android`; `test-framework`, `driver` and `shadow` of `e2e-suite`.

## What changed in v5.4.x

- **v5.4.0** — iOS and Android can build alongside a backend deploy, then wait
  for a job in the same run and load its test data before the suite.
  See the [caller example](actions/job-env/README.md#calling-an-e2e-workflow).

## What changed in v5.3.x

- **v5.3.0** — `simulator-device` on `ios-e2e.yml` runs the suite on a simulator inside the e2e
  job's own Mac runner, so one Mac and GitHub-hosted Linux are enough. `simlock-url` and
  `simlock-token` are required only without it. Set up in [docs/one-mac.md](docs/one-mac.md).

## What changed in v5.2.x

- **v5.2.0** — `e2e-in-plan-job` on `ios-e2e.yml` and `android-e2e.yml`, off by default. The job
  that repacks a target with a published base also runs its suite, so a warm run waits for one
  runner less per platform. The suite then runs on `repack-runner-labels`. Update anything that
  names the `E2E suite` job: with a warm base that job is skipped. A target without a published
  base, and any call with `e2e-concurrency-group`, keeps the separate job.
  `native-dev-release.yml` no longer publishes a dev build or OTA preview as the latest release.

## What changed in v5.1.x

- **v5.1.0** — two inputs on `ios-e2e.yml` and `android-e2e.yml`, both off by default.
  `e2e-concurrency-group` queues the `E2E suite` job alone, so runs plan, repack and build
  beside each other while one suite holds the farm; move a `concurrency` group off the calling
  job when you set it. `e2e-retry-engine-failures` runs the tests of a suite that failed on
  engine or farm errors alone once more; a failed assertion never starts it.
  `seed-native-cache.yml` looks the iOS compile caches up on the Mac before it rebuilds a
  base. Known limit (#414): after a `force-base` run the older app stays in the app cache and
  can be published again if the new base is removed; run `force-base` again then.

## What changed in v5.0.x

- **v5.0.2** — `leaseIdForUdid()` in `@mobile-ci/e2e-simlock/exec` returns the test's own
  lease when two Android workers hold emulators of the same serial. Pass it
  `device.unstable_raw.session` as the third argument: without it, such a duplicate is
  now refused instead of guessed.
- **v5.0.1** — a run with more e2e targets than free farm devices starts one worker per
  target instead of counting 0 free, and an artifact-service 5xx or 429 counts as an
  infrastructure failure. The plan job clears a failed Android SDK setup and tries once more.

## What changed in v4.x

- **v4.20.1** — `native-publish.yml` records iOS store builds submitted from a fleet Mac:
  each target reports its submission as a job output, not as an artifact that a runner
  with a local artifact store keeps to itself. The run now fails and names every target
  without a reported submission. New limit: at most 16 targets per platform in one call;
  split a longer list into calls with distinct `record-scope`s.
- **v4.20.0** — bun as a package manager: every reusable workflow that installs JS
  dependencies resolves `bun` from the `package-manager` input, the root `package.json`
  (`devEngines.packageManager` or `packageManager`) or a lone `bun.lock` / `bun.lockb`,
  installs the declared version with `oven-sh/setup-bun` next to Node, and caches
  `bun pm cache` in `node-pm-cache` keyed on that lockfile. Set `install-command` to
  `bun install --frozen-lockfile`. Yarn, pnpm and npm consumers need no change.
- **v4.19.1** — e2e capacity counts the farm-wide slots: `@mobile-ci/e2e-simlock`'s
  lease queue, the `e2e-suite` capacity gate and the `store-screenshots.yml` e2e captures
  cap a platform's free devices by simlock's `capacity.global` (`maxRunning` minus running
  and reserved devices, warm ones counting as free). A farm whose platform limits add up
  to more than its global cap no longer looks free to one platform while it is full, so a
  slot waits instead of sending a lease the tunnel cuts as `Invalid daemon response`.
  The relay also asks again for a read the gateway answers with `WORKER_UNREACHABLE`
  (the worker holding the device reconnecting), so a one-second worker drop no longer
  fails a test; taps, fills and opens are still sent once.
- **v4.19.0** — `app-store-release` resubmits a rejected version through a fresh
  review submission and gains an opt-in `replace-in-review` (`ios-replace-in-review`
  on `store-release.yml`) that swaps a newer build into a version waiting for or
  in review. Every cancel first checks that the submission holds only that version.
  `native-publish.yml` gains `ios-background-modes`, which fails an iOS build whose
  `UIBackgroundModes` differ from the declared set before anything is uploaded
  (App Review Guideline 2.5.4).
- **v4.18.2** — `@mobile-ci/e2e-simlock` checks every agent-device copy a run
  loads against the farm's RPC protocol before the first lease and fails fast,
  naming each stale copy and the version to pin; its peer range is now
  `agent-device >=0.21.40`. `e2e-suite` reports that, and agent-device's own
  protocol refusal, as a `Setup failure:` that is never retried as
  infrastructure.
- **v4.18.1** — an e2e suite waits out a farm whose only worker is drained
  (simlock's "No worker in the fleet can currently serve this request", as
  during a farm upgrade) and asks again within its queue deadline, instead of
  failing before any test ran.
- **v4.18.0** — a skipped matrix job reads as its plain name (`Build`,
  `Maestro shard`, `Record E2E pass`) instead of an unrendered
  `Build (${{ matrix.target.name }})`: GitHub renders a job name's expressions
  only when the job runs. Every matrix job now has a static name and keys its
  matrix on the target's `name`, so a running job still reads `Build (e2e)`
  or `Maestro shard (e2e, 1)`. With `test-framework: e2e` the result job is
  `iOS E2E result` / `Android E2E result`. A consumer that requires one of
  these checks by name must update the required check. This repository no
  longer runs Dependabot; third-party pins are bumped by hand.
- **v4.17.0** — an e2e suite with at least half its devices free no longer
  starts short at once. The suite leases every worker's device up front and
  keeps that pool for the whole run, so a run started with 1 of 2 workers ran
  serially to the end. `e2e-suite` now keeps polling the farm for up to the new
  `full-capacity-wait-minutes` (default 5) and starts as soon as every device
  is free; when that wait ends it runs with the free devices, as before, and
  says it waited. The wait stops at the `job-timeout-minutes` deadline.
  `ios-maestro` and `android-maestro` take `e2e-full-capacity-wait-minutes`,
  and `e2e-capacity-wait-minutes` for the existing busy-farm wait.

- **v4.16.0** — `detect` no longer clones a repository it will not read.
  `turbo-affected` resolves the force label, the new `affected` input (the
  caller's own verdict) and `always-affected` first, and with `checkout: true`
  checks out blobless only when a pull request still needs detection.
  `ios-maestro` and `android-maestro` take `affected` too, so one detection
  can serve both platforms. On a large monorepo the detect job dropped from
  8-13 min to seconds; a non-PR run clones nothing. See
  [Supplying the verdict](docs/workflows/ios-e2e.md#supplying-the-verdict).

- **v4.15.3** — Infra retries find fork `pull_request_target` PRs even when
  run associations are empty, and compare the run's PR head SHA with the
  current open PR head. Superseded target runs remain skipped.

- **v4.15.2** — Infra retries recognize `pull_request_target` PR heads and
  compare newer runs only within the same event and PR. Runs at the same
  commit and unrelated dispatch or schedule runs no longer suppress retries.

- **v4.15.1** — `rerun-infra-failures` skips superseded PR and push heads
  and older workflow runs, preventing stale retries from cancelling newer
  deployments. Freshness API failures skip with a warning.

- **v4.15.0** — `store-screenshots.yml` accepts `call-scope` to isolate each
  brand/platform call's artifacts, plans, per-run concurrency and capture sessions.
  Uploads collect only that call's screenshots; an empty scope keeps existing names.
  `setup-xcode-pinned` also accepts the selected Xcode when the versioned install is
  missing, while still requiring the exact requested version and build (#357, #370).

- **v4.14.0** — `rerun-infra-failures` takes `scope: all` to re-run the whole run instead
  of only its failed jobs. A fleet whose artifact store scopes artifacts to one run
  attempt needs it: a re-run job there cannot download what attempt 1's jobs uploaded.
- **v4.13.2** — a simlock lease that the farm cannot serve because its daemon or worker
  is briefly down ("Remote daemon is unavailable", "no worker connected", a 52x from the
  tunnel) now waits and asks again within the e2e suite's capacity queue, instead of
  failing the whole run as an infrastructure error before any test starts.
- **v4.13.1** — the iOS `e2e` and `test` jobs (`ios-maestro.yml`) and `capture-ios-e2e`
  (`store-screenshots.yml`) find the app wherever it was stored. They read the
  runner's own artifact store first and fall back to GitHub's when that has no copy.
  This is needed when a self-hosted Linux runner keeps artifacts in a local store
  while the macOS build job uploads to GitHub.
- **v4.13.0** — `store-screenshots.yml` captures Android with `test-framework: e2e`: a new
  `capture-android-e2e` job runs the consumer's e2e project against simlock-farm emulators (input
  `e2e-android-command`), with the same plan, report and PNG checks as iOS and the Maestro lane's
  artifact names, so `upload` is unchanged.
- **v4.12.4** — Android emulators render with `-gpu swangle_indirect` instead of
  `swiftshader_indirect`, which segfaulted qemu on AMD Zen 5 KVM hosts a few seconds after an
  app started drawing. `store-screenshots.yml` gets an `emulator-options` input passed to
  `android-emulator`.
- **v4.12.3** — an e2e suite still running near the job's timeout is no longer killed with no
  report and left `cancelled`. The e2e jobs interrupt it 5 minutes before
  `e2e-timeout-minutes`, counted from the job start, so the partial report is uploaded and
  the run fails with an `Infrastructure failure:` error that `rerun-infra-failures` retries.
  The wait for a busy farm stops at the same deadline. `e2e-suite` gets
  `job-timeout-minutes` and `job-started-at`.
- **v4.12.2** — an e2e run that fails before writing a report now puts the
  `Infrastructure failure:` message and the run's own `ERROR` line in the step summary, in a
  fenced block, and no longer only in the annotation.
- **v4.12.1** — the e2e suite no longer starts on a busy simlock farm with a single worker
  that then hits the job limit. It waits up to `capacity-wait-minutes` (default 10) for
  half the devices an idle farm would give it, then fails as an `Infrastructure failure:`
  that `rerun-infra-failures` retries.
- **v4.12.0** — new `install-cache` action and `install-cache-paths` / `install-cache-key`
  inputs on every reusable workflow that runs `install-command`. They cache files a
  dependency's install script downloads outside the package-manager store (for example
  `llama.rn`'s native artifacts), restored before the install under an exact key and saved
  off pull requests on a miss. Off unless both inputs are set.
- **v4.11.2** — `@mobile-ci/e2e-simlock` sends an exec stdin over simlock's 8 MiB inline cap
  (`EXEC_STDIN_MAX_LENGTH`, simlock 0.6) as a lease file and pipes it with `stdinFile`, so a
  large fixture untar no longer fails with `400 stdin: Too big`.
- **v4.11.1** — corrects two v4.11.0 changes. `build-android-app` now declares the SDK
  packages a self-hosted image must hold before it skips the cache (new
  `android-sdk-required-packages`; empty reads build-tools, the compileSdk platform and
  the NDK from React Native's `libs.versions.toml`), so a bare image no longer makes
  Gradle download them every job. `eas-channel-cleanup-reusable.yml` checks out the full
  repository (blobless) unless `project-id` is set, which also shrinks the checkout to
  `eas.json` and creates the app directory when the repository has none; `install-command`
  no longer changes the checkout.
- **v4.11.0** — less to download and run on the fleet. `eas-channel-cleanup-reusable.yml`
  checks out blobless and sparse (`eas.json` and the app config files of `app-dir`) and,
  with the new `project-id` and `project-slug` inputs, runs eas-cli against a generated
  minimal `app.json`, so a PR close no longer needs a workspace install or a full
  checkout; a non-empty `install-command` keeps the full checkout and install. On a
  self-hosted runner whose image already carries a usable Android SDK (executable
  `sdkmanager`, accepted licence, writable root, every required package),
  `build-android-app` and `expo-base-plan` skip the SDK cache restore, setup and save.
  `expo-base-binary` gains `metadata-only`: a `repack: false` plan learns from the
  manifest whether a base exists and pulls nothing.
- **v4.10.2** — one pnpm store for every Linux architecture. `node-pm-cache` keys a
  Linux pnpm store `node-pm-v2-Linux-pnpm-<lockfile>` and passes `actions/cache` a
  `~/`-relative path, since the literal path is part of a cache entry's version and
  `/home/runner` never matched `/home/admin`. A seed fetches x64 and arm64 binaries, so
  either architecture restores the other's store instead of downloading every package.
  The new key misses once: the first trusted run reseeds, per cache. A runner only reads
  its own node's cache, so a new lockfile still misses on a node no main job has reached.
- **v4.10.1** — `tolerateTestFailures` on an e2e target tolerates only failing tests:
  a run with no report, no test executed or a run error now fails, with an
  `Infrastructure failure:` annotation that `rerun-infra-failures` retries once, on
  every e2e target. The `@mobile-ci/e2e-simlock` provider sends an upload the tunnel cut
  off (a 524) again with backoff, asks for another device when the farm grants an emulator
  gone from adb, and `/exec`'s lease lookups survive a tunnel cut. E2E session names carry
  the platform, so overlapping iOS and Android jobs of one run no longer refuse each
  other's leases, and the infrastructure annotation quotes the run's error. In
  `/steps`, a drag the node did not follow for a quarter of its length is a list's end,
  so a bounce no longer throws `still out of place after 3 drags`.
- **v4.10.0** — a tunnel blip no longer fails a suite: the `@mobile-ci/e2e-simlock`
  relay retries read-only agent-device commands (`snapshot`, `screenshot`, `get`,
  `is`, ...) cut off by the tunnel, never a mutating one. `rerun-infra-failures`
  retries a job that hit `timeout-minutes`, which leaves the run `cancelled`: let a
  `workflow_run` caller run for `cancelled` too. `build-ios-app` retries `pod install`
  once on CocoaPods' `path name contains null byte`. `ios-maestro.yml` and
  `android-maestro.yml` output `e2e-artifact-prefix`. In `/steps`, `scrollToCentered`
  drags from clear of the band and accepts a list's end (gaining `dragX`), and
  `scrollToMiddle`, `scrollAbove`, `retry` and `measureRecording` (stalled recordings)
  are new. `/exec` takes a `tool`: `simctl` on iOS, `adb` on Android by default.
- **v4.9.1** — fixes `github-release-publish`, which failed every
  `ota-backend: github-release` preview on runners with bash 5.2 (Ubuntu 24.04)
  since v4.9.0, and makes `e2e-simlock-install` fail instead of installing an
  empty package when `jq` is missing. `github-release-publish` also accepts its
  documented empty `prune-prefix` default again.
- **v4.9.0** — one e2e job for iOS and Android on a simlock farm:
  `android-maestro.yml` takes `test-framework: maestro|e2e|both` like
  `ios-maestro.yml`, and both run the new `e2e-suite` action. The device
  provider ships in this repository as `@mobile-ci/e2e-simlock` (installed by
  `e2e-simlock-install` from the workflow's own tag, no npm), with a farm lease
  queue, machine-wide transfer slots, tunnel-reset retries and the `/steps`
  helpers; consumers delete their copied provider and import it. Also: no
  pipe into an early-exiting `grep` anywhere (a `pipefail` SIGPIPE read as a
  miss), and `setup-gradle` 6.4.1.
- **v4.8.0** — iOS e2e can run on a [simlock](https://github.com/callstack/simlock)
  simulator farm instead of Maestro: `test-framework: e2e|both` on
  `ios-maestro.yml` (default `maestro`) runs a tester-army `e2e` suite from Linux
  (`e2e-dir`, `e2e-runner-labels`, `e2e-workers`, `simlock-url`, secret
  `simlock-token`). A run passes on its report, not its exit code alone, and an
  `if: always()` step releases the leases a cancelled run left behind.
  `store-screenshots.yml` gains the same `test-framework: e2e` capture driver.

- **v4.7.0** — Maestro shards can balance on recorded flow durations
  (`balance-shards: true` on `ios-maestro.yml` / `android-maestro.yml`, new
  `maestro-flow-timings` action; default-branch runs record, every run reads).
  `rerun-infra-failures` no longer retries a job whose failures name a test
  error beside an infra cause (a job whose only failure mentions a network
  error still reads as infra), and the e2e and screenshot status jobs report
  as roll-ups,
  so a lost runner on a shard is now actually retried. A lost Android
  emulator stops its shard as an `Infrastructure failure:` and uploads the
  emulator log, its process state, crash dumps and any cgroup OOM kills.
  `android-emulator` logs the emulator and system-image revisions.
  `build-android-app` retries SDK components Gradle failed to download.

- **v4.6.0** — `e2e-result-cache` identities are deterministic (Hermes is
  exported with source maps), so pass records can hit; `expo-fingerprint-guard`
  reads its override label with Node, without `gh`; the warm-up and release
  jobs cache the package-manager store, and iOS builds keep React Native's
  prebuilt tarballs (`rn-prebuilt-cache`); `pr-closed-cleanup` force-cancels
  runs stuck in `queued`; `store-release.yml` takes environment-held,
  base64 (`ASC_API_KEY_BASE64`) and bundle-id (`ios-bundle-id`) credentials,
  and `ios-release-type` now defaults to keeping an existing version's type
  (pass `ios-release-type: MANUAL` to keep v4.5's behaviour, since an existing
  `AFTER_APPROVAL` version would otherwise release itself once approved);
  new `rerun-infra-failures` action and weekly CI metrics report. Markdown
  no longer enters the native key's build-action hash, so later releases stop
  orphaning published bases; the key moves once with this one, and each
  app's first warm-up after the bump republishes its base.

- **v4.5.0** — opt-in content-addressed Maestro pass records skip build, repack
  and test shards when production app output and the complete test contract
  match a validated previous pass. Cache errors run the suite.

- **v3 → v4.0.0** — the one breaking change: `store-screenshots.yml` captures
  Android on the `avd` driver and the x86_64 KVM pool by default. A Redroid
  caller now passes `android-driver: redroid` with its `linux-aarch64`
  runner labels ([migration](docs/workflows/store-screenshots.md#migrating-from-the-redroid-defaults)).
  `android-maestro.yml` already defaulted to `avd`.
- **v4.1.0** — repack guards: two targets with different `appId` sharing one
  native key fail closed (`assert-distinct-fingerprints.yml` runs the same
  check before a release); package-manager, Android SDK and Gradle caches are
  restored everywhere but saved only off pull requests; native compile
  parallelism is bounded to the runner's cgroup (no more OOM-killed Android
  builds); a self-reference pinned to a tag that lacks the action fails
  `self-test`. Also: the `device-cloud` test driver, masked
  `build-secrets-env` / `maestro-secrets-env`, the sticky preview comment,
  `force-label`, Maestro tag selection and JUnit reports, `native-publish.yml`
  `targets` / build number / OTA decision, and `preview-sweep-reusable.yml`.
- **v4.2.0** — EAS Update: the `eas-update`, `eas-channel-fingerprint`,
  `eas-profile-env` and `ota-runtime-version` actions, `expo-ota-preview.yml`
  `ota-backend: eas`, `native-publish.yml` `ota-baseline: eas-channel`, and
  `eas-channel-cleanup-reusable.yml`. EAS distribution and credentials:
  `native-dev-release.yml` `distribution: eas` / `build-location: cloud`,
  `native-publish.yml` `credentials-source: eas` and `record-scope`, and
  outputs on both. `ios-maestro.yml` `tolerate-test-failures`. The Gradle cache
  is restored on pull requests but no longer saved there. **Runtime versions
  now come from the project's own `expo-updates`**, not the pinned
  `@expo/fingerprint`: the first `mode: auto` run after upgrading may build
  natively once, and a preview comment may not match a dev build published
  before v4.2.0 (`native-publish.yml`'s `fingerprint-version` is now ignored).
- **v4.3.0** — `call-scope` on `native-dev-release.yml`, `ios-maestro.yml` and
  `android-maestro.yml`, so several calls in one run (a per-brand or
  per-package matrix) never collide on artifacts, tags or concurrency; per-target
  `flowsDir`, `tolerateTestFailures` and `buildStrategy` in `targets[]`, so one
  call can cover a monorepo with bare and Expo apps. Native compile slots are
  sized by memory per heavy translation unit (`native-compile-memory-per-job`,
  default 3584 MiB), so a cold react-native-skia build fits 8 GiB; such cold
  native builds run with fewer parallel compiles and take a few minutes longer.
  Its in-process Kotlin ran an Expo app's Gradle daemon out of metaspace on the
  template's 512 MiB, so on v4.3.0 an Expo app still needed a raised
  `MaxMetaspaceSize` or a `kotlin.compiler.execution.strategy=daemon` opt-out.
- **v4.3.1** — fixes v4.3.0's metaspace regression: Kotlin compiles in its own
  daemon again, with that daemon's heap capped at 1536 MiB
  (`-Dkotlin.daemon.jvm.options=-Xmx1536m`, below any Kotlin daemon setting
  the project makes itself) instead of inheriting the Gradle daemon's, and the
  native compile reserve returns to 5 GiB. An Expo app on the template's
  `org.gradle.jvmargs` builds natively on 8 GiB with no metaspace raise and no
  `kotlin.compiler.execution.strategy` opt-out; drop either workaround.
- **v4.4.0** — adds `store-release.yml`: submits an already-uploaded iOS
  build for App Review and promotes an Android release between Play tracks
  (optionally as a staged rollout) through the App Store Connect and Google
  Play APIs from a Linux runner, dry-run by default.
- **v4.4.1** — moves `actions/cache/restore` and `actions/cache/save` to
  v6.1.0 and the composite actions' `actions/upload-artifact` to v6.0.0, so no
  step runs on Node 20 any more (runners need >= 2.327.1). Cache keys and
  entries are unchanged: caches saved by earlier releases still restore.
- **v4.4.2** — `build-android-app` always builds with
  `-Pandroid.enableShrinkResourcesInReleaseBuilds=false`, so a base built for
  an app that turns resource shrinking on still repacks (apktool cannot relink a
  shrunk resource table). The android native key changes once, so the next
  run per key builds natively and publishes an unshrunk base.

No input was removed after v4.0.0, and the only default changed since is
v4.6.0's `ios-release-type` (above), so within v4 bumping the pin is the whole
migration, plus `ios-release-type: MANUAL` for a `store-release.yml` caller
that relied on the old default.

## Pick your tier

- **À la carte** — consume individual composite actions and keep your own
  job/workflow structure. Use this if you already have a working pipeline and
  want to adopt one piece at a time (e.g. just the simulator lifecycle, or
  just the native-app cache).
- **Whole pipeline** — consume the reusable workflows in the
  [catalog below](#reusable-workflow-catalog) via `workflow_call` and collapse
  your own workflow to a thin `uses:` wrapper with inputs. Use this for a new
  pipeline or when migrating a pipeline that already matches this shape
  closely; start from [docs/examples/](docs/examples/README.md).
- **Native Swift / Xcode** — an app with no React Native, no Expo, no Node and
  no CocoaPods is a first-class consumer too. Compose `xcode-cache`,
  `swift-test`, `simulator-lease`, `xcodebuild-test`,
  `xcodebuild-affected-tests`, `apple-signing` and
  `xcode-archive-upload` à la carte, or take the whole pipeline with
  [`swift-ios.yml`](docs/workflows/swift-ios.md). Nothing in that lane installs
  a JS toolchain or reads an Expo fingerprint.

## Action catalog

| Action                         | Purpose                                                                                     |
| ------------------------------- | --------------------------------------------------------------------------------------------- |
| [`setup-xcode-pinned`](actions/setup-xcode-pinned/README.md)     | Select a pre-installed Xcode by exact version+build; hard-assert the match. |
| [`native-fingerprint`](actions/native-fingerprint/README.md)     | Tokenless `@expo/fingerprint` hash of an app's native surface. |
| [`node-pm-cache`](actions/node-pm-cache/README.md)                | Restore the package-manager store on every event, save it only off pull requests (bounded, non-fatal). |
| [`install-cache`](actions/install-cache/README.md)                | Restore files a dependency's install script downloads outside the store (e.g. a postinstall's native binaries) before the install, keyed by you; the workflow saves them off pull requests. |
| [`native-app-cache`](actions/native-app-cache/README.md)         | Restore/save the canonical native `.app`/`.apk` keyed on profile/os/arch/toolchain/fingerprint. |
| [`setup-ccache-ios`](actions/setup-ccache-ios/README.md)         | Bounded, compressed ccache install + restore/save for `xcodebuild`. |
| [`xcode-cache`](actions/xcode-cache/README.md)                   | Restore/save DerivedData + resolved Swift Package clones + the Xcode 26 compilation cache (CAS), keyed on toolchain + project fingerprint; `github` or network-free `local` backend. Emits the `xcodebuild` arguments that point Xcode at all three. |
| [`swift-test`](actions/swift-test/README.md)                     | `swift test --parallel` for a Swift Package, `.build` cached on the same key scheme, pass/fail step summary. |
| [`simulator-lease`](actions/simulator-lease/README.md)           | Create an isolated, run-scoped simulator, slim it before its first boot (`simslim on`, one boot), wait for `bootstatus -b` and verify it; paired `mode: release` shuts the lease down and deletes it. |
| [`xcodebuild-affected-tests`](actions/xcodebuild-affected-tests/README.md) | Maps a pull request's changed files to the `only-testing` list that covers them; an unmapped file, a full-suite path, a push or an unreachable base ref all widen back to the whole suite. |
| [`xcodebuild-test`](actions/xcodebuild-test/README.md)           | `build-for-testing` once, then `test-without-building` against a booted simulator; `mode: build`/`test` splits the two so N shard jobs share one compile; `.xcresult` artifact, summary; zero executed tests fails the job. |
| [`apple-signing`](actions/apple-signing/README.md)               | Throwaway keychain from the caller's `.p12`/profile/ASC key, profile ↔ App ID assertion, paired `mode: remove` teardown. No secret is echoed. |
| [`xcode-archive-upload`](actions/xcode-archive-upload/README.md) | `xcodebuild archive` + `-exportArchive` straight to App Store Connect with an ASC API key, or local export only. |
| [`build-ios-app`](actions/build-ios-app/README.md)               | Release, ad-hoc-signed (entitlements preserved) iOS Simulator `.app` via `xcodebuild`, embedded jsbundle verified. |
| [`build-android-app`](actions/build-android-app/README.md)       | Release `.apk` via `gradlew`, embedded JS bundle verified, pinned `cmdline-tools-version`. |
| [`expo-native-key`](actions/expo-native-key/README.md)           | The one key a base binary is published and looked up under: `@expo/fingerprint` of the native surface, folded with the build action, the pinned toolchain and the fingerprint config's hash. |
| [`expo-base-binary`](actions/expo-base-binary/README.md)         | Fetch or publish the immutable base binary for a native key — GHCR OCI artifact (default) or default-branch workflow artifact. An unreadable store is never an absent base. |
| [`expo-repack`](actions/expo-repack/README.md)                   | Turn a published base into this commit's binary without compiling native code: re-bundle the JS, rewrite the embedded Expo config, assert it, re-sign on Android. |
| [`android-emulator`](actions/android-emulator/README.md)         | Standalone headless AVD lifecycle (`mode: start` / `mode: stop`) — fail-closed `emulator -accel-check` preflight, guest RAM/cores sized from the container's cgroup limits, optional host-wide `flock` emulator slot, job-scoped teardown — used by `store-screenshots.yml`'s `avd` capture leg. |
| [`e2e-suite`](actions/e2e-suite/README.md) | The e2e job of `ios-e2e.yml` and `android-e2e.yml`: validates the call, runs a tester-army e2e suite against iOS simulators or Android emulators leased from a simlock farm (a run passes only when its command exits 0 and its report says it passed), and releases a killed run's leases. |
| [`e2e-simlock-install`](actions/e2e-simlock-install/README.md) | Installs [`@mobile-ci/e2e-simlock`](packages/e2e-simlock/README.md), the simlock `DeviceProvider` shipped in this repository, into an e2e project from the action's own ref; fails closed before the project's own install. |
| [`redroid-container`](actions/redroid-container/README.md)       | Standalone Redroid container lifecycle (`mode: start` / `mode: teardown`) — run-scoped naming, prewarm manifest, kernel-assigned loopback adb port — for jobs that drive the booted device themselves. |
| [`capture-screenshots-android`](actions/capture-screenshots-android/README.md) | Drives an already-booted Android device (Redroid/AVD/physical) through a scene manifest — `wm size`/`wm density` device shaping, per-app locales, demo-mode status bar, per-cell seed hook — into a fixed `raw/android/<device-slug>/...` layout. |
| [`compose-media`](actions/compose-media/README.md) | Frames raw captures in fastlane frameit's real device frames (iPhone 6.9", iPad 13"; transparent or plate background) and encodes web media: AVIF + WebP stills, and WebM (AV1, VP9 fallback) + faststart H.264 MP4 + WebP poster clips. Every file is held to a byte budget, and the action fails closed. Captions stay app-side. Also usable locally from `scripts/media/`. |
| [`asc-dedupe-screenshots`](actions/asc-dedupe-screenshots/README.md) | Post-upload App Store Connect duplicate-screenshot verify/repair gate — self-signed ES256 JWT, `curl`/`jq`/`openssl` only; deletes all but the oldest copy of every `deliver` retry duplicate and fails closed so the flaky upload lane gets fixed. |
| [`app-store-release`](actions/app-store-release/README.md) | Submits an uploaded iOS build for App Review through the App Store Connect API (Node, no fastlane): finds or creates the version, attaches the newest valid build, sets release type and phased release, submits; dry run by default, idempotent on a version already in review. |
| [`play-store-release`](actions/play-store-release/README.md) | Promotes an uploaded Android build between Google Play tracks through the edits API (Node, no fastlane): highest version code on the source track, release notes copied, completed or staged rollout; dry run by default, idempotent. |
| [`rerun-infra-failures`](actions/rerun-infra-failures/README.md) | Re-run a failed run's failed jobs once when every failure is infrastructure (lost runner, exec format, timeout, ...); never retries a test failure. |
| [`rn-prebuilt-cache`](actions/rn-prebuilt-cache/README.md) | Restore React Native's prebuilt iOS tarball cache for the installed `react-native` version; the calling job saves it off pull requests. |
| [`runs-on-cache-bypass`](actions/runs-on-cache-bypass/README.md) | Opt-in: runs a SHA-pinned `runs-on/action` on a RunsOn `extras=s3-cache` runner so artifact upload/download work behind its cache proxy; a no-op elsewhere. |
| [`job-env`](actions/job-env/README.md) | Waits for a job of the calling run and exports its test data from one `KEY=VALUE` artifact file. |
| [`apply-secret-env`](actions/apply-secret-env/README.md)         | Masks and exports a secret's `KEY=VALUE` entries (multi-line via `KEY<<DELIMITER`) with a collision-proof `$GITHUB_ENV` delimiter, fails closed without echoing a malformed line, and emits a SHA-256 digest of the values — the one parser behind `build-secrets-env`, `e2e-secrets-env` and `EAS_EXTRA_ENV`. |
| [`turbo-affected`](actions/turbo-affected/README.md)             | Fail-closed `turbo ls --affected` detection gating a pipeline to touched packages. |
| [`load-consumer-config`](actions/load-consumer-config/README.md) | Reads a consumer-owned JSON config file out of the checkout and validates it against an allowlist of keys, so a reusable workflow can resolve its inputs from a checked-in file instead of JSON-in-YAML `with:` blobs. |
| [`expo-ota-manifest`](actions/expo-ota-manifest/README.md)       | Generate Expo Updates protocol v1 manifests per platform from an `expo export` output — EAS-free, tokenless OTA hosting. |
| [`eas-update`](actions/eas-update/README.md)                     | Publish an EAS Update (`eas update --json`) to a channel, auto-creating it or pointing it at a branch, under an `eas.json` profile's env and environment; outputs update/group ids, runtime versions, manifest URLs and `expo-dev-client` deep links per platform; fails closed on a missing token, unparsable output or a missing platform. |
| [`eas-channel-fingerprint`](actions/eas-channel-fingerprint/README.md) | "Can this commit ship as an OTA on channel X?": the project's `expo-updates` runtime version vs the latest update and build on the channel; `decision=ota\|native` with a reason, `native` whenever EAS cannot be read. |
| [`ota-runtime-version`](actions/ota-runtime-version/README.md)   | The one runtime-version source for every OTA path: the project's own `expo-updates runtimeversion:resolve` per platform or target, under an `eas.json` profile's env — used by both `expo-ota-preview.yml` backends, both `native-publish.yml` baselines, `native-dev-release.yml`'s build marker and `eas-channel-fingerprint`. |
| [`eas-profile-env`](actions/eas-profile-env/README.md)           | Resolve `eas.json` build profiles through `extends`: merged env, channel and EAS environment, failing closed on cycles, unknown profiles and malformed env — shared by `native-publish.yml`, `eas-update` and `eas-channel-fingerprint`. |
| [`github-release-publish`](actions/github-release-publish/README.md) | Publish a directory to a GitHub Release as flat-named assets under a stable tag, pruning older previews. |
| [`pr-preview-comment`](actions/pr-preview-comment/README.md)     | One sticky pull-request comment, found by a hidden marker and edited in place, whose sections each workflow owns (OTA update, native dev build); verified read-modify-write with retry against concurrent writers. |

Each action has its own `README.md` under `actions/<name>/` with the full
input/output table and a usage example.

## Reusable workflow catalog

| Workflow                          | Composes                                                                          |
| ----------------------------------- | ------------------------------------------------------------------------------------ |
| [`ios-e2e.yml`](docs/workflows/ios-e2e.md)           | `turbo-affected` → `expo-base-plan.yml` (`expo-native-key` → `expo-base-binary` fetch → `expo-repack`, on Linux) → `e2e-suite` \| no base found: `build-ios-app` → `e2e-suite`. |
| [`android-e2e.yml`](docs/workflows/android-e2e.md)   | `turbo-affected` → `expo-base-plan.yml` (`expo-native-key` → `expo-base-binary` fetch → `expo-repack`, on Linux) → `e2e-suite` \| no base found: `build-android-app` → `e2e-suite`. |
| [`expo-base-plan.yml`](.github/workflows/expo-base-plan.yml)  | The shared decision the e2e and screenshot workflows call, not something a consumer normally calls directly: one leg per target on the Linux pool — `expo-native-key` → `expo-base-binary` fetch → `expo-repack` when a base exists, and a `native-targets` output naming the keys that still need a Mac or a Gradle build. |
| [`seed-native-cache.yml`](docs/workflows/seed-native-cache.md) | The warm-up: builds natively for every key that has no base yet and **publishes the base binary** pull requests repack, on a schedule or dispatch. Run it on the default branch after a native change so the next pull request takes no Mac slot. |
| [`swift-ios.yml`](docs/workflows/swift-ios.md)               | Native Swift / Xcode, no JS toolchain: `build` (`setup-xcode-pinned` → `xcode-cache` restore → `swift-test` → `xcodebuild-test` `mode: build` → `xcode-cache` save) → `test` (one matrix shard per `shards-json` entry: `xcode-cache` restore → `simulator-lease` → optional `xcodebuild-affected-tests` on a pull request → `xcodebuild-test` `mode: test`), both secretless, then an opt-in `publish` (`apple-signing` → `xcode-archive-upload` → optional tag + GitHub Release). N shards share one compile through the restored DerivedData cache. |
| [`native-publish.yml`](docs/workflows/native-publish.md)     | `plan` (targets, `eas.json` profile env with `extends`, build number, optional OTA decision against the store build record or, with `ota-baseline: eas-channel`, the EAS channel) → per-target `eas build --local` → `eas submit`, with an Android Play-policy lint gate and 64-bit ABI verification, then an optional store build record on the release. Signing and store keys from GitHub secrets or EAS-stored credentials. |
| [`store-release.yml`](docs/workflows/store-release.md) | The step after `native-publish.yml`: `app-store-release` (App Store version, build, review submission) and `play-store-release` (Play track promotion with a staged rollout) in one dry-run-by-default job on a Linux control runner, optionally behind a GitHub Environment's required reviewers. |
| [`native-dev-release.yml`](docs/workflows/native-dev-release.md) | Per-platform `eas build --local` (or an EAS cloud build) of the development profile → publish to a pruned GitHub Release, or to EAS internal distribution with an install link. |
| [`store-screenshots.yml`](docs/workflows/store-screenshots.md) | `build-ios-app` → an e2e capture matrix on a simlock farm, or `build-android-app` → an e2e capture on simlock or `android-emulator` (default, `avd`) or `redroid-container` (`android-driver: redroid`) + `capture-screenshots-android` matrix (one job per `capture-manifest` device, looping locales x appearances x scenes) → optional gated `upload` (consumer's fastlane `deliver` lane, with an optional fail-closed App Store slot-resolution check and an optional App Store Connect duplicate-screenshot verify/repair gate). |
| [`expo-ota-preview.yml`](docs/workflows/expo-ota-preview.md) | `ota-runtime-version` → `expo export` → `expo-ota-manifest` → `github-release-publish` → `pr-preview-comment` (deep link, QR, runtime version and the matching dev build in one sticky comment). EAS-free, tokenless OTA JS preview loaded by a development build through `expo-development-client`; `ota-backend: eas` publishes it with `eas-update` instead, for private repositories. |
| [`expo-fingerprint-guard.yml`](docs/workflows/expo-fingerprint-guard.md) | `native-fingerprint` on the pull-request head → `native-fingerprint` on a merge-base `git worktree` → hash comparison + `fingerprint:diff`. Fails a pull request that silently moves the native runtime fingerprint out from under published OTA updates, unless an override label acknowledges it. |
| [`assert-distinct-fingerprints.yml`](docs/workflows/assert-distinct-fingerprints.md) | Release-pipeline pre-flight: one `expo-native-key` per target, then `assert-distinct-fingerprints` fails when two targets with different `appId` share a native key. Runs before any build starts. |
| [`pr-closed-cleanup-reusable.yml`](docs/workflows/pr-closed-cleanup-reusable.md) | Cancels queued/in-progress workflow runs left behind on a closed PR's branch, so a serialized self-hosted fleet does not starve on zombie runs, and opt-in deletes the PR's `expo-ota-preview.yml` releases once every run of the PR has stopped. Zero required inputs — everything is derived from the calling workflow's `pull_request: closed` event context. |
| [`eas-channel-cleanup-reusable.yml`](docs/workflows/eas-channel-cleanup-reusable.md) | Deletes a closed pull request's EAS Update channel and branch (`channel-template`, e.g. `pr-{number}`) and sweeps channels matching a pattern idle for `max-age-days`; never a channel in the deny-list (`production`, `main` by default), one an `eas.json` profile sets, or one EAS marks protected. Dry-run input. |
| [`preview-sweep-reusable.yml`](docs/workflows/preview-sweep-reusable.md) | Scheduled backstop for the cleanup above: deletes `expo-ota-preview.yml` releases of closed PRs and branch previews older than `max-age-days`, never an open PR's or one inside the grace period, capped per run. Dry run by default. |

`store-screenshots.yml` additionally accepts a `config-path` pointing at a
checked-in JSON file holding its app-shaped configuration (targets, capture
manifest, scenes, build and upload knobs), so a caller shrinks to `uses:` +
`config-path` + runner labels + secrets. Precedence is explicit workflow
input > config file value > built-in default; runner labels and timeouts are
deliberately not loadable, because `runs-on` is resolved before any step can
read a file. See
[docs/workflows/store-screenshots.md#config-file](docs/workflows/store-screenshots.md#config-file)
and the schema at
[`schemas/store-screenshots.schema.json`](schemas/store-screenshots.schema.json).

### Choosing an OTA backend

Two ways to ship JavaScript over the air, both loaded by an `expo-updates`
build whose runtime version matches:

| | GitHub Release (EAS-free) | EAS Update |
| --- | --- | --- |
| Pieces | `expo-ota-preview.yml` (default `ota-backend: github-release`): `expo-ota-manifest` + `github-release-publish` | `eas-update`, `eas-channel-fingerprint`, `expo-ota-preview.yml` with `ota-backend: eas`, `native-publish.yml` with `ota-baseline: eas-channel`, `eas-channel-cleanup-reusable.yml` |
| Token | none — the job's `GITHUB_TOKEN` | `EXPO_TOKEN` |
| Repository | **public only**: a device downloads release assets anonymously | public or private |
| Use | pull-request previews for development builds only: a static host sends no protocol headers and supports no code signing, rollout or rollback | previews, and production channels (development, staging, release candidates, per-brand production) with channel/branch management, code signing, rollouts, rollback and the EAS dashboard |
| Cleanup | `pr-closed-cleanup-reusable.yml` + `preview-sweep-reusable.yml` | `eas-channel-cleanup-reusable.yml` |

Pick the GitHub Release backend for a public app that wants previews without
an Expo account; pick EAS Update for a private repository or whenever an
update has to reach store builds. Both resolve the runtime version the same
way (`ota-runtime-version`), produce the same outputs and post the same sticky
preview comment; switching is one input. A job holding an `EXPO_TOKEN` that
can publish to (or delete) a production channel belongs in a GitHub
Environment with required reviewers or a branch policy.

### Package manager

Every reusable workflow above resolves the JS package manager once per job that
installs JS dependencies, after checkout and before `actions/setup-node`. The
result drives pnpm and bun provisioning everywhere, and the
[`node-pm-cache`](actions/node-pm-cache/README.md) dependency cache in every
such job. That cache is restored on every event but saved only off pull
requests, so the default-branch warm-up (`seed-native-cache`) and release runs
are what seed the macOS store that pull-request iOS builds restore. It is saved as a
bounded non-fatal step, so a stalled upload can never cancel a finished job. Resolution order:

1. the `package-manager` input, when set to `yarn`, `pnpm`, `npm` or `bun`;
2. `package.json` at the repository root —
   `devEngines.packageManager.name` first, then `packageManager`, matching
   pnpm's own precedence. Reading it needs `jq` on the runner; without `jq`
   the step emits a `::warning::` and falls through to step 3;
3. exactly one root lockfile — `yarn.lock`, `pnpm-lock.yaml`,
   `package-lock.json` / `npm-shrinkwrap.json` (both mean npm, so having both
   is not ambiguous), or `bun.lock` / `bun.lockb` (both mean bun).

Files a dependency's install script downloads outside the store (a postinstall
fetching native binaries into its own package directory) are not in that cache.
Every workflow that runs `install-command` takes `install-cache-paths` and
`install-cache-key` to restore them before the install and save them off pull
requests; see [`install-cache`](actions/install-cache/README.md).

Those same lockfile names are what the ccache / Pods / Gradle cache keys hash,
so a dependency change re-keys the native caches whichever manager you use.

Nothing to match on, several root lockfiles at once, or an unsupported value
fails the job with an actionable `::error::` instead of guessing. In the jobs
that do configure the dependency cache, the resolved manager's own root lockfile
must exist — the cache key is derived from it — and its absence is reported by
this step rather than by the cache action. Existing
Yarn consumers need no change: a repo with `yarn.lock` (and/or
`packageManager: yarn@…`) resolves to `yarn`, exactly what these workflows
hardcoded before.

`install-command` is a separate knob and still defaults to
`yarn install --immutable` — set it to match your manager:

```yaml
jobs:
    e2e:
        uses: rnw-community/mobile-ci/.github/workflows/ios-e2e.yml@v6.1.0 # v6.1.0
        with:
            targets: >-
                [{"name":"bare","appDir":"apps/mobile","workspace":"MyApp.xcworkspace","scheme":"MyApp","appId":"com.example.app","prebuildCommand":""}]
            e2e-dir: e2e
            simlock-url: https://simlock.example.com
            install-command: pnpm install --frozen-lockfile
        secrets:
            simlock-token: ${{ secrets.SIMLOCK_TOKEN }}
```

When the resolved manager is `pnpm`, pnpm is installed by `pnpm/action-setup`
and the `enable-corepack` step is skipped so pnpm is never provisioned twice.
`pnpm/action-setup` takes its version from the repository-root `package.json`
(`devEngines.packageManager: { name: pnpm, version: … }`, else
`packageManager: "pnpm@…"`), so a pnpm consumer **must** declare one of those
and **must** have `jq` on the runner — the resolve step verifies both up front
and fails with an actionable message rather than letting
`pnpm/action-setup` abort later with `No pnpm version is specified`.

When the resolved manager is `bun`, bun is installed by `oven-sh/setup-bun`
at the version the repository-root `package.json` declares
(`devEngines.packageManager: { name: bun, version: … }`, else
`packageManager: "bun@…"`; the latest bun when neither is set), and the
`enable-corepack` step is skipped. Node is still set up next to it, because
React Native and Expo tooling run on Node. Set `install-command` to
`bun install --frozen-lockfile`; `node-pm-cache` caches `bun pm cache`, keyed
on `bun.lock` (or the binary `bun.lockb`).

`seed-native-cache.yml` is meant to be called from a workflow that is itself
`workflow_dispatch`-triggered (plus optionally `push`/`schedule`) in the
*consuming* repository. GitHub only allows dispatching a `workflow_dispatch`
workflow once it exists on the default branch — merge your caller workflow to
your default branch before expecting to dispatch it.

`pr-closed-cleanup-reusable.yml` must be called from a workflow triggered by
`pull_request: types: [closed]` in the consuming repository — it reads
`github.event.pull_request.head.ref` from that event, so it cannot be
dispatched standalone. This repo's own `pr-closed-cleanup.yml` is a one-line
consumer of it (add `ota-preview-release-tag-prefix` and `contents: write` to
also delete the pull request's OTA previews):

```yaml
# .github/workflows/pr-closed-cleanup.yml
name: pr-closed-cleanup
on:
    pull_request:
        types: [closed]
permissions:
    actions: write
jobs:
    cleanup:
        permissions:
            actions: write
        uses: rnw-community/mobile-ci/.github/workflows/pr-closed-cleanup-reusable.yml@v6.1.0 # v6.1.0
```

## Scope

In scope: the e2e pipelines (`ios-e2e.yml` / `android-e2e.yml` /
`seed-native-cache.yml`) — ad-hoc-signed (entitlements preserved) iOS
simulator / unsigned Android emulator builds, tokenless
fingerprinting, e2e; store publishing (`native-publish.yml`:
`eas build --local` for fleet-compute signed builds + `eas submit` for store
upload); development-build distribution (`native-dev-release.yml`:
`eas build --local`, or an opt-in EAS cloud build, to a pruned GitHub Release
or EAS internal distribution); OTA updates (`expo-ota-preview.yml`, the
`eas-update` action, `eas-channel-cleanup-reusable.yml`); store screenshots;
and the native Swift / Xcode lane. `EXPO_TOKEN` and store credentials are
scoped to publishing jobs. Farm tests use a separate `simlock-token`. Store builds run on your own runner; EAS manages
signing-credential custody (and, with `credentials-source: eas`, the store
keys), not build compute, unless you opt into `build-location: cloud` for a
development build.

## Self-hosted runners

Every action and reusable workflow here assumes a self-hosted fleet: macOS
with Xcode installed for iOS native builds, x86_64 Linux for repacks, Android
builds and e2e suites, and a simlock farm for devices. A direct Android store capture
adds x86_64 Linux with `/dev/kvm` or `linux-aarch64` with `binder_linux` and
privileged Docker.
See [docs/self-hosted-runners.md](docs/self-hosted-runners.md) for host
provisioning: the x86_64 Linux pool the repack path runs on, macOS Xcode
pools, Linux `linux-aarch64` Redroid hosts, the Redroid prewarm manifest
format, and the repo variables this repo's own maintainer-only fleet self-test
job reads.

With a single Mac, `ios-e2e.yml` needs neither the Linux pool nor the farm: see
[docs/one-mac.md](docs/one-mac.md).

## Repo practices

- Semver + a sliding major tag per major (see [CONTRIBUTING.md](CONTRIBUTING.md)
  and [RELEASE.md](RELEASE.md)).
- Every third-party action pinned by full commit SHA with a `# vX.Y.Z` comment.
- `actionlint`, `shellcheck`, and `zizmor` run in CI (`self-test.yml`) on
  every push and PR; a fleet self-test job exists but is
  `workflow_dispatch`-only since the self-hosted runners are shared with the
  consuming repos.
- MIT licensed.

**Versioning note:** examples in this README, the per-action/per-workflow docs
and [docs/examples/](docs/examples/README.md) pin the exact release they were
checked against (`@v6.1.0 # v6.1.0`). A major tag such as `@v6` floats to the
latest release of that major and `@main` can change without a deprecation
window — pin to an exact `vX.Y.Z` tag or a full commit SHA when you need
reproducibility.

## Used in the wild

Real-world adopters — worth reading as usage examples, not as this repo's
own documentation:

- [vitalyiegorov/suuudokuuu](https://github.com/vitalyiegorov/suuudokuuu) — the fleet-validation consumer: iOS + Android e2e on a simlock farm, warm-up, dev release, store publish and store screenshots.
- [budgie-at/budgie](https://github.com/budgie-at/budgie) — iOS e2e + native cache, à la carte tier.
- [rnw-community/rnw-community](https://github.com/rnw-community/rnw-community) — monorepo canary pipeline this catalog was extracted from.
