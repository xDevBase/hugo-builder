#!/usr/bin/env bash
#
# Copyright © 2026 Thomas Harr. All rights reserved.
# Use of this source code is governed by MIT license
# that can be found in the LICENSE file.
#
# Update the image to a new hugo version, commit and tag the release.

set -euo pipefail

# Number of minor versions listed under "Supported tags" in the README.
KEEP_MINORS=3

usage() {
    cat <<EOF
Usage: ${0##*/} [--push] [--dry-run] [VERSION]

  VERSION    hugo version, e.g. 0.173.0 (default: latest GitHub release)
  --push     push the commit and the tag to origin
  --dry-run  show the file changes, then revert them
EOF
}

die() {
    echo "error: $*" >&2
    exit 1
}

# edit FILE COMMAND...: run COMMAND with FILE as input and write the result back.
edit() {
    local file=$1 tmp
    shift
    tmp=$(mktemp)
    "$@" "$file" >"$tmp"
    cat "$tmp" >"$file"
    rm -f "$tmp"
}

push=false
dry_run=false
version=""
for arg in "$@"; do
    case $arg in
        --push) push=true ;;
        --dry-run) dry_run=true ;;
        -h | --help) usage; exit 0 ;;
        -*) usage >&2; exit 1 ;;
        *) version=$arg ;;
    esac
done

cd "$(dirname "$0")/.."

[[ $(git branch --show-current) == main ]] || die "not on branch main"
[[ -z $(git status --porcelain) ]] || die "working tree is not clean"
git fetch --quiet --tags origin main
git merge-base --is-ancestor origin/main HEAD || die "main is behind origin/main, pull first"

if [[ -z $version ]]; then
    version=$(curl -fsSL https://api.github.com/repos/gohugoio/hugo/releases/latest | jq -r .tag_name)
fi
version=${version#v}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "invalid version: $version"

current=$(sed -n 's/^ENV HUGO=//p' Dockerfile)
[[ -n $current ]] || die "no 'ENV HUGO=' line in Dockerfile"

if [[ $version == "$current" ]]; then
    echo "Already on hugo $current, nothing to do."
    exit 0
fi
[[ $(printf '%s\n%s\n' "$current" "$version" | sort -V | tail -n 1) == "$version" ]] ||
    die "$version is older than the current version $current"
git rev-parse -q --verify "refs/tags/v$version" >/dev/null && die "tag v$version already exists"

# The release can be published before its binaries are uploaded.
curl -fsSIL -o /dev/null "https://github.com/gohugoio/hugo/releases/download/v$version/hugo_extended_${version}_Linux-64bit.tar.gz" ||
    die "no download for hugo $version"

minor=${version%.*}
current_minor=${current%.*}

echo "Update hugo $current -> $version"

edit Dockerfile sed "s/^ENV HUGO=.*/ENV HUGO=$version/"

if [[ $minor == "$current_minor" ]]; then
    edit README.md sed "s|/blob/v${current//./\\.}/|/blob/v$version/|g"
else
    edit npm/Dockerfile sed "s|hugo-builder:${current_minor//./\\.}|hugo-builder:$minor|"
    # Add the new minor version to the top of the list and drop the oldest ones.
    edit README.md awk -v minor="$minor" -v version="$version" -v keep="$KEEP_MINORS" '
        /^- \[`[0-9]+\.[0-9]+,?(-npm)?`\]/ {
            if (!count) {
                url = "https://github.com/xdevbase/hugo-builder/blob/v" version
                printf "- [`%s`](%s/Dockerfile)\n", minor, url
                printf "- [`%s-npm`](%s/npm/Dockerfile)\n", minor, url
                count = 1
            }
            if ($0 !~ /-npm`\]/) count++
            if (count > keep) next
        }
        { print }
    '
fi

grep -q "/blob/v$version/" README.md || die "README.md was not updated, check 'git diff'"

git --no-pager diff

if $dry_run; then
    git checkout --quiet -- Dockerfile npm/Dockerfile README.md
    echo "Dry run, changes reverted."
    exit 0
fi

git commit --quiet -m "🎉 Update to hugo version $version" Dockerfile npm/Dockerfile README.md
git tag -a "v$version" -m "Release for hugo version $version"

if $push; then
    git push --atomic origin main "v$version"
else
    echo "Committed and tagged v$version. Publish with:"
    echo "  git push --atomic origin main v$version"
fi
