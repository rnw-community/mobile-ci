#!/usr/bin/env bash
set -euo pipefail
source_dir="$(cd "$SOURCE_DIR" && pwd)"
work="$RUNNER_TEMP/github-release-publish-$$"
staging="$work/staging"
assets_file="$work/assets.txt"
manifests_file="$work/manifests.txt"
rm -rf "$work"
mkdir -p "$staging"
: > "$assets_file"
: > "$manifests_file"
uploaded=0
while IFS= read -r -d '' file; do
  relative="${file#"$source_dir"/}"
  if [ ! -s "$file" ]; then
    echo "::notice::Skipping empty file '$relative'; GitHub Releases cannot store 0-byte assets."
    continue
  fi
  asset_name="${relative//\//__}"
  case "$asset_name" in
    .*) asset_name="_${asset_name}" ;;
  esac
  case "$asset_name" in
    *$'\n'*|*$'\r'*|*'#'*)
      echo "::error::source file '$relative' contains a newline, carriage return, or '#', which cannot be a release asset name."
      exit 1
      ;;
  esac
  if [ -e "$staging/$asset_name" ]; then
    echo "::error::Flattened asset name collision at '$asset_name' (from '$relative'). Rename the source files."
    exit 1
  fi
  cp "$file" "$staging/$asset_name"
  if [ "${file##*/}" = 'manifest.json' ]; then
    printf '%s\0' "$asset_name" >> "$manifests_file"
  else
    printf '%s\0' "$asset_name" >> "$assets_file"
  fi
  uploaded=$((uploaded + 1))
done < <(find "$source_dir" -type f -print0)
if [ "$uploaded" -eq 0 ]; then
  echo "::error::source-dir '$SOURCE_DIR' contains no files."
  exit 1
