# e2e-suite

The e2e job of `ios-e2e.yml` and `android-e2e.yml`: one implementation of
a tester-army e2e suite run against devices leased from a simlock farm, for both
platforms. The calling job checks out, sets up Node and downloads the app; this
action does the rest in three modes.

- **`validate`** (the workflows' `detect` job) fails closed, naming every problem at once, on any of
  these:
  - a missing `e2e-dir`, `simlock-url` or `simlock-token`;
  - a non-numeric `workers` or `retries`, or fewer than 1 worker;
  - an app built without the farm's ABI (`arm64` on iOS, `arm64-v8a` on
    Android).
- **`run`** installs the e2e project (`install-command`) and
  [`@mobile-ci/e2e-simlock`](../e2e-simlock-install/README.md), then runs
  `command` with the suite's environment.
  - It lowers `workers` to the farm's free devices of the platform (`GET
    /v1/status`, `capacity.<platform>`, capped by the farm-wide
    `capacity.global` slots when the farm reports them), split across `targets`;
    while any device is free, a target's share is at least one, and suites that
    start together queue for it at the farm. Fewer free
    devices than half of what an idle farm would give the run (its `limit`,
    capped the same way, split across `targets`, up to `workers`) would not finish within the job
    limit, so the run polls every 30 seconds for up to `capacity-wait-minutes`
    and then fails with an `Infrastructure failure:` error without starting the
    suite. A status the farm stops answering during that wait counts as busy. A
    target an idle farm cannot give a whole device still runs one worker.
  - The suite leases every worker's device when it starts and keeps that pool for
    the whole run, so a run started with fewer workers never gains more. With at
    least half its devices but not all of them free, the run keeps polling for
    up to `full-capacity-wait-minutes` and starts as soon as all are free; when
    that wait ends, or the farm stops answering during it, it starts with the
    devices last reported free and says it waited. Both waits stop at the
    `job-timeout-minutes` deadline.
  - With `job-timeout-minutes` set to the job's `timeout-minutes`, a suite still
    running 5 minutes before it, counted from `job-started-at` (or the start
    of the step without one), gets
    `SIGINT` (and `SIGKILL` 2 minutes later), so it writes its partial report
    when a test had started, and the run fails with an `Infrastructure failure:` error instead of the job
    ending `cancelled` with no report and no retry. The wait for a busy farm stops
    at the same deadline, with the same kind of error. It needs the runner's
    `timeout` command; without one the suite runs with no limit.
  - A run passes only on its `.e2e/report.json`: `status: passed`, at least one
    executed test, none failed, every count a whole number. It clears `.e2e`
    first, so a stale report never counts.
  - e2e retries only failed assertions and timeouts, so one lost engine call
    fails a whole suite. With `retry-engine-failures` on, a run whose every
    failed test failed on an engine or farm error runs those tests once more,
    with `--last-failed` appended to `command` and the same deadline; `command`
    must accept that flag at its end. The run then passes
    only when that report passes and leaves no lost test out. Any other error in
    the report never starts it: a failed assertion, a soft one included, a
    failed cleanup, a run error, an interrupted run or a lost test of a serial
    group. A flaky test counts by its last attempt, which passed. The first
    report stays as
    `.e2e/report-before-retry.json`, and a warning says how many tests ran again.
  - A run that tested nothing, or that hit an infrastructure error, fails with an
    `Infrastructure failure:` error quoting the `ERROR` the run printed, also
    written to the step summary, which
    [`rerun-infra-failures`](../rerun-infra-failures/README.md) retries once: no
    valid report, none executed, a run error in the report, or a report with
    `status: error` or `interrupted`. Other configuration errors exit this way
    too, so they get that one retry.
  - A run that wrote no report after `@mobile-ci/e2e-simlock` printed a
    `simlockDevices:` error (a malformed option, or an agent-device older than
    the farm accepts), or agent-device's own `RPC protocol is incompatible`,
    fails with a `Setup failure:` error quoting it instead. A retry cannot
    change either side's agent-device, so `rerun-infra-failures` does not retry
    it, and `tolerated` does not pass it.
  - `tolerated` passes the step with a warning only when tests ran and failed. Every
    other failure, including the ones above, still fails.
- **`release`** (`if: always()`) releases every lease listed in
  `.e2e/simlock-leases.json`, so a cancelled run frees the farm at once. A lease
  that is already gone, or that fails to release, warns and never fails the job.

The suite's environment: `E2E_PLATFORM`, `E2E_APP_PATH`, `E2E_APP_ID`,
`E2E_TARGET`, `E2E_WORKERS`, `E2E_RETRIES`, `E2E_SESSION`, `SIMLOCK_URL`,
`SIMLOCK_TOKEN` and `E2E_TELEMETRY_DISABLED=1`. The token goes to `curl` on
stdin, never on its command line.

## Inputs

| Name | Modes | Default | Description |
| --- | --- | --- | --- |
| `mode` | all | — (required) | `validate`, `run` or `release`; anything else fails. |
| `platform` | all | — (required) | `ios` or `android`. |
| `abis` | validate | `''` | Comma-separated ABIs the Android app is built for (the resolved `android-abis`); empty for every ABI the project declares. |
| `e2e-dir` | all | `''` | The e2e project's directory. |
| `install-command` | run | `npm ci --no-audit --no-fund` | Installs the e2e project, in `e2e-dir`. |
| `command` | run | `''` | Runs the suite, in `e2e-dir`; writes its report under `.e2e`. |
| `app-path` | run | `''` | Absolute path of the `.app` (iOS) or `.apk` (Android). |
| `app-id` | run | `''` | The app's bundle id or package (`E2E_APP_ID`). |
| `target` | run | `''` | The target's name (`E2E_TARGET`). |
| `targets` | run | `'[]'` | JSON array of the call's targets, which split the free devices. |
| `workers` | validate, run | `'1'` | Devices leased and tests run at once (`E2E_WORKERS`). |
| `capacity-wait-minutes` | run | `'10'` | How long a run waits for a busy farm to free half the devices an idle farm would give it, before failing as infrastructure. |
| `full-capacity-wait-minutes` | run | `'5'` | How long a run with at least half its devices free keeps waiting for all of them before it starts with fewer workers; `0` starts at once. |
| `job-timeout-minutes` | run | `'0'` | The calling job's `timeout-minutes`. The suite is interrupted 5 minutes before it, counted from `job-started-at` (or the start of this step without one), so its partial report is kept and the run fails as infrastructure; `0` sets no limit. |
| `job-started-at` | run | `''` | Unix time the calling job started, recorded with `date +%s` in its first step; empty counts `job-timeout-minutes` from the start of this step. |
| `retries` | validate, run | `'1'` | Retries per failed test (`E2E_RETRIES`). |
| `retry-engine-failures` | run | `'false'` | `true` runs the tests of a suite that failed on engine errors alone once more. |
| `session` | run | `''` | agent-device session name (`E2E_SESSION`). |
| `tolerated` | run | `'false'` | `true` when the target tolerates test failures. |
| `simlock-url` | all | `''` | The simlock gateway or worker. Empty in a run whose suite drives a simulator of the runner itself (`E2E_DEVICE`): it then starts at once with `workers`. |
| `simlock-token` | all | `''` | The simlock agent token. |

## Example

```yaml
- name: Run the e2e suite
  id: run
  uses: rnw-community/mobile-ci/actions/e2e-suite@v5.2.0 # v5.2.0
  with:
      mode: run
      platform: android
      e2e-dir: e2e
      command: npx e2e run --target android
      app-path: ${{ github.workspace }}/app-release.apk
      app-id: com.example.app
      target: app
      session: e2e-${{ github.run_id }}-${{ github.run_attempt }}
      simlock-url: https://simlock.vitaliiyehorov.dev
      simlock-token: ${{ secrets.SIMLOCK_TOKEN }}
- name: Release the devices the suite left leased
  if: ${{ always() && steps.run.outcome != 'skipped' }}
  uses: rnw-community/mobile-ci/actions/e2e-suite@v5.2.0 # v5.2.0
  with:
      mode: release
      platform: android
      e2e-dir: e2e
      simlock-url: https://simlock.vitaliiyehorov.dev
      simlock-token: ${{ secrets.SIMLOCK_TOKEN }}
```
