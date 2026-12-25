# seed-native-cache.yml

`workflow_call` reusable workflow: **the warm-up.** It publishes the base
binary every pull request repacks, and warms the native-app cache on the host
that built it, so a later `ios-e2e.yml` / `android-e2e.yml` /
`store-screenshots.yml` run repacks a published base instead of compiling
native code. Read [docs/repack.md](../repack.md) first — this page is the input
reference.

Six jobs, in three stages.

**ios-compile-caches / android-abis** run first, on the lightweight control lane
(`control-runner-labels`). `ios-compile-caches` asks the Actions cache API whether anything is
still restorable under each iOS target's ccache and CocoaPods key prefixes for
the pinned Xcode (`ccache-ios-<name>-macOS-xcode-<xcode-version>-` and
`pods-<name>-macOS-xcode-<xcode-version>-`, on this run's ref or the default
branch), and marks a target whose caches were evicted `forceNative` (see
[Refilling evicted iOS compile caches](#refilling-evicted-ios-compile-caches)).
`android-abis` resolves `android-abis` the same way `android-e2e.yml`
does, so the Android base is built for, and keyed on, the ABI the e2e device
runs.

**plan-ios / plan-android** run on the x86_64 Linux pool
(`plan-runner-labels`) and call [`expo-base-plan.yml`](expo-base-plan.md): one
leg per target installs dependencies, runs the target's `prebuildCommand`,
computes the native key with
[`expo-native-key`](../../actions/expo-native-key), and asks
[`expo-base-binary`](../../actions/expo-base-binary) whether a base is already
published for it. They never repack — a warm-up is looking for a key with *no*
base, not producing a binary. Their `native-targets` output names the targets
that still need building: those with no base, plus the iOS targets marked
`forceNative` because their compile caches are gone.

**seed-ios / seed-android** then run only for those targets — one job per
target, on the Mac pool and the Linux Gradle pool respectively — restore the
native-app cache, build on a miss, and publish what they produced as the base
binary for that target's key.

That ordering is the point: **a push that changes no native surface costs Linux
minutes and nothing else.** The plan jobs find every key already published and
no Mac or Gradle job starts at all.

Wire it on a **default-branch push** with a `paths:` filter, not only on a
schedule: a base is published only from the default branch, so the sooner after
a native change it runs, the fewer pull requests pay for a native build. A
`workflow_dispatch` trigger with `force-base` is the manual escape hatch for
the two things a fingerprint cannot see (see
[force-base](#when-to-use-force-base)).

## Inputs

| Name                          | Required | Default                                       | Description |
| -------------------------------- | -------- | ------------------------------------------------ | -------------- |
| `ios-runner-labels`               | no       | `["self-hosted","macOS","ARM64"]`                  | JSON array of self-hosted runner labels for `seed-ios`. |
| `control-runner-labels` | no | `'["ubuntu-latest"]'` | JSON array of runner labels for the lightweight control jobs (detect/status/collect/validate-manifest/cancel-queued-runs), which need no self-hosted hardware. Set it when the org has no hosted runners, e.g. an ephemeral RunsOn label set; it is passed on to `expo-base-plan.yml` by the workflows that call it. |
| `runs-on-cache-bypass` | no | `false` | Opt-in. When a job lands on a RunsOn runner started with `extras=s3-cache`, whose cache proxy takes over the Actions results URL and breaks `actions/upload-artifact`/`download-artifact`, run a SHA-pinned `runs-on/action` first (via the [`runs-on-cache-bypass`](../../actions/runs-on-cache-bypass/README.md) action). A logged no-op on every other runner. |
| `plan-runner-labels`              | no       | `["self-hosted","trf-linux-amd64-2x4"]`             | JSON array of self-hosted runner labels for the two plan jobs, which compute each target's native key and ask whether a base binary is already published for it. The default is the 2 vCPU / 4 GiB x86_64 pool without `/dev/kvm`, so these jobs never queue on the KVM emulator lane ([#169](https://github.com/rnw-community/mobile-ci/issues/169)); keep it x86_64 (Google ships Android build-tools for x86_64 Linux only) and move to the 4x8 pool if bundling the JavaScript needs more than about 3 GiB. |
| `plan-timeout-minutes`            | no       | `30`                                               | Per-target timeout for the plan jobs. |
| `publish-base`                    | no       | `true`                                             | Publish the native app this run builds as the base binary pull requests repack. On by default: warming a host cache nobody else can reach is half the job. Publishing needs `packages: write` on the **calling** job for the `ghcr` backend, or `actions: read` for the `artifact` one. A run off the default branch builds but never publishes, and says so with a `::warning::`. |
| `force-base`                      | no       | `false`                                            | Rebuild and re-publish every target's base even when its native key already has one. It overwrites a base other builds are already repacking onto, so say why in the run. See [When to use force-base](#when-to-use-force-base). |
| `base-backend`                    | no       | `ghcr`                                             | `ghcr` (an immutable OCI artifact) or `artifact` (workflow artifacts). See [`expo-base-binary`](../../actions/expo-base-binary). |
| `base-flavor`                     | no       | `e2e`                                              | Flavor segment of the base binary's address. Must match what the e2e and screenshot workflows pass, or the warm-up publishes under an address no pull request looks up. |
| `fingerprint-config`              | no       | `fingerprint.config.js`                            | Path, relative to a target's `appDir`, of the `@expo/fingerprint` config whose ignore list is the correctness boundary of every repack. Its hash is part of the native key. See [docs/repack.md](../repack.md#the-fingerprintconfigjs-contract). |
| `fingerprint-env`                 | no       | `''`                                               | Newline-separated `KEY=VALUE` pairs exported while the native key is computed. **Must be byte-identical to what the e2e workflows pass**, or the warm-up publishes under a key no pull request ever looks up and every pull request keeps building natively. |
| `repack-app-version`              | no       | `0.7.2`                                            | Pinned `@expo/repack-app` npm version used by the plan jobs. |
| `android-build-tools-version`     | no       | `35.0.0`                                           | Android build-tools version the Android plan job installs. |
| `android-runner-labels`           | no       | `["self-hosted","trf-linux-amd64-4x8"]`             | JSON array of self-hosted runner labels for `seed-android`. The default is the x86_64 Linux pool (4 vCPU / 8 GiB): Gradle plus D8 need the 8 GiB profile, and Google ships an Android NDK/cmake for x86_64 Linux but none for `linux-aarch64`. |
| `ios-targets`                     | no       | `[]`                                               | JSON array of iOS build targets: `{name, appDir, workspace, scheme, prebuildCommand}`. `seed-ios` is skipped entirely when this is `[]`. |
| `android-targets`                 | no       | `[]`                                               | JSON array of Android build targets: `{name, appDir, prebuildCommand}`. `seed-android` is skipped entirely when this is `[]`. |
| `xcode-version`                   | no       | `26.4.1`                                           | Xcode version string, e.g. `26.4.1`. |
| `xcode-build`                     | no       | `17E202`                                           | Xcode build number, e.g. `17E202`. |
| `cmdline-tools-version`           | no       | `12266719`                                         | `android-actions/setup-android` cmdline-tools-version — pin explicitly, do not trust upstream defaults. |
| `gradle-task`                     | no       | `assembleRelease`                                  | `gradlew` task to build, e.g. `:app:assembleRelease` to scope to one module (see `build-android-app` README). |
| `gradle-args`                     | no       | `''`                                                | Extra whitespace-split arguments appended after `gradle-task`, e.g. `-x lint -x lintVitalAnalyzeRelease` (see `build-android-app` README). |
| `android-abis`                    | no       | `auto`                                             | Comma-separated ABIs the Android base compiles, passed to Gradle as `-PreactNativeArchitectures`. `auto` is `arm64-v8a` — the ABI of the farm's emulators — unless `gradle-args` or `build-env` already pins `reactNativeArchitectures`, which then wins. Empty compiles every ABI the project declares. Part of the native key, so it must resolve to the **same** ABIs as the e2e workflow's `android-abis`: a `redroid` e2e pipeline passes `arm64-v8a` here, or the warm-up publishes a base no pull request ever looks up. |
| `ios-cache-profile`               | no       | `ios-native-v1`                                    | Cache-key prefix for the iOS native-app cache. |
| `android-cache-profile`           | no       | `android-native-v1`                                | Cache-key prefix for the Android native-app cache. |
| `expo-fingerprint-version`        | no       | `0.20.6`                                           | Pinned `@expo/fingerprint` npm version. |
| `node-version`                    | no       | `22.x`                                             | Node version for `actions/setup-node`. |
| `install-command`                 | no       | `yarn install --immutable`                         | JS dependency install command. |
| `install-cache-paths` | no | `''` | Newline-separated paths or globs, relative to the repository root, that `install-command`'s dependency scripts download outside the package manager's store (e.g. a postinstall fetching native binaries into its own package directory). Restored before the install, saved after it off pull requests on a miss; a failed restore or save never fails the job. Empty turns it off. See [`install-cache`](../../actions/install-cache/README.md). |
| `install-cache-key` | no | `''` | Key for `install-cache-paths`, prefixed `install-cache-v1-<runner os>-`; set both or neither. Change it whenever the downloaded files change, e.g. with the dependency's version. |
| `enable-corepack`                 | no       | `true`                                             | Run `corepack enable` before install. Skipped when the resolved package manager is `pnpm` (provisioned by `pnpm/action-setup`). |
| `package-manager`                 | no       | `''` (auto-detect)                                 | Override the JS package manager (`yarn`, `pnpm`, `npm`, `bun`). Empty auto-detects at the repo root: `devEngines.packageManager` / `packageManager` in `package.json` (needs `jq` on the runner), else exactly one root lockfile (`yarn.lock` / `pnpm-lock.yaml` / `package-lock.json` or `npm-shrinkwrap.json` / `bun.lock` or `bun.lockb`); no match, an ambiguous match or an unsupported value fails the job. Drives pnpm and bun provisioning and, in the jobs that configure one, `actions/setup-node`'s `cache:` — set `install-command` to match (e.g. `pnpm install --frozen-lockfile`). Resolving to `pnpm` also requires a pnpm version in `package.json`; resolving to `bun` sets up the bun version `package.json` declares. See [Package manager](../../README.md#package-manager). |
| `build-command`                   | no       | `''`                                               | Optional workspace JS build command run at repo root before the native build. |
| `build-env`                       | no       | `''`                                               | Newline-separated `KEY=VALUE` pairs appended to `$GITHUB_ENV` at the start of each seed job. Rejects (fails closed) any line without `=` or whose name does not match `^[A-Za-z_][A-Za-z0-9_]*$`. |
| `rct-use-prebuilt-rncore`         | no       | `false`                                            | Exports `RCT_USE_PREBUILT_RNCORE=1` for the iOS `expo prebuild` step, `pod install`, and the iOS build step when `true`; exports nothing at all otherwise (an empty export reads as *enabled* on the Ruby side). |
| `rct-use-rn-dep`                  | no       | `false`                                            | Exports `RCT_USE_RN_DEP=1` for the iOS `expo prebuild` step, `pod install`, and the iOS build step when `true`; exports nothing at all otherwise (an empty export reads as *enabled* on the Ruby side). |
| `expo-use-precompiled-modules`    | no       | `false`                                            | Exports `EXPO_USE_PRECOMPILED_MODULES=1` for the iOS `expo prebuild` step, `pod install`, and the iOS build step when `true`; exports nothing at all otherwise (an empty export reads as *enabled* on the Ruby side). |
| `ccache-max-size`                 | no       | `2G`                                               | Bounded, compressed ccache maximum size (iOS only). |
| `ios-timeout-minutes`             | no       | `90`                                               | `seed-ios` job timeout. |
| `android-timeout-minutes`         | no       | `60`                                               | `seed-android` job timeout. |

## Secrets

| Secret                | Required | Description |
| --------------------- | -------- | ----------- |
| `build-secrets-env`   | no       | Masked `KEY=VALUE` entries (`KEY<<DELIMITER` for a multi-line value) exported after `build-env` in both plan legs and the `seed-ios`/`seed-android` builds. For what a real build needs but a log must never show: a remote turbo cache token, a Maps API key compiled into the base. Parsed by [`apply-secret-env`](../../actions/apply-secret-env/README.md). Only a SHA-256 digest of the entries enters the native key, never a value — so rotating a secret moves the key, and every e2e and screenshot caller must pass this warm-up the same secret, or the two never agree on a key. |

Every secret is optional; with none passed, every job behaves exactly as it did
without the `secrets:` block. Pass them explicitly — `secrets: inherit` would
hand every repository secret to a third-party workflow.

## Permissions

`contents: read` is no longer sufficient. A reusable workflow's job
`permissions:` block can only **narrow** the token its caller grants it, never
add a scope, so declaring `packages: write` inside this workflow does not grant
it — the **calling job** has to:

```yaml
permissions:
    contents: read
    packages: write   # publish the base binary (base-backend: ghcr, the default)
    actions: read     # read the artifacts API (base-backend: artifact)
```

In a repository whose default workflow token permission is **read** — the
recommended setting — a caller without this block gets a run that plans fine,
builds fine, and fails at publish. With `base-backend: artifact` no package
scope is needed, only `actions: read`. `actions: read` is also what
`ios-compile-caches` lists the repository's Actions caches with; without it
that job fails closed rather than guessing which caches exist.

## Refilling evicted iOS compile caches

A base can outlive the caches the Mac build that produced it saved: GitHub
evicts cache entries after 7 days without access, or when the repository
passes its cache quota. Planning only on a missing base meant an evicted
ccache or CocoaPods cache was refilled by the next pull request that changed
native code, which then compiled cold on a Mac.

The warm-up now also plans an iOS target when nothing is restorable under the
key prefixes its native build restores from — `ccache-ios-<name>-macOS-xcode-<xcode-version>-`
or `pods-<name>-macOS-xcode-<xcode-version>-`. Such a target is built even
though its base exists, skips the native-app cache shortcut (which would skip
the very build that refills the caches) unless the Mac finds both caches, and its publish step finds the base
already warm and leaves it untouched. The lookup runs on Linux, so a push that
changes no native surface and evicted nothing still claims no Mac. Expo-lane
DerivedData is not cached across runs at all, so it is not checked.

The lookup uses the Actions cache REST API rather than
`actions/cache/restore` with `lookup-only`: a cache's version hashes its path
and compression method, and the ccache path is absolute under the Mac
runner's `github.workspace`, so a lookup from a Linux runner never matches the
entry a Mac saved and would report every cache missing on every push. An API
error fails the job.

That API lists only the caches GitHub stores. Runners that save to a cache
server of their own, such as a fleet with
[a LAN Actions cache](../self-hosted-runners.md#a-lan-actions-cache-on-the-fleet-no-inputs-needed),
leave it empty, so there every iOS target reaches the Mac. The Mac therefore
looks both caches up again, with `lookup-only`, before it compiles: when both
are restorable it takes the native-app cache shortcut like any other target,
and compiles only when a cache, or the cached native app, is really gone.

Eviction happens with no push at all, so add a `schedule:` trigger (e.g. daily)
next to the `push` one: on a scheduled run with every base and cache present
the warm-up still costs only the Linux plan jobs.

## Android ABIs and the SDK cache

`seed-android` compiles only the ABIs `android-abis` resolves to (`arm64-v8a` by
default) instead of every ABI the project declares, and folds them into the
native key. **This changes every Android native key**: the first warm-up after
upgrading publishes new bases, and until it has run every Android pull request
compiles natively. Run the warm-up once (`workflow_dispatch`) right after
bumping the pin.

The Android SDK the build uses (cmdline-tools, platform-tools and whatever
Gradle installs: build-tools, platforms, NDK, CMake) is cached, keyed on the
OS, the arch, the cmdline-tools version and a hash of the files that pin those
packages — see [`build-android-app`](../../actions/build-android-app#android-sdk-cache).
A hit skips `sdkmanager` and every download from `dl.google.com`. The cache is
saved by a separate, last step of `seed-android` with `continue-on-error` and a
10-minute `timeout-minutes`, never on a `pull_request` run.

## When to use `force-base`

The native key covers everything `@expo/fingerprint` can see plus the build
action, the pinned toolchain and the fingerprint config's hash. Two things it
cannot see, both of which need a forced re-warm:

- **A package the ignore list hides changed its native code.** Every path in
  `ignorePaths` is a promise that the package's native code does not change
  independently of something else in the fingerprint. When that promise breaks,
  pull requests repack onto a stale native shell until the base is rebuilt.
- **A value compiled into the native binary was rotated** — an API key in an
  `AndroidManifest` placeholder, say. It lives in the base, not in the
  JavaScript bundle, so the fingerprint never moves.

```yaml
on:
    workflow_dispatch:
        inputs:
            force-base:
                description: Rebuild and re-publish every base, even keys that already have one.
                type: boolean
                default: false
```

`force-base` skips the `native-app-cache` restore as well as the base lookup.
It has to: the native key is unchanged in both of the cases above, so a cache
hit would republish exactly the binary the force is meant to replace. The run
therefore always compiles, and warns before it overwrites — every build that
already repacked onto the previous base used different native code.

## Examples

### Minimal

```yaml
on:
    push:
        branches: [main]
    workflow_dispatch:
jobs:
    warm:
        permissions:
            contents: read
            packages: write
            actions: read
        uses: rnw-community/mobile-ci/.github/workflows/seed-native-cache.yml@v5.0.2 # v5.0.2
        with:
            ios-targets: >-
                [{"name":"app","appDir":"apps/mobile","workspace":"MyApp.xcworkspace","scheme":"MyApp","prebuildCommand":"npx expo prebuild -p ios"}]
```

### Full

```yaml
# .github/workflows/warm-base.yml (in your app repo)
name: Warm the e2e base binaries
on:
    push:
        branches: [main]
        paths:
            - 'apps/mobile/**'
            - 'yarn.lock'
            - '.github/workflows/warm-base.yml'
    workflow_dispatch:
        inputs:
            force-base:
                type: boolean
                default: false

jobs:
    warm:
        # Required: a reusable workflow can only narrow what the caller grants.
        permissions:
            contents: read
            packages: write
            actions: read
        uses: rnw-community/mobile-ci/.github/workflows/seed-native-cache.yml@v5.0.2 # v5.0.2
        with:
            ios-targets: >-
                [{"name":"bare","appDir":"apps/mobile","workspace":"MyApp.xcworkspace","scheme":"MyApp","prebuildCommand":"npx expo prebuild -p ios"}]
            android-targets: >-
                [{"name":"bare","appDir":"apps/mobile","prebuildCommand":"npx expo prebuild -p android"}]
            force-base: ${{ inputs.force-base || false }}
```

The `paths:` filter is what keeps the warm-up honest: a push that touches
neither the app nor the lockfile cannot have moved a native key, so there is
nothing to warm.

Complete caller workflows for whole apps, linted and checked against this
workflow's inputs in CI, live in [docs/examples/](../examples/README.md).

## Migrating from v2

- **Add the `permissions:` block above** to the calling job. Without it the
  plan and build jobs still run, and the publish step fails — the one silent
  breakage of this release.
- **Set `fingerprint-env` and `base-flavor` to exactly what your e2e and
  screenshot callers pass.** They are two halves of one address; if they
  disagree the warm-up publishes bases nothing ever fetches, and the only
  symptom is that every pull request keeps taking a build slot.
- **Ship a `fingerprint.config.js`** next to the app's `package.json` and point
  `fingerprint-config` at it. Without one the key still works, but the step
  warns: the ignore list is the correctness boundary and nobody stated it. See
  [docs/repack.md](../repack.md#the-fingerprintconfigjs-contract).
- `publish-base` defaults to `true`. Set it to `false` only to keep the old
  cache-only behaviour, which leaves every pull request compiling natively.
