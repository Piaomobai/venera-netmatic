#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "::error::Usage: $0 <check|create-if-missing> <tag> <commit>"
  exit 2
fi

mode=$1
tag=$2
release_commit=$3

case "$mode" in
  check|create-if-missing) ;;
  *)
    echo "::error::Unsupported release_tag.sh mode: $mode"
    exit 2
    ;;
esac

tag_ref="refs/tags/$tag"

# Prefer the peeled commit when the remote uses an annotated tag.
tag_refs=$(git ls-remote --tags origin "$tag_ref" "${tag_ref}^{}")
tag_commit=$(awk -v ref="$tag_ref" '
  $2 == ref { tagged = $1 }
  $2 == ref "^{}" { peeled = $1 }
  END { print peeled ? peeled : tagged }
' <<< "$tag_refs")

if [[ -n "$tag_commit" && "$tag_commit" != "$release_commit" ]]; then
  echo "::error::Tag $tag points to $tag_commit, but this run builds $release_commit. Use a new version and tag."
  exit 1
fi

if [[ "$mode" == create-if-missing && -z "$tag_commit" ]]; then
  # A regular push rejects a conflicting tag created since the lookup.
  git push origin "$release_commit:$tag_ref"
fi
