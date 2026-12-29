#!/usr/bin/env bash
#
# tag-release.sh
#
# Pushes the tag vX.Y.Z for the crate version on the current commit when that tag
# does not exist yet. release-please only opens the release PR (it must not create
# the GitHub Release, because cargo-dist creates it in release.yml and fails if one
# already exists), so merging the release PR is what makes the version new here.
# The tag is created under the pantheon-ai-bot App token so the push fires release.yml.
# Once the tag exists it also moves the merged release PR of that version from
# "autorelease: pending" to "autorelease: tagged". release-please does that only for a
# release it creates, and opens no new release PR while a merged one is pending.
# Run by .github/workflows/release-please.yml.
# Env: GH_TOKEN (App token), GH_REPO (owner/name), GITHUB_SHA (commit to tag)

set -euo pipefail

version=$(sed -n 's/^version = "\(.*\)"$/\1/p' crates/journal/Cargo.toml | head -n 1)
if [ -z "$version" ]; then
  echo "::error::Could not read the crate version from crates/journal/Cargo.toml."
  exit 1
fi
tag="v$version"

if gh api "repos/$GH_REPO/git/ref/tags/$tag" >/dev/null 2>&1; then
  echo "Tag $tag already exists."
else
  gh api "repos/$GH_REPO/git/refs" -f ref="refs/tags/$tag" -f sha="$GITHUB_SHA" >/dev/null
  echo "Tagged $GITHUB_SHA as $tag. release.yml will build the release."
  echo "Tagged $tag at $GITHUB_SHA." >> "$GITHUB_STEP_SUMMARY"
fi

# Not `gh pr list --label`: that asks the search index, which can miss a PR merged a moment ago.
# The release PR is titled "chore(main): release X.Y.Z".
# shellcheck disable=SC2016 # GraphQL variables, not shell ones
numbers=$(gh api graphql -f owner="${GH_REPO%%/*}" -f name="${GH_REPO##*/}" -f query='
  query($owner: String!, $name: String!) {
    repository(owner: $owner, name: $name) {
      pullRequests(states: MERGED, labels: ["autorelease: pending"], first: 100) { nodes { number title } }
    }
  }' --jq ".data.repository.pullRequests.nodes[] | select(.title | endswith(\"release $version\")) | .number")

if [ -z "$numbers" ]; then
  echo "No merged release pull request of $version is \"autorelease: pending\". Nothing to relabel."
  exit 0
fi

# The new label goes on before the old one comes off, so a run that stops in between is finished by the next one.
relabel() {
  gh api "repos/$GH_REPO/labels/autorelease:%20tagged" >/dev/null 2>&1 ||
    gh api "repos/$GH_REPO/labels" -f name="autorelease: tagged" -f color=ededed >/dev/null || return 1
  gh api "repos/$GH_REPO/issues/$1/labels" -f "labels[]=autorelease: tagged" >/dev/null || return 1
  gh api --method DELETE "repos/$GH_REPO/issues/$1/labels/autorelease:%20pending" >/dev/null
}

for number in $numbers; do
  if ! relabel "$number"; then
    echo "::error::Could not move release pull request #$number from \"autorelease: pending\" to \"autorelease: tagged\". release-please opens no new release pull request until it is moved. Run this job again, or change the label by hand."
    exit 1
  fi
  echo "Labelled release pull request #$number \"autorelease: tagged\"."
  echo "Labelled release pull request #$number \"autorelease: tagged\"." >> "$GITHUB_STEP_SUMMARY"
done
