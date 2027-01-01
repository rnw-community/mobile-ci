# job-env

Waits for a job in the current run, downloads its artifact from GitHub and
exports the file's values to later steps. Requires `actions: read`. Values are
**not masked**: use it for test data and put secrets in `e2e-secrets-env`, which
load later and win over an entry of the same name. Needs `curl` and `jq`.

- The waiting job keeps its runner, and in the e2e workflows its turn in
  `e2e-concurrency-group`. Run the awaited job, and what it needs, on other
  runners than the waiting job, or waiting jobs can fill the pool it needs.
- It looks every 10 s for 15 minutes, then every 30 s: up to 180 API calls in the
  first hour for each waiting job and each 100 jobs of the run.
- The artifact is read from GitHub. Upload it from a runner that stores
  artifacts there, such as `ubuntu-latest`.

| Input | Required | Meaning |
| --- | --- | --- |
| `job-name` | yes | Exact, unique display name of the job in this run. |
| `artifact` | yes | Artifact with exactly one nonempty UTF-8 file. Each line is `KEY=VALUE`, with a shell variable name and a literal single-line value. |
| `timeout-minutes` | yes | Minutes to wait for completion. A failed, cancelled or skipped job fails the step immediately. |
| `github-token` | yes | Token with `actions: read` for job lookup and artifact download. |

No outputs. The action appends validated entries to `GITHUB_ENV`.

## Example

```yaml
- uses: rnw-community/mobile-ci/actions/job-env@v6.1.0 # v6.1.0
  with:
      job-name: Seed tests
      artifact: test-data
      timeout-minutes: 60
      github-token: ${{ github.token }}
```

## Calling an e2e workflow

Add these jobs alongside the existing `deploy` job. Only the seed job needs
the deploy. The app can build or repack while the backend deploys. The same
inputs work on Android.

```yaml
jobs:
    seed:
        name: Seed tests
        needs: deploy
        runs-on: ubuntu-latest
        steps:
            - uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6.1.0
            - run: ./scripts/seed-tests > test.env
            - uses: actions/upload-artifact@b7c566a772e6b6bfb58ed0dc250532a479d7789f # v6.0.0
              with:
                  name: test-data
                  path: test.env
                  retention-days: 1
    e2e:
        permissions:
            contents: read
            packages: write
            actions: read
        uses: rnw-community/mobile-ci/.github/workflows/ios-e2e.yml@v6.1.0 # v6.1.0
        with:
            targets: >-
                [{"name":"app","appDir":"apps/mobile","workspace":"MyApp.xcworkspace","scheme":"MyApp","appId":"com.example.app","prebuildCommand":"npx expo prebuild -p ios"}]
            e2e-dir: e2e
            simlock-url: https://simlock.example.com
            e2e-env-job: Seed tests
            e2e-env-artifact: test-data
        secrets:
            simlock-token: ${{ secrets.SIMLOCK_TOKEN }}
```
