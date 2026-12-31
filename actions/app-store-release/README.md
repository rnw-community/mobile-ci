# app-store-release

Submits an already-uploaded, processed iOS build for App Review through the
App Store Connect API. A dependency-free Node script (`node:crypto` signs the
ES256 JWT, global `fetch` calls the API): no fastlane, no Ruby, no Mac, so it
runs on any Linux runner with Node 18 or newer.

What a run does, in order:

1. Resolves the build: `build-number` of `version`, or the newest `VALID`,
   unexpired build of `version`. A build that is still processing, or that
   does not exist, fails the step.
2. Finds the App Store version for `version`. If it is already past the
   editable states (`WAITING_FOR_REVIEW`, `IN_REVIEW`, `PENDING_DEVELOPER_RELEASE`,
   `READY_FOR_DISTRIBUTION`, ...) with the same build, the step reports
   `result=already-submitted` and succeeds without a change; with another
   build it fails, because App Store Connect only changes the build of an
   editable version. With `replace-in-review: true` and the version
   `WAITING_FOR_REVIEW` or `IN_REVIEW`, the review submission holding it is
   canceled instead, but only when it holds that version alone (any other item,
   such as an event or custom product page, fails the step before any change,
   naming the submission and its items), and the run waits up to two minutes
   (a wall-clock deadline) for the version to become editable
   (`DEVELOPER_REJECTED`), failing closed if it never does;
   the remaining steps then attach the build and resubmit. Other past-review
   states (`PENDING_DEVELOPER_RELEASE`, `READY_FOR_DISTRIBUTION`, ...) still fail.
3. Before any cancel or other change, fails closed when the build is expired
   or has no export compliance answer (`usesNonExemptEncryption` unset); an
   `already-submitted` re-run returns earlier and is not affected. Set `ITSAppUsesNonExemptEncryption` in
   `Info.plist` (Expo: `ios.config.usesNonExemptEncryption`) so every build
   carries the answer.
4. Creates the version when none exists, or renames the one editable version
   App Store Connect allows (`PREPARE_FOR_SUBMISSION`, `REJECTED`, ...) to
   `version`, and sets `release-type` (plus `scheduled-release-date`) unless
   it is empty.
5. Attaches the build, then adds or removes the phased release.
6. Reuses a `READY_FOR_REVIEW` draft review submission or creates one, adds the
   version to it, and submits it. An `UNRESOLVED_ISSUES` submission (a rejected
   version) that holds only this version is canceled and replaced by a new one,
   because its rejected items cannot be resubmitted; one that holds anything
   else fails the step before any change to the version.

With `dry-run: true` (the default) only `GET` requests are made; the step
summary lists every step as `would do`, `unchanged` or `resolved`. On HTTP 401,
the action retries a GET once with a fresh token. It never retries a write
on 401. A final 401 reports the runner clock minus the response `Date` in
seconds when available and omits the response body. Other rejected calls
fail the step with App Store Connect's own error list, including the
`associatedErrors` that name a missing screenshot set or metadata field.

Version metadata, screenshots and the review contact are not touched: upload
them first (for example with fastlane `deliver`, or
[`store-screenshots.yml`](../../docs/workflows/store-screenshots.md)'s upload).

## Inputs

| Name | Required | Default | Description |
| --- | --- | --- | --- |
| `app-id` | `app-id` or `bundle-id` | `''` | Numeric App Store Connect app id (App Information > Apple ID), e.g. `6449440933`. Empty resolves it from `bundle-id`. |
| `bundle-id` | `app-id` or `bundle-id` | `''` | Bundle identifier, e.g. `com.example.app`, resolved with `GET /v1/apps?filter[bundleId]=`. With both set they must name the same app, or the step fails before any change. |
| `version` | yes | - | Marketing version (`CFBundleShortVersionString`) to submit. |
| `build-number` | no | `''` | Build number (`CFBundleVersion`) to attach. Empty picks the newest `VALID`, unexpired build of `version`. |
| `release-type` | no | `''` | `MANUAL`, `AFTER_APPROVAL` or `SCHEDULED`. Empty keeps an existing version's release type and creates a new version as `MANUAL`. |
| `scheduled-release-date` | no | `''` | ISO-8601 date-time of the earliest release; required with `SCHEDULED`, rejected otherwise. |
| `phased-release` | no | `'false'` | `true` adds Apple's 7-day phased release to the version; `false` removes it. |
| `replace-in-review` | no | `'false'` | `true` cancels the review submission of a version that is `WAITING_FOR_REVIEW` or `IN_REVIEW` with another build, waits for it to become editable, then attaches the build and resubmits; `false` fails instead. |
| `dry-run` | no | `'true'` | `true` resolves and prints the plan with read-only calls; `false` changes App Store Connect. |
| `asc-key-path` | yes | - | Path to the App Store Connect API key (`.p8`) file. |
| `asc-key-id` | yes | - | App Store Connect API key ID. |
| `asc-issuer-id` | yes | - | App Store Connect API issuer ID (a UUID). |

The API key needs the App Manager role (or Admin).

## Outputs

| Name | Description |
| --- | --- |
| `version` | The marketing version submitted. |
| `build-number` | The build number attached to the version. |
| `result` | `submitted`, `already-submitted`, or `planned` (dry run). |

## Example

```yaml
- name: Write App Store Connect API key
  env:
      ASC_API_KEY: ${{ secrets.ASC_API_KEY }}
  run: |
      set -euo pipefail
      printf '%s' "$ASC_API_KEY" > "$RUNNER_TEMP/asc-api-key.p8"
      chmod 600 "$RUNNER_TEMP/asc-api-key.p8"

- uses: rnw-community/mobile-ci/actions/app-store-release@v6.0.0 # v6.0.0
  with:
      app-id: '6449440933'
      version: 2.35.0
      release-type: AFTER_APPROVAL
      dry-run: 'false'
      asc-key-path: ${{ runner.temp }}/asc-api-key.p8
      asc-key-id: ${{ secrets.ASC_KEY_ID }}
      asc-issuer-id: ${{ secrets.ASC_ISSUER_ID }}

- name: Remove App Store Connect API key
  if: always()
  run: rm -f "$RUNNER_TEMP/asc-api-key.p8"
```

[`store-release.yml`](../../docs/workflows/store-release.md) wraps this
action and [`play-store-release`](../play-store-release/README.md) in one
gated, dry-run-by-default job.