fi
base_url="https://github.com/${REPOSITORY}/releases/download/${RELEASE_TAG}"
if [ "$DRY_RUN" != 'true' ]; then
  release_paths=()
  while IFS= read -r -d '' name; do release_paths+=("$staging/$name"); done < "$assets_file"
  while IFS= read -r -d '' name; do release_paths+=("$staging/$name"); done < "$manifests_file"
  if [ "${#release_paths[@]}" -eq 0 ]; then
    echo "::error::No assets staged to publish for '$RELEASE_TAG'."
    exit 1
  fi
  title="${RELEASE_TITLE:-$RELEASE_TAG}"
  if gh release view "$RELEASE_TAG" >/dev/null 2>&1; then
    echo "Release '$RELEASE_TAG' already exists; reconciling its assets before reporting success."
  else
    echo "Creating draft release '$RELEASE_TAG' with ${#release_paths[@]} asset(s)."
    create_output=''
    if ! create_output="$(gh release create "$RELEASE_TAG" --draft --title "$title" --notes "Expo OTA preview ${RELEASE_TAG}" "${release_paths[@]}" 2>&1)"; then
      if ! gh release view "$RELEASE_TAG" >/dev/null 2>&1; then
        echo "::error::Failed to create release '$RELEASE_TAG' with ${#release_paths[@]} asset(s): ${create_output}"
        exit 1
      fi
      echo "::warning::Release '$RELEASE_TAG' exists after a failed create; reconciling its assets: ${create_output}"
    fi
  fi

  # A prior run may have been cancelled between creating the draft
  # and flipping it to published, or between attaching some assets
  # and attaching the rest, leaving a draft or (per gh's own
  # internal draft-upload-publish sequence racing a SIGKILL) even a
  # published release short of assets. Reconcile by state rather
  # than short-circuiting on "tag exists": delete any asset stuck
  # mid-upload or no longer part of the current staged set, then
  # upload whatever is missing, so the release converges to exactly
  # the staged asset set either way. This is attempted even against
  # an already-published release (not only a still-draft one); it
  # only actually succeeds there on a repository that does not
  # enforce immutable releases; the failure branch below handles the
  # immutable case.
  existing_release_draft="$(gh release view "$RELEASE_TAG" --json isDraft --jq '.isDraft')"
  reconcile_output=''
  reconcile_failed=0
  if ! reconcile_output="$({
    expected_names="$(cat "$assets_file" "$manifests_file" | tr '\0' '\n')"
    while IFS=$'\t' read -r asset_state asset_name; do
      [ -n "$asset_name" ] || continue
      if [ "$asset_state" != 'uploaded' ]; then
        echo "Asset '$asset_name' on release '$RELEASE_TAG' is stuck in a non-uploaded state; deleting it for re-upload."
        gh release delete-asset "$RELEASE_TAG" "$asset_name" --yes || exit 1
      elif ! grep -qxF "$asset_name" <<<"$expected_names"; then
        echo "Asset '$asset_name' on release '$RELEASE_TAG' is not part of the current staged set; deleting it."
        gh release delete-asset "$RELEASE_TAG" "$asset_name" --yes || exit 1
      fi
    done < <(gh release view "$RELEASE_TAG" --json assets --jq '.assets[] | "\(.state)\t\(.name)"')

    uploaded_names="$(gh release view "$RELEASE_TAG" --json assets --jq '.assets[] | select(.state == "uploaded") | .name' | sort)"
    missing_paths=()
    while IFS= read -r -d '' expected; do
      if ! grep -qxF "$expected" <<<"$uploaded_names"; then
        missing_paths+=("$staging/$expected")
      fi
    done < <(cat "$assets_file" "$manifests_file")
    if [ "${#missing_paths[@]}" -gt 0 ]; then
      echo "Uploading ${#missing_paths[@]} missing/re-uploaded asset(s) to release '$RELEASE_TAG'."
      gh release upload "$RELEASE_TAG" "${missing_paths[@]}"
    fi
  } 2>&1)"; then
    reconcile_failed=1
  fi
  printf '%s\n' "$reconcile_output"
  if [ "$reconcile_failed" -ne 0 ]; then
    if [ "$existing_release_draft" = 'false' ]; then
      echo "::error::Release '$RELEASE_TAG' is already published and incomplete, and its assets could not be reconciled (likely an immutable-release repository rejecting the mutation): ${reconcile_output}. Delete the release/tag and re-run to publish a clean one."
    else
      echo "::error::Failed to reconcile assets on release '$RELEASE_TAG': ${reconcile_output}"
    fi
    exit 1
  fi

  release_assets="$(gh release view "$RELEASE_TAG" --json assets --jq '.assets[] | select(.state == "uploaded") | .name' | sort)"
  missing_assets=''
  while IFS= read -r -d '' expected; do
    if ! grep -qxF "$expected" <<EOF; then
