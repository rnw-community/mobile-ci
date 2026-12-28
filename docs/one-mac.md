# iOS e2e on one Mac

One Apple silicon Mac builds the app and runs its simulators. GitHub-hosted
Linux does everything else. You need no second machine and no
[simlock](https://github.com/callstackincubator/simlock) farm.

| Job | Runs on |
| --- | --- |
| Detect, plan and repack, result | `ubuntu-latest` |
| Native build, only when no published app fits the commit | your Mac |
| E2E suite, on a simulator in the same runner | your Mac |

## Set it up

**1. The Mac.** The installer of
[tart-runner-fleet](https://github.com/vitalyiegorov/tart-runner-fleet) makes it
a runner: every job gets a fresh macOS VM with the tools below, and its runners
carry the labels in the example. With any other self-hosted runner:

- install Xcode, an iOS 18.5+ simulator runtime, Homebrew, and with it `cocoapods`,
  `ccache`, `coreutils` and `jq`;
- pass its Xcode as `xcode-version` and `xcode-build`, and as `simulator-device` a
  name from `xcrun simctl list devicetypes`;
- pass its labels as both `build-runner-labels` and `e2e-runner-labels`.

**2. The app.** Set `ios.bundleIdentifier` in `app.json`, and add a
[`fingerprint.config.js`](repack.md#the-fingerprintconfigjs-contract). Commit the lockfile.

**3. The tests.** Add a separate project in `e2e/`:

```json
{
    "name": "e2e",
    "private": true,
    "type": "module",
    "devDependencies": {
        "@e2e-dev/mobile": "0.13.1",
        "e2e": "0.26.1"
    }
}
```

```ts
// e2e/e2e.config.ts
import { mobile } from '@e2e-dev/mobile';

import type { E2EConfig } from 'e2e';

export default {
    tests: 'tests/**/*.e2e.ts',
    targets: [
        {
            name: 'ios',
            // Both are set in CI. On your own Mac they are empty, and the booted simulator is used.
            engine: mobile({ platform: 'ios', device: process.env.E2E_DEVICE, session: process.env.E2E_SESSION }),
            app: { bundleId: process.env.E2E_APP_ID ?? 'com.example.myapp' }
        }
    ],
    // A fresh simulator in a small VM needs more than the default 5 seconds.
    assertionTimeout: 30_000,
    retries: Number(process.env.E2E_RETRIES ?? 0)
} satisfies E2EConfig;
```

```ts
// e2e/tests/home.e2e.ts
import { expect, test } from 'e2e';

test('the app starts', async ({ app, screen }) => {
    await app.open();
    // Use a text of your app's first screen. This one is from Expo's blank template.
    await expect(screen.getByText('Open up App.tsx to start working on your app!')).toBeVisible();
});
```

Run `npm install` in `e2e/` and commit its lockfile. Ignore `e2e/node_modules`
and `e2e/.e2e`.

**4. The workflow.** Copy
[`docs/examples/one-mac-expo-app/e2e.yml`](examples/one-mac-expo-app/e2e.yml) to
`.github/workflows/e2e.yml`. Change the app id, and the workspace and scheme:
`expo prebuild` names both after `name` in `app.json`, letters and digits only,
so `my-app` gives `myapp.xcworkspace` and `myapp`. If the app does not use npm,
change `install-command` too.

**5. Pull requests from strangers.** The example skips pull requests from forks.
Keep its `if:` in a workflow of your own too: with no farm token to miss,
nothing else in the run stops a fork. A fork can still change the workflow file
in its own pull request. If the repository is public, set Settings > Actions >
General > Approval for running fork pull request workflows to all external
contributors, and read the workflow changes before you approve a run.

The first run compiles the app on the Mac. The run on `main` also publishes it,
so later pull requests only replace its JavaScript, on Linux. When there is no
published app for a commit's native code, the plan job says so and the Mac
compiles it.

## What stops a wrong setup

The detect job, which runs on GitHub, checks the call before anything waits for your Mac. It
names each input to change: runner labels that still belong to another fleet
or are not a Mac, an `e2e-dir` without a committed `package.json`, and options
that need a farm.

It cannot see which runners are registered, because GitHub does not let a
workflow token read them. If a Mac job stays queued, compare its labels with the
runners in the repository's Settings > Actions > Runners.

## Limits

- One simulator, so `e2e-workers` stays 1. Tests run one after another.
- `e2e-in-plan-job` needs a farm, because the plan job runs on Linux.
- The simulator runs without most background services. Tests of Apple Pay or
  Wallet need a farm with `deviceMode: 'full'`.
- iOS only.

## Why the simulator runs in the runner

The other way is a simlock server on the Mac. We chose the simulator inside the
runner that runs the job:

| | Simulator in the runner | simlock on the Mac |
| --- | --- | --- |
| To install and update | nothing: the runner has Xcode | a server, its token, and simulators on the host |
| Network | none: the tests and the simulator share a machine | an address the tests can reach: a public one when they run on GitHub's Linux runners |
| Isolation | with one VM per job, the simulator goes with the VM | simulators live on the host and are wiped after each run |
| Speed | one simulator, started in every job | several warm simulators at once |

A farm pays off once one simulator is too slow. The change is small then:

- In the workflow, set `simlock-url`, the `simlock-token` secret and a higher
  `e2e-workers`. Remove `simulator-device`, and `e2e-runner-labels` so that the
  tests run on Linux.
- In the e2e config, take the `engine`, `app` and `workers` lines from
  [`simlockDevices`](../packages/e2e-simlock/README.md).
