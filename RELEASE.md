# Release procedure

Modeled on `softprops/action-gh-release` and
`reactivecircus/android-emulator-runner`: an exact `vX.Y.Z` tag per release,
plus a floating major tag (`v1`, `v2`, ... — the major of the release
being cut) that consumers pin to in practice. **No
`CHANGELOG.md`** — by explicit decision, the GitHub Release notes for each
`vX.Y.Z` tag *are* the changelog. Use GitHub's generated release notes
(grouped by PR/label) rather than hand-writing a duplicate summary.

## Checklist

1. **Update internal self-references to the new tag**, as part of the normal
   PR for the release (not a separate step after merge): bump every
   `rnw-community/mobile-ci/actions/<name>@<previous-tag>` self-reference to
   `@vX.Y.Z` — the tag you are about to cut — with a trailing `# vX.Y.Z`
   comment. Self-references live in **both** `.github/workflows/*.yml`
   (reusable workflow → action) and `actions/*/action.yml` (action → action,
   e.g. `expo-native-key` → `native-fingerprint`); a bump loop
   that misses the `actions/` half ships a release whose composite actions
   still call the *previous* release's code. For example, releasing `v1.3.1`
   after `v1.3.0`:

   A self-reference is either to an action
   (`rnw-community/mobile-ci/actions/<name>@<tag>`) or, since v3.0.0, to a
   reusable workflow (`rnw-community/mobile-ci/.github/workflows/<name>.yml@<tag>`
   — `expo-base-plan.yml` is called that way by four workflows). Both forms
   must be bumped.

   ```bash
   while IFS= read -r f; do
     perl -pi -e 's{(rnw-community/mobile-ci/(?:actions/[a-z0-9-]+|\.github/workflows/[a-z0-9-]+\.yml))\@v1\.3\.0(?:\s*#\s*v1\.3\.0)?}{$1\@v1.3.1 # v1.3.1}' "$f"
   done < <(grep -rl 'rnw-community/mobile-ci/' \
     --include='*.yml' .github/workflows actions \
     | grep -v -e '^\.github/workflows/self-test\.yml$' -e '^\.github/workflows/release\.yml$')
   ```

   Then confirm nothing was left behind — this must print nothing:

   ```bash
   grep -rn 'uses: rnw-community/mobile-ci/' --include='*.yml' \
     .github/workflows actions \
     | grep -v -e '^\.github/workflows/self-test\.yml:' -e '^\.github/workflows/release\.yml:' \
     | grep -v '@v1\.3\.1 # v1\.3\.1$'
   ```

   `self-test.yml` and `release.yml` are filtered out: `self-test.yml`
   matches only because its `dry-lint-local-refs` job names the
   self-reference pattern in a comment and a `sed` script, and `release.yml`
   only because its tagging job names the pattern in a `grep`; neither
   carries a self-reference of its own.

   Bump the documented pins in the same PR, so every copy-pasteable example
   names the release it was checked against (`tests/docs-examples_test.sh`
   checks their inputs and pin form, not the tag):

   ```bash
   grep -rl 'rnw-community/mobile-ci/' README.md AGENTS.md llms.txt docs/examples docs/workflows docs/*.md actions/*/README.md \
     | xargs perl -pi -e 's{\@v1\.3\.0 # v1\.3\.0}{\@v1.3.1 # v1.3.1}g'
   ```

   Get this merged to `main` via the normal PR/review/CI flow (see
   [Self-references](#self-references) below for why the tag can be named in
   advance). Do not tag a commit whose self-references still point at the
   previous release.

   Title the PR `release: vX.Y.Z — <summary>`. The squash commit takes that
   title, and `self-test` recognises a release only by its `release: vX.Y.Z`
   start; with any other title it waits for a tag that nothing will create.

2. **Verify `self-test` is green** on the commit you intend to tag —
   `actionlint`, `zizmor`, and `dry-lint-local-refs` all passing on `main` at
   that exact SHA. Do not tag a commit whose `self-test` run you have not
   personally checked.

   `release.yml` waits for that exact main push's successful `self-test`
   completion before automatically tagging, publishing generated notes and
   moving the release's floating major. It rejects pull-request, failed,
   cancelled and foreign-repository runs and checks out the tested SHA.
   A release commit's tag-form self-references must all match its declared
   version; publication follows CI, so that candidate does not wait for a tag
   CI has not yet authorized. Ordinary main commits still require existing tags.

3. **Tag the exact release**, from that verified commit:

   ```bash
   git tag -a v1.2.3 -m v1.2.3
   git push origin v1.2.3
   ```

4. **Create the GitHub Release with generated notes**:

   ```bash
   gh release create v1.2.3 --generate-notes --title v1.2.3
   ```

   Review the generated notes before confirming; edit only to fix
   mis-categorized PRs, not to add a hand-written summary (see the no-
   `CHANGELOG.md` decision above — the generated notes are the record).

5. **Move the floating major tag of *this* release's major** to point at the
   same commit as the new exact tag — force-move, the same convention
   `actions/checkout`, `actions/setup-node`, and most official GitHub Actions
   follow. The floating tag is the major of the tag you just cut, never a
   hard-coded `v1`: moving `v1` onto a `v2.x.y` commit would hand every
   consumer floating on the previous major a breaking change they never opted
   into. Each major's floating tag stays where that major's last release left
   it.

   ```bash
   git tag -f v1 v1.2.3      # releasing v1.2.3 moves v1
   git push -f origin v1
   # releasing v2.0.0 moves v2 instead, and v1 is left untouched
   ```

6. **Verify both refs peel to the same commit**:

   ```bash
   git rev-parse v1.2.3^{commit}
   git rev-parse v1^{commit}       # the floating tag of the same major
   # both must print the identical SHA
   ```

7. **Verify release self-consistency**: every self-reference-bearing file in
   the tagged commit must point at that same tag — the reusable workflows
   (`ios-e2e.yml`, `android-e2e.yml`, `seed-native-cache.yml`,
   `store-screenshots.yml`, `expo-base-plan.yml`, `swift-ios.yml`,
   `expo-ota-preview.yml`, `expo-fingerprint-guard.yml`,
   `assert-distinct-fingerprints.yml`, `eas-channel-cleanup-reusable.yml`, `store-release.yml`, and `native-publish.yml` /
   `native-dev-release.yml` through `apply-secret-env`) **and** the
   composite actions that
   call sibling actions (`expo-native-key/action.yml` → `native-fingerprint`,
   `eas-update/action.yml` → `apply-secret-env` / `eas-profile-env`,
   `eas-channel-fingerprint/action.yml` → `eas-profile-env` /
   `ota-runtime-version`, `ota-runtime-version/action.yml` → `eas-profile-env`,
   `e2e-suite/action.yml` → `e2e-simlock-install`).
   The reusable-workflow self-references (four workflows →
   `expo-base-plan.yml`) are checked by the same loop. Fail
   closed: any reference whose tag or trailing comment does not match the
   release is a broken release, not a warning.

   ```bash
   tag=v1.2.3
   tag_re=$(printf '%s' "$tag" | sed 's/[.[\*^$]/\\&/g')
   check_status=0
   for path in .github/workflows/ios-e2e.yml \
               .github/workflows/android-e2e.yml \
               .github/workflows/seed-native-cache.yml \
               .github/workflows/store-screenshots.yml \
               .github/workflows/expo-base-plan.yml \
               .github/workflows/swift-ios.yml \
               .github/workflows/expo-ota-preview.yml \
               .github/workflows/expo-fingerprint-guard.yml \
               .github/workflows/assert-distinct-fingerprints.yml \
               .github/workflows/native-publish.yml \
               .github/workflows/native-dev-release.yml \
               .github/workflows/eas-channel-cleanup-reusable.yml \
               .github/workflows/store-release.yml \
               actions/expo-native-key/action.yml \
               actions/eas-update/action.yml \
               actions/eas-channel-fingerprint/action.yml \
               actions/ota-runtime-version/action.yml \
               actions/e2e-suite/action.yml; do
     content="$(gh api "repos/rnw-community/mobile-ci/contents/${path}?ref=${tag}" \
       --jq '.content' | base64 -d)"
     if ! printf '%s\n' "$content" | grep -q 'uses: rnw-community/mobile-ci/'; then
       echo "::error::${path}: no self-references found at ${tag}"
       check_status=1
       continue
     fi
     if printf '%s\n' "$content" \
       | grep 'uses: rnw-community/mobile-ci/' \
       | grep -vE "rnw-community/mobile-ci/(actions/[a-z0-9-]+|\.github/workflows/[a-z0-9-]+\.yml)@${tag_re} # ${tag_re}\$"; then
       echo "::error::${path} has a self-reference not pinned to ${tag}"
       check_status=1
     fi
   done
   exit "$check_status"
   ```

   `$tag_re` escapes regex metacharacters in the tag (dots in `v1.2.3`
   would otherwise match any character, letting a typo like `v1x2x3` pass
   as if it matched `v1.2.3`) — do not interpolate `$tag` directly into
   the `grep -vE` pattern.

   The path list is the fail-closed part: a file that gained a
   self-reference but was never added there would be silently unchecked.
   Refresh it from the working tree before running the loop, using the same
   `grep -rl` as step 1:

   ```bash
   grep -rl 'uses: rnw-community/mobile-ci/' --include='*.yml' \
     .github/workflows actions \
     | grep -v -e '^\.github/workflows/self-test\.yml$' -e '^\.github/workflows/release\.yml$'
   ```

8. **Smoke-check one consumer pipeline** against the new tag before calling
   the release done — re-point a real consumer's workflow (or a scratch
   branch of one) at the new floating major tag (or the exact `@v1.2.3`) and
   confirm its next run is green. A green `self-test` on this repo proves the schemas are
   internally consistent; it does not prove a real consumer's `targets`/
   `e2e-dir`/secrets wiring still resolves against the new tag.