$release_assets
EOF
      missing_assets="${missing_assets} ${expected}"
    fi
  done < <(cat "$assets_file" "$manifests_file")
  if [ -n "$missing_assets" ]; then
    echo "::error::Release '$RELEASE_TAG' is still missing asset(s) after reconciliation (missing=${missing_assets# }); leaving it unpublished so the next run can resume."
    exit 1
  fi

  # Only flip to published once every expected asset is confirmed
  # uploaded, so a cancellation anywhere above this line never
  # leaves a published-but-incomplete release for the next run to
  # inherit.
  release_draft="$(gh release view "$RELEASE_TAG" --json isDraft --jq '.isDraft')"
  if [ "$release_draft" = 'true' ]; then
    gh release edit "$RELEASE_TAG" --draft=false
    release_draft="$(gh release view "$RELEASE_TAG" --json isDraft --jq '.isDraft')"
  fi
  if [ "$release_draft" != 'false' ]; then
    echo "::error::Release '$RELEASE_TAG' could not be published (draft=$release_draft); refusing to report success."
    exit 1
  fi
  echo "::notice::Release '$RELEASE_TAG' is published with all ${#release_paths[@]} asset(s)."
  if [ -n "$PRUNE_PREFIX" ]; then
    if ! prune_output="$({
      if ! releases_json="$(gh api --paginate --jq '.[] | {tagName: .tag_name, updatedAt: .updated_at}' "repos/${REPOSITORY}/releases")"; then
        echo "Failed to list releases for pruning."
        exit 1
      fi
      grace_cutoff_epoch="$(node -e 'process.stdout.write(String(Math.floor((Date.now() - Number(process.argv[1]) * 60000) / 1000)))' "$PRUNE_GRACE_MINUTES")"
      if ! stale_releases="$(printf '%s' "$releases_json" | node -e '
        const fs = require("fs");
        const prefix = process.argv[1];
        const keep = Number.parseInt(process.argv[2], 10);
        const graceMinutes = Number.parseInt(process.argv[3], 10);
        const cutoff = Date.now() - graceMinutes * 60000;
        const releases = fs
          .readFileSync(0, "utf8")
          .split("\n")
          .filter(Boolean)
          .map(line => JSON.parse(line));
        process.stdout.write(
          releases
            .filter(release => release.tagName.startsWith(prefix))
            .sort((a, b) => new Date(b.updatedAt) - new Date(a.updatedAt))
            .slice(keep)
            .filter(release => new Date(release.updatedAt).getTime() < cutoff)
            .map(release => release.tagName)
            .join("\n"),
        );
      ' "$PRUNE_PREFIX" "$PRUNE_KEEP" "$PRUNE_GRACE_MINUTES")"; then
        echo "Failed to compute stale releases."
        exit 1
      fi
      reread_error="$work/prune-reread.err"
      release_is_gone() {
        ! gh api "repos/${REPOSITORY}/releases/tags/$1" --jq '.updated_at' >/dev/null 2>"$reread_error" &&
          grep -q 'HTTP 404' "$reread_error"
      }
      prune_failed=0
      while IFS= read -r stale; do
        [ -n "$stale" ] || continue
        [ "$stale" = "$RELEASE_TAG" ] && continue
        if ! stale_updated="$(gh api "repos/${REPOSITORY}/releases/tags/${stale}" --jq '.updated_at' 2>"$reread_error")"; then
          if grep -q 'HTTP 404' "$reread_error"; then
            echo "'$stale' is already gone; a concurrent run sharing the prune prefix pruned it."
            continue
          fi
          echo "Could not re-read release '$stale'; skipping deletion: $(cat "$reread_error")"
          prune_failed=1
          continue
        fi
        if [ -z "$stale_updated" ]; then
          echo "Could not re-read release '$stale'; skipping deletion."
          prune_failed=1
          continue
        fi
        stale_epoch="$(node -e 'process.stdout.write(String(Math.floor(new Date(process.argv[1]).getTime() / 1000)))' "$stale_updated")"
        if [ "$stale_epoch" -ge "$grace_cutoff_epoch" ]; then
          echo "Skipping '$stale': updated within the prune grace window."
          continue
        fi
        if gh release delete "$stale" --yes --cleanup-tag || gh release delete "$stale" --yes; then
          echo "Pruned '$stale'."
        elif release_is_gone "$stale"; then
          echo "'$stale' is already gone; a concurrent run sharing the prune prefix pruned it."
        else
          echo "Could not prune release '$stale'; leaving it."
          prune_failed=1
        fi
      done <<< "$stale_releases"
      if [ "$prune_failed" -ne 0 ]; then
        exit 1
      fi
    } 2>&1)"; then
      echo "::warning::Release pruning failed; stale previews will be retried on the next publish: ${prune_output}"
    else
      printf '%s\n' "$prune_output"
      echo "::notice::Release pruning complete."
    fi
  fi
fi
echo "::notice::Publish step complete for '$RELEASE_TAG'."
{
  echo "tag=$RELEASE_TAG"
  echo "base-url=$base_url"
  echo "uploaded=$uploaded"
} >> "$GITHUB_OUTPUT"
echo "Staged $uploaded asset(s) for '$RELEASE_TAG' at $base_url (dry-run=$DRY_RUN)"