## Breaking vs. non-breaking

Breaking changes to an action's inputs/outputs or a reusable workflow's
inputs bump the major version (and get called out first in the generated
notes' relevant PR titles/labels). Additive inputs with sensible defaults,
new actions, and bugfixes that do not change existing behavior are
minor/patch. See [CONTRIBUTING.md](CONTRIBUTING.md#versioning) for the full
versioning policy.

## Self-references

Every release, self-references in this repo's own `.github/workflows/*.yml`
and `actions/*/action.yml` must point at the exact `vX.Y.Z` tag being cut,
not at `@main` and not at the previous release's tag — see step 1 of the
checklist above and
[CONTRIBUTING.md#self-references](CONTRIBUTING.md#self-references). This is
the "tag name known in advance" pattern: the release tag does not exist yet
when the self-reference update is committed, but the tag name is fixed by
this procedure, and `git tag` on this repo's own commit is created from that
same commit immediately after. `self-test`'s `dry-lint-local-refs` job
rewrites these self-references to relative paths before schema-checking
them, so a not-yet-existent tag never has to actually resolve during CI on
the release PR. `self-test`'s `self-reference-resolution` job does check, on
every pull request, that a self-reference to a tag that already exists names an
action or workflow present at that tag: a new action must be pinned to the
upcoming release tag, never to the last one, which lacks it.

The floating major tag (`v1`, `v2`, ...) is a separate, deliberately mutable
pointer used only by *consumers* who choose to float — the one matching the
release's own major is force-moved in step 5 above, older majors are left
frozen, and none of them is ever what the self-references in this repo point
at.

### Validating a not-yet-tagged self-reference on the fleet

The "tag known in advance" pattern above breaks fleet validation
([AGENTS.md#consumer-validation-on-the-fleet](AGENTS.md#consumer-validation-on-the-fleet))
whenever a branch's self-references include one pinned to a `vX.Y.Z` that
does not exist as a tag yet — either because the PR itself introduces a
brand-new self-referenced action, or because the branch was cut from `main`
after `main` already picked up a not-yet-tagged bump. GitHub resolves every
`uses:` in a job during job setup, *before* any step-level `if:` is
evaluated, so the fleet run fails at "Prepare all required actions" with
`Unable to resolve action rnw-community/mobile-ci@vX.Y.Z` — even for a
consumer job that never reaches the guarded step, and even for a consumer
that doesn't use the new feature at all. `actionlint`, `zizmor`, and
`dry-lint-local-refs` all pass on this, because none of them resolve a
`uses:` ref against GitHub; only an actual fleet run surfaces it. This
affected both #103 and #105/#107 (2026-08-31).

Workaround, used successfully on both:

1. Before pushing the branch for fleet validation, push a commit that
   temporarily repoints every not-yet-tagged self-reference on the branch to
   the branch head's full 40-character commit SHA, with a trailing comment
   like `# <branch-name> fleet-validation pin` in place of the `# vX.Y.Z`
   comment (`zizmor`'s ref-pin policy accepts a full SHA, and
   `dry-lint-local-refs`'s `sed` substitution matches SHA-pinned
   self-references the same as tag-pinned ones, so `self-test` stays green).
   **Check for more than one such reference** — #107 correctly re-pinned the
   self-reference its own PR introduced but missed `load-consumer-config`,
   which the branch had inherited from `main` still pinned at the
   not-yet-cut `v1.11.0`.
2. Point the consumer's scratch caller (`suuudokuuu`) at this new head SHA
   and run fleet validation per
   [AGENTS.md#consumer-validation-on-the-fleet](AGENTS.md#consumer-validation-on-the-fleet).
3. Once validation passes, push a further commit restoring every
   SHA-pinned self-reference to its original tag-form pin, byte-identical to
   what it was before step 1, before this PR merges.

Consequence for the release window: once a PR merges to `main` with
tag-form self-references pointing at a tag that does not exist yet, every
affected reusable workflow on `main` is uninvokable by any consumer —
including one floating on `@v1` or `@main` — until that tag is cut. Do not
leave `main` in that state; cut the tag (checklist steps 2–3 above) promptly
after the last PR of a release merges.
